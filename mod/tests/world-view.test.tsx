import { expect, test } from 'claude-code/testing'

import { appFilePathOf, flagsPathOf } from '../hooks/flags'
import { WORLD_VIEW_MAX_BYTES, WORLD_VIEW_TTL, worldViewOf } from '../hooks/world-view'
import { WORLD_VIEW_CONTRACT, WORLD_VIEW_CONTRACT_AT } from './fixtures/world-view-contract'

// The desktop app's world-view file, read as text by a pure strict parser. Tested by
// return value only; nothing is read from disk and nothing is called.

const NOW = 1_700_000_000
const GOOD = '{"v":1,"at":1700000000,"ttl":600,"connectors":{"observe.slack":{"via":"observe","seen":1700000000,"kinds":{"state":{"e":"connected","at":1700000000}}}}}\n'
const FULL =
  '{"v":1,"at":1700000000,"ttl":600,"connectors":{"a":{"via":"host","seen":1,"kinds":{"call":{"e":"read","n":7,"at":2},"write":{"n":1,"at":3}}},"b":{"via":"observe","seen":4,"kinds":{}}}}\n'
const view = (over: Record<string, unknown> = {}) => `${JSON.stringify({ v: 1, at: NOW, ttl: 600, connectors: {}, ...over })}\n`
const one = (connector: Record<string, unknown>, id = 'observe.slack') => view({ connectors: { [id]: connector } })
const conn = (over: Record<string, unknown> = {}) => ({ via: 'observe', seen: NOW, kinds: {}, ...over })
const kindView = (kinds: Record<string, unknown>) => one(conn({ kinds }))

test('WV1 a valid view is returned as parsed', () => {
  expect(worldViewOf(GOOD, NOW)).toEqual({
    v: 1,
    at: NOW,
    ttl: 600,
    connectors: { 'observe.slack': { via: 'observe', seen: NOW, kinds: { state: { e: 'connected', at: NOW } } } },
  })
  expect(worldViewOf(FULL, NOW)).toEqual({
    v: 1,
    at: NOW,
    ttl: 600,
    connectors: {
      a: { via: 'host', seen: 1, kinds: { call: { e: 'read', n: 7, at: 2 }, write: { n: 1, at: 3 } } },
      b: { via: 'observe', seen: 4, kinds: {} },
    },
  })
  expect(worldViewOf(view(), NOW)).toEqual({ v: 1, at: NOW, ttl: 600, connectors: {} })
  // Exactly ttl old is still fresh; five minutes ahead is tolerated.
  expect(worldViewOf(GOOD, NOW + 600)).toBeDefined()
  expect(worldViewOf(view({ at: NOW + 300 }), NOW)).toBeDefined()
})

test('WV2 any other version is no view', () => {
  for (const v of [0, 2, '1', true, null]) {
    expect(worldViewOf(view({ v }), NOW), String(v)).toBeUndefined()
  }
  expect(worldViewOf('{"at":1700000000,"ttl":600,"connectors":{}}\n', NOW)).toBeUndefined()
})

test('WV3 a stale view, or one stamped too far ahead, is no view', () => {
  expect(worldViewOf(GOOD, NOW + 601)).toBeUndefined()
  expect(worldViewOf(view({ at: NOW + 301 }), NOW)).toBeUndefined()
  expect(WORLD_VIEW_TTL).toBe(600)
  // The app always writes 600; a longer or shorter ttl is no view, even when it is a valid count.
  for (const ttl of [0, 1, 599, 601, 86_400]) {
    expect(worldViewOf(view({ ttl }), NOW), `ttl ${ttl}`).toBeUndefined()
  }
  for (const bad of [-1, 1.5, '600', null, Number.MAX_SAFE_INTEGER + 1]) {
    expect(worldViewOf(view({ ttl: bad }), NOW), `ttl ${String(bad)}`).toBeUndefined()
    expect(worldViewOf(view({ at: bad }), NOW), `at ${String(bad)}`).toBeUndefined()
    expect(worldViewOf(one(conn({ seen: bad })), NOW), `seen ${String(bad)}`).toBeUndefined()
    expect(worldViewOf(kindView({ state: { at: bad } }), NOW), `kind at ${String(bad)}`).toBeUndefined()
    expect(worldViewOf(kindView({ state: { n: bad, at: NOW } }), NOW), `n ${String(bad)}`).toBeUndefined()
  }
})

test('WV4 a view over 4096 bytes is no view', () => {
  expect(WORLD_VIEW_MAX_BYTES).toBe(4096)
  const bytes = (text: string) => new TextEncoder().encode(text).length
  // Many kinds with 64-character events, then one more kind sized so the whole text is exactly `size` bytes.
  const sized = (size: number) => {
    const kinds: Record<string, unknown> = {}
    for (let i = 0; i < 41; i++) {
      kinds[`k${String(i).padStart(2, '0')}`] = { e: 'y'.repeat(64), at: NOW }
    }
    const fill = (len: number) => one(conn({ kinds: { ...kinds, z: { e: 'z'.repeat(len), at: NOW } } }))
    return fill(1 + size - bytes(fill(1)))
  }
  expect(bytes(sized(WORLD_VIEW_MAX_BYTES))).toBe(WORLD_VIEW_MAX_BYTES)
  expect(worldViewOf(sized(WORLD_VIEW_MAX_BYTES), NOW)).toBeDefined()
  expect(bytes(sized(WORLD_VIEW_MAX_BYTES + 1))).toBe(WORLD_VIEW_MAX_BYTES + 1)
  expect(worldViewOf(sized(WORLD_VIEW_MAX_BYTES + 1), NOW)).toBeUndefined()
  expect(worldViewOf(`${GOOD}${' '.repeat(WORLD_VIEW_MAX_BYTES)}`, NOW)).toBeUndefined()
})

test('WV5 an unknown key at any level is no view', () => {
  expect(worldViewOf(view({ extra: 1 }), NOW)).toBeUndefined()
  expect(worldViewOf(one(conn({ extra: 1 })), NOW)).toBeUndefined()
  expect(worldViewOf(kindView({ state: { at: NOW, extra: 1 } }), NOW)).toBeUndefined()
})

test('WV6 a bad via, name or event is no view', () => {
  for (const via of ['other', 'Host', '', null, 1]) {
    expect(worldViewOf(one(conn({ via })), NOW), String(via)).toBeUndefined()
  }
  for (const id of ['Upper', 'sp ace', '', 'x'.repeat(65), 'é']) {
    expect(worldViewOf(one(conn(), id), NOW), `id ${id}`).toBeUndefined()
    expect(worldViewOf(kindView({ [id]: { at: NOW } }), NOW), `kind ${id}`).toBeUndefined()
  }
  expect(worldViewOf(one(conn(), 'x'.repeat(64)), NOW)).toBeDefined()
  for (const e of ['café', 'say "hi"', 'back\\slash', 'x'.repeat(65), '', 'tab\there', 7, null]) {
    expect(worldViewOf(kindView({ state: { e, at: NOW } }), NOW), String(e)).toBeUndefined()
  }
  expect(worldViewOf(kindView({ state: { e: 'x'.repeat(64), at: NOW } }), NOW)).toBeDefined()
  expect(worldViewOf(kindView({ state: { e: 'a b~!', at: NOW } }), NOW)).toBeDefined()
})

test('WV7 text that is not the app\'s exact encoding is no view', () => {
  expect(worldViewOf(GOOD.trimEnd(), NOW)).toBeUndefined()
  expect(worldViewOf(`${GOOD}\n`, NOW)).toBeUndefined()
  expect(worldViewOf(GOOD.replace('"v":1,', '"v": 1,'), NOW)).toBeUndefined()
  expect(worldViewOf(JSON.stringify(JSON.parse(GOOD), null, 2), NOW)).toBeUndefined()
  expect(worldViewOf('{"at":1700000000,"v":1,"ttl":600,"connectors":{}}\n', NOW)).toBeUndefined()
  expect(worldViewOf(GOOD.replace('"via":"observe","seen":1700000000', '"seen":1700000000,"via":"observe"'), NOW)).toBeUndefined()
  expect(worldViewOf(GOOD.replace('"e":"connected","at":1700000000', '"at":1700000000,"e":"connected"'), NOW)).toBeUndefined()
  expect(worldViewOf(FULL.replace('"e":"read","n":7', '"n":7,"e":"read"'), NOW)).toBeUndefined()
  // Connector ids and kind names must be sorted.
  const swapped = '{"v":1,"at":1700000000,"ttl":600,"connectors":{"b":{"via":"observe","seen":4,"kinds":{}},"a":{"via":"host","seen":1,"kinds":{}}}}\n'
  expect(worldViewOf(swapped, NOW)).toBeUndefined()
  const kinds = (order: string) => `{"v":1,"at":1700000000,"ttl":600,"connectors":{"a":{"via":"host","seen":1,"kinds":{${order}}}}}\n`
  expect(worldViewOf(kinds('"a":{"at":1},"b":{"at":2}'), NOW)).toBeDefined()
  expect(worldViewOf(kinds('"b":{"at":2},"a":{"at":1}'), NOW)).toBeUndefined()
  // A repeated key is not the app's text either.
  expect(worldViewOf(kinds('"a":{"at":1},"a":{"at":2}'), NOW)).toBeUndefined()
})

test('WV8 a missing, non-text, empty or non-JSON input is no view', () => {
  for (const text of [undefined, null, 5, {}, [], new TextEncoder().encode(GOOD), '', ' ', 'not json', '{', 'null', '[]', '1', '"x"']) {
    expect(worldViewOf(text, NOW), String(text)).toBeUndefined()
  }
})

test('WV9 more than eight connectors is no view', () => {
  const some = (count: number) => view({ connectors: Object.fromEntries(Array.from({ length: count }, (_, i) => [`c${i}`, conn()])) })
  expect(worldViewOf(some(8), NOW)).toBeDefined()
  expect(Object.keys(worldViewOf(some(8), NOW)?.connectors ?? {}).length).toBe(8)
  expect(worldViewOf(some(9), NOW)).toBeUndefined()
})

test('WV10 the app file path is JEB_HOME when set, else the app folder under the home, else none', () => {
  expect(appFilePathOf('/scratch/jeb', '/home/jeb', 'world-view.json')).toBe('/scratch/jeb/world-view.json')
  expect(appFilePathOf('/scratch/jeb///', undefined, 'x.json')).toBe('/scratch/jeb/x.json')
  expect(appFilePathOf(undefined, '/home/jeb', 'world-view.json')).toBe('/home/jeb/Library/Application Support/Jeb/world-view.json')
  expect(appFilePathOf('', '/home/jeb//', 'x.json')).toBe('/home/jeb/Library/Application Support/Jeb/x.json')
  expect(appFilePathOf(undefined, undefined, 'x.json')).toBeUndefined()
  expect(appFilePathOf('', '', 'x.json')).toBeUndefined()
  expect(flagsPathOf('/scratch/jeb', '/home/jeb')).toBe('/scratch/jeb/flags.json')
  expect(flagsPathOf('/scratch/jeb/', undefined)).toBe('/scratch/jeb/flags.json')
  expect(flagsPathOf(undefined, '/home/jeb')).toBe('/home/jeb/Library/Application Support/Jeb/flags.json')
  expect(flagsPathOf(undefined, undefined)).toBeUndefined()
})

test('WV11 names that exist on every object are plain keys, not inherited', () => {
  const text = `{"v":1,"at":${NOW},"ttl":600,"connectors":{"constructor":{"via":"host","seen":1,"kinds":{"__proto__":{"at":2},"constructor":{"n":3,"at":4}}}}}\n`
  const parsed = worldViewOf(text, NOW)
  expect(parsed).toBeDefined()
  expect(Object.keys(parsed?.connectors ?? {})).toEqual(['constructor'])
  expect(Object.keys(parsed?.connectors.constructor?.kinds ?? {})).toEqual(['__proto__', 'constructor'])
  expect(Object.getPrototypeOf(parsed?.connectors)).toBeNull()
  // Absent names are not found through the prototype.
  expect(worldViewOf(view(), NOW)?.connectors.constructor).toBeUndefined()
  expect(worldViewOf(GOOD, NOW)?.connectors.valueof).toBeUndefined()
})

test('WV12 the bytes the app writes (the shared contract fixture) are a view at their own time', () => {
  const parsed = worldViewOf(WORLD_VIEW_CONTRACT, WORLD_VIEW_CONTRACT_AT)
  expect(parsed).toBeDefined()
  expect(Object.keys(parsed?.connectors ?? {})).toEqual(['apple.health', 'observe.slack', 'quiet'])
})
