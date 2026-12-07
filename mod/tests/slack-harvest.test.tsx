import { expect, mock, test } from 'claude-code/testing'
import type { MockClock } from 'claude-code/testing'

import { liveTokenOf, sessionKeyOf } from '../hooks/anonymize'
import { freshFarm } from '../hooks/homestead'
import {
  directoryOf,
  freshHeld,
  harvestKeyOf,
  harvestKindOf,
  HARVEST_TOOLS,
  HELD_MAX,
  mergeHarvest,
  namesOf,
  PLAIN_MAX_BYTES,
  plainBytes,
  slackdirAtOf,
  slackdirKey,
  slackdirPrune,
  slackdirTokenOfKey,
} from '../hooks/slack-harvest'
import { CHANNELS_DETAILED, CHANNELS_PAIRS, envelope, LIST_FULL, LIST_PAIRS, NO_RESULTS, USERS_DETAILED, USERS_NO_EMAIL, USERS_PAIRS, USERS_WITH_BOTS } from './fixtures/slack-harvest-samples'
import { blockCountOf } from '../hooks/slack-harvest'

// The name reader: the key reader, the output grammar, the merge and the prune tested by return value, and that Claude's own
// Slack calls give it nothing (the passive harvest is retired). This is the privacy surface, so the file is locked. Names and
// IDs here are placeholders.

const P = 'mcp__claude_ai_Slack__'
const LIST = `${P}slack_list_user_channels`
const USERS = `${P}slack_search_users`
const CHANNELS = `${P}slack_search_channels`
const KID = '0123456789abcdef0123456789abcdef'
const NOW = 1_800_000_000
const point = (first = 4) => {
  const bytes = new Uint8Array(65).fill(7)
  bytes[0] = first

  return btoa(String.fromCharCode(...bytes))
}
const keyText = (over: Record<string, unknown> = {}) => JSON.stringify({ v: 1, kid: KID, pub: point(), until: NOW + 600, ...over }) + '\n'

test('SH1 harvestKeyOf accepts the canonical key only', () => {
  const key = harvestKeyOf(keyText(), NOW)
  expect(key?.kid).toBe(KID)
  expect(key?.until).toBe(NOW + 600)
  expect(key?.pub.length).toBe(65)
  expect(key?.pub[0]).toBe(4)
  expect(harvestKeyOf(keyText({ until: NOW + 900 }), NOW)).toBeDefined()

  const { kid, ...noKid } = JSON.parse(keyText())
  const bad: unknown[] = [
    undefined,
    5,
    '',
    'nope',
    '[]',
    JSON.stringify(noKid),
    keyText({ extra: 1 }),
    keyText({ v: 2 }),
    keyText({ v: '1' }),
    keyText({ kid: KID.toUpperCase() }),
    keyText({ kid: KID.slice(1) }),
    keyText({ kid: KID + '0' }),
    keyText({ kid: 5 }),
    keyText({ pub: point(2) }),
    keyText({ pub: point().slice(4) }),
    keyText({ pub: btoa('x'.repeat(64)) }),
    keyText({ pub: 5 }),
    keyText({ pub: '!!!' }),
    keyText({ until: NOW }),
    keyText({ until: NOW - 5 }),
    keyText({ until: NOW + 901 }),
    keyText({ until: String(NOW + 60) }),
    keyText({ until: NOW + 60.5 }),
    keyText() + ' '.repeat(600),
  ]
  for (const text of bad) {
    expect(harvestKeyOf(text, NOW), String(text).slice(0, 70)).toBeUndefined()
  }
})

test('SH2 namesOf gives the exact pairs for each tool, with or without the JSON envelope', () => {
  expect(harvestKindOf(LIST)).toBe('channels')
  expect(harvestKindOf(USERS)).toBe('people')
  expect(harvestKindOf(CHANNELS)).toBe('channels')
  expect(harvestKindOf(`${P}slack_read_channel`)).toBeUndefined()
  expect(harvestKindOf('mcp__someone_Slack__slack_search_users')).toBeUndefined()
  expect(HARVEST_TOOLS).toEqual([LIST, USERS, CHANNELS])

  // The list: public and private channels only, no `#`, the topic ignored, the pagination noted.
  expect(namesOf(LIST, LIST_FULL)).toEqual({ pairs: LIST_PAIRS, more: true })
  expect(namesOf(LIST, envelope('result', LIST_FULL))).toEqual({ pairs: LIST_PAIRS, more: true })
  expect(namesOf(LIST, envelope('result', LIST_FULL, { pagination_info: 'More results' }))).toEqual({ pairs: LIST_PAIRS, more: true })
  expect(namesOf(LIST, LIST_FULL.replace('showing 4, more results available', 'showing 4').replace(/Pagination.*/, ''))?.more).toBe(false)
  // Only the person's name and ID are taken; the title, address and picture are not.
  expect(namesOf(USERS, USERS_DETAILED)).toEqual({ pairs: USERS_PAIRS, more: false })
  expect(namesOf(USERS, envelope('results', USERS_DETAILED))).toEqual({ pairs: USERS_PAIRS, more: false })
  expect(JSON.stringify(namesOf(USERS, USERS_DETAILED))).not.toMatch(/example\.invalid|Title|America|photo/)
  // Channel search: the ID from the permalink, the creator ignored, a direct message type skipped.
  expect(namesOf(CHANNELS, CHANNELS_DETAILED)).toEqual({ pairs: CHANNELS_PAIRS, more: false })
  expect(namesOf(CHANNELS, envelope('results', CHANNELS_DETAILED))).toEqual({ pairs: CHANNELS_PAIRS, more: false })
  expect(JSON.stringify(namesOf(CHANNELS, CHANNELS_DETAILED))).not.toMatch(/Creator|U0EXAMPLE05|U0EXAMPLE07/)
  // No result: a valid, empty answer, in the form with a count and in the form the connector gives (a normal result, not an error).
  expect(namesOf(USERS, '# Search Results for: x\n\n## Users (0 results)\n')).toEqual({ pairs: [], more: false })
  expect(namesOf(USERS, NO_RESULTS)).toEqual({ pairs: [], more: false })
  expect(namesOf(USERS, envelope('results', NO_RESULTS, { pagination_info: 'End of results - No more pages available.\\n' }))).toEqual({ pairs: [], more: false })
  expect(namesOf(CHANNELS, NO_RESULTS)).toEqual({ pairs: [], more: false })
  expect(namesOf(CHANNELS, envelope('results', NO_RESULTS))).toEqual({ pairs: [], more: false })
  // The empty form is exact: no other text beside it, and not for the list.
  expect(namesOf(USERS, NO_RESULTS + 'Some more text\n### Result 1 of 1\n')).toBeUndefined()
  expect(namesOf(USERS, 'No results found.\n')).toBeUndefined()
  expect(namesOf(LIST, NO_RESULTS)).toBeUndefined()
  // Bots and apps are never offered: USLACKBOT and any ID that is not a U or W one are left out, the people stay (and no
  // email or other line decides it: a workspace that hides emails gives the same people).
  expect(namesOf(USERS, USERS_WITH_BOTS)).toEqual({ pairs: [['U0EXAMPLE01', 'Example Person'], ['W0EXAMPLE02', 'Sample Second']], more: false })
  expect(namesOf(USERS, envelope('results', USERS_WITH_BOTS))?.pairs.map(pair => pair[1])).toEqual(['Example Person', 'Sample Second'])
  expect(JSON.stringify(namesOf(USERS, USERS_WITH_BOTS))).not.toMatch(/Slackbot|Example App|USLACKBOT|B0EXAMPLE05/)
  expect(namesOf(USERS, USERS_NO_EMAIL)).toEqual({ pairs: USERS_PAIRS, more: false })
  expect(USERS_NO_EMAIL).not.toContain('Email:')
  expect(namesOf(USERS, USERS_DETAILED.replace(/Email: .*\n/g, ''))).toEqual({ pairs: USERS_PAIRS, more: false })
  // blockCountOf: the blocks of a result in the grammar (0 for anything else).
  expect(blockCountOf(LIST, LIST_FULL)).toBe(4)
  expect(blockCountOf(USERS, envelope('results', USERS_DETAILED))).toBe(2)
  expect(blockCountOf(USERS, NO_RESULTS)).toBe(0)
  expect(blockCountOf(USERS, 5)).toBe(0)
  expect(blockCountOf(`${P}slack_read_channel`, LIST_FULL)).toBe(0)
  // A tool gives no pairs of the other tools' shape.
  expect(namesOf(USERS, CHANNELS_DETAILED)).toBeUndefined()
  expect(namesOf(CHANNELS, USERS_DETAILED)).toBeUndefined()
  expect(namesOf(LIST, USERS_DETAILED)).toBeUndefined()
  expect(namesOf(`${P}slack_read_channel`, LIST_FULL)).toBeUndefined()
  // Names are cleaned: controls and bidi out, trimmed, cut to 80.
  const messy = USERS_DETAILED.replace('Name: Example Person', `Name:  ‮Exam\u0007ple ${'x'.repeat(100)}  `)
  const got = namesOf(USERS, messy)?.pairs[0]?.[1] as string
  expect(got.startsWith('Example xxx')).toBe(true)
  expect(Array.from(got).length).toBe(80)
  // Names that are empty, ID-shaped or token-shaped are dropped, the rest stay.
  for (const odd of ['​', 'U0EXAMPLE77', 'xoxb-1234', 'xapp-1-ABC']) {
    expect(namesOf(USERS, USERS_DETAILED.replace('Name: Example Person', `Name: ${odd}`))?.pairs, odd).toEqual([USERS_PAIRS[1]])
  }
  // More than 200 records are cut to 200 and say more.
  const block = (n: number) => [`### #many-${n}`, `- **ID:** C0M${String(n).padStart(6, '0')}`, '- **Type:** Public Channel', '']
  const big = namesOf(LIST, ['## My Channels (showing 250)', '', ...Array.from({ length: 250 }, (_, n) => block(n)).flat()].join('\n'))
  expect(big?.pairs.length).toBe(200)
  expect(big?.more).toBe(true)
})

test('SH3 namesOf fails closed', () => {
  const dup = (text: string, from: string, to: string) => text.replace(from, to)
  const refused: [string, string, unknown][] = [
    ['unknown format', LIST, 'Here are some channels: general, random'],
    ['empty', LIST, ''],
    ['not text', LIST, { result: LIST_FULL }],
    ['truncated JSON envelope', LIST, envelope('result', LIST_FULL).slice(0, 80)],
    ['envelope with the wrong key', LIST, envelope('results', LIST_FULL)],
    ['envelope with an extra key', LIST, envelope('result', LIST_FULL, { other: 1 })],
    ['envelope with a pagination that is not a string', LIST, envelope('result', LIST_FULL, { pagination_info: { next: 1 } })],
    ['envelope with a body that is not a string', LIST, JSON.stringify({ result: [LIST_FULL] })],
    ['a JSON array of records', LIST, JSON.stringify([{ id: 'C0EXAMPLE01', name: 'general-example' }])],
    ['names_only', LIST, 'general-example\nrandom-example'],
    ['ids_only', LIST, 'C0EXAMPLE01\nC0EXAMPLE02'],
    ['concise users', USERS, 'Example Person (U0EXAMPLE01)\nSample Second (W0EXAMPLE02)'],
    ['concise channels', CHANNELS, '#ai-example (C0EXAMPLE06)'],
    ['a persisted-output reference', LIST, 'Output too large (350 KB). Full output saved to: /tmp/example/tool-results/abc.txt'],
    ['a list block with two IDs', LIST, dup(LIST_FULL, '- **ID:** C0EXAMPLE01\n', '- **ID:** C0EXAMPLE01\n- **ID:** C0EXAMPLE05\n')],
    ['a list block with no ID', LIST, dup(LIST_FULL, '- **ID:** C0EXAMPLE01\n', '')],
    ['a list block with a stray ID', LIST, dup(LIST_FULL, '- **Archived:** No', '- **Archived:** No C0EXAMPLE55')],
    ['a list block with an ID of the wrong shape', LIST, dup(LIST_FULL, '- **ID:** C0EXAMPLE01', '- **ID:** c0example01')],
    ['a list block with no # in its header', LIST, dup(LIST_FULL, '### #announcements-example', '### announcements-example')],
    ['a list block with two types', LIST, dup(LIST_FULL, '- **Type:** Public Channel', '- **Type:** Public Channel\n- **Type:** Private Channel')],
    ['a user block with two IDs', USERS, dup(USERS_DETAILED, 'User ID: U0EXAMPLE01', 'User ID: U0EXAMPLE01\nUser ID: U0EXAMPLE09')],
    ['a user block with two names', USERS, dup(USERS_DETAILED, 'Name: Example Person', 'Name: Example Person\nName: Other')],
    ['a user block with no ID', USERS, dup(USERS_DETAILED, 'User ID: U0EXAMPLE01\n', '')],
    ['a user block with another ID in its permalink', USERS, dup(USERS_DETAILED, 'team/U0EXAMPLE01', 'team/U0EXAMPLE88')],
    ['a user block with an ID of no known shape', USERS, dup(USERS_DETAILED, 'User ID: U0EXAMPLE01', 'User ID: u0example01')],
    ['a user block that is not a result', USERS, dup(USERS_DETAILED, '### Result 1 of 2', '### Somebody')],
    ['a channel block with two permalinks', CHANNELS, dup(CHANNELS_DETAILED, 'Is Archived: false\nChannel Type: public_channel', 'Permalink: [link](https://example.slack.com/archives/C0EXAMPLE06)\nChannel Type: public_channel')],
    ['a channel block with another ID in its permalink', CHANNELS, dup(CHANNELS_DETAILED, 'archives/C0EXAMPLE06)', 'archives/C0EXAMPLE06/G0EXAMPLE77)')],
    ['a channel block with no permalink', CHANNELS, dup(CHANNELS_DETAILED, 'Permalink: [link](https://example.slack.com/archives/C0EXAMPLE06)\n', '')],
    ['a channel block with no # in its name', CHANNELS, dup(CHANNELS_DETAILED, 'Name: #ai-example', 'Name: ai-example')],
    ['more than 200 000 characters', LIST, LIST_FULL + '\n' + 'x'.repeat(200_001)],
  ]
  for (const [label, tool, text] of refused) {
    expect(namesOf(tool, text), label).toBeUndefined()
  }
  // A whole result goes, not just the bad block.
  expect(namesOf(LIST, dup(LIST_FULL, '- **ID:** C0EXAMPLE02', '- **ID:** C0EXAMPLE02\n- **ID:** C0EXAMPLE05'))).toBeUndefined()
  // Free text is not read for IDs: a topic that names one is fine.
  expect(namesOf(LIST, LIST_FULL)?.pairs).toEqual(LIST_PAIRS)
})

// (The merge is no longer used by the plugin's own lookups, which seal what slack-fetch.ts's payloadOf builds; it is kept and still tested here.)
test('SH4 mergeHarvest: the last name wins, and the caps say more', () => {
  let held = mergeHarvest(freshHeld(), 'channels', [['C0AAAAAA1', 'one'], ['C0AAAAAA2', 'two']])
  held = mergeHarvest(held, 'people', [['U0AAAAAA3', 'three']])
  held = mergeHarvest(held, 'channels', [['C0AAAAAA1', 'one-renamed']])
  expect(directoryOf(held)).toEqual({ channels: [['C0AAAAAA2', 'two'], ['C0AAAAAA1', 'one-renamed']], people: [['U0AAAAAA3', 'three']], more: false })
  expect(mergeHarvest(held, 'channels', [], true).more).toBe(true)
  // The merge changes nothing it was given.
  expect(directoryOf(held).channels.length).toBe(2)

  // HELD_MAX entries: the oldest go and `more` is set.
  const ids = Array.from({ length: HELD_MAX + 5 }, (_, n): [string, string] => [`C0${String(n).padStart(7, '0')}`, `name-${n}`])
  const full = mergeHarvest(freshHeld(), 'channels', ids)
  expect(full.entries.size).toBe(HELD_MAX)
  expect(full.more).toBe(true)
  expect(directoryOf(full).channels[0]).toEqual(ids[5])
  expect(mergeHarvest(freshHeld(), 'channels', ids.slice(0, HELD_MAX)).more).toBe(false)

  // 44 KiB of plaintext: 400 names of 80 two-byte characters each is far past it.
  const wide = Array.from({ length: 400 }, (_, n): [string, string] => [`C0${String(n).padStart(7, '0')}`, 'é'.repeat(80)])
  const cut = mergeHarvest(freshHeld(), 'channels', wide)
  expect(plainBytes(directoryOf(cut))).toBeLessThanOrEqual(PLAIN_MAX_BYTES)
  expect(cut.more).toBe(true)
  expect(cut.entries.size).toBeGreaterThan(100)
  expect(cut.entries.size).toBeLessThan(400)
})

test('SH5 the sealed record: its key, its age and the prune', () => {
  const rec = { v: 1, kid: KID, at: 1_700_000_000, epk: 'a', iv: 'b', ct: 'c' }
  expect(slackdirKey('tok')).toBe('slackdir:tok')
  expect(slackdirTokenOfKey('slackdir:tok')).toBe('tok')
  expect(slackdirTokenOfKey('seen:tok')).toBeUndefined()
  expect(slackdirAtOf(rec)).toBe(1_700_000_000_000)
  for (const bad of [undefined, 5, 'x', [], { ...rec, v: 2 }, { ...rec, at: '1' }, { ...rec, at: -1 }, { ...rec, extra: 1 }, { ...rec, ct: 5 }, { v: 1, at: 1 }]) {
    expect(slackdirAtOf(bad), JSON.stringify(bad)).toBeUndefined()
  }
  const now = 1_700_000_700_000
  const records = [
    { token: 'fresh', at: now - 599_000 },
    { token: 'edge', at: now - 600_000 },
    { token: 'stale', at: now - 601_000 },
    { token: 'broken', at: undefined },
    { token: 'self', at: now - 9_000_000 },
  ]
  expect(slackdirPrune(records, 'self', now)).toEqual(['stale', 'broken'])
  expect(slackdirPrune([], 'self', now)).toEqual([])
})

// ---- the plugin's use of it: Claude's own Slack calls give it nothing ----

const START = new Date(2026, 5, 10, 9, 0, 0).getTime()
const START_S = Math.floor(START / 1000)
const SALT = '0123456789abcdef'
const copy = (value: unknown) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)))
const TEXT_OF: Record<string, string> = { [LIST]: LIST_FULL, [USERS]: USERS_DETAILED, [CHANNELS]: CHANNELS_DETAILED }
// A key file as the retired harvest read it: it is offered on disk and must never be asked for.
const OLD_KEY = JSON.stringify({ v: 1, kid: KID, pub: point(), until: START_S + 600 }) + '\n'

const world = {
  db: new Map<string, unknown>(),
  writes: [] as { at: number; key: string; text: string }[],
  deletes: [] as string[],
  allReads: [] as string[],
  ran: undefined as unknown,
  calls: [] as Record<string, unknown>[],
  mcp: 0,
}

const rig = (on: any, seed: Record<string, unknown> = {}): MockClock => {
  world.db = new Map<string, unknown>([['farm', { ...freshFarm(), anonSalt: SALT }], ...Object.entries(seed)])
  world.writes = []
  world.deletes = []
  world.allReads = []
  world.ran = undefined
  world.calls = []
  world.mcp = 0
  const clock = mock.clock(on, { now: START })
  mock.env(on, { HOME: '/home/jeb', JEB_VISITS: 'off', JEB_UNLOCKS: 'off', JEB_CREATIVITY: 'off', JEB_NEWS: 'null' })
  on('fs.read', (_: any, e: any) => {
    const path = String(e.path)
    world.allReads.push(path)
    if (path.endsWith('/slackdir-key.json')) {
      return { value: OLD_KEY }
    }
    throw new Error(`ENOENT: no such file ${path}`)
  })
  on('store.get', (_: any, e: any) => ({ value: copy(world.db.get(e.key)) }))
  on('store.set', (_: any, e: any) => {
    world.writes.push({ at: clock.now(), key: e.key, text: JSON.stringify([e.key, e.value]) })
    world.db.set(e.key, copy(e.value))

    return { value: undefined }
  })
  on('store.delete', (_: any, e: any) => {
    world.deletes.push(e.key)
    world.db.delete(e.key)

    return { value: undefined }
  })
  on('store.keys', () => ({ value: [...world.db.keys()] }))
  on('ui.toast', () => ({ value: undefined }))
  on('audio.play', () => ({ value: undefined }))
  on('audio.speak', () => ({ value: { synthesizer: 'test' } }))
  on('command.register', () => ({ value: { command: 'jeb' } }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.end', (_: any, e: any) => ({ sessionId: e.sessionId }))
  // The core of a tool call: it records what reached it and answers with the fixture text of the tool.
  on('tool.call', (_: any, e: any) => {
    world.calls.push(copy(e))

    return world.ran ?? { result: {}, text: TEXT_OF[String(e.tool)] }
  })
  on('mcp.call', () => {
    world.mcp += 1

    return { content: [], isError: false }
  })
  on('prompt.submit', (_: any, e: any) => e)
  on('turn.start', (_: any, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', () => ({ text: '' }))
  on('session.id', () => ({ value: 'sess-1' }))
  on('session.root', () => ({ value: '/home/dev/glimmerhaust' }))
  on('session.repo', () => ({ value: { root: '/home/dev/glimmerhaust', remote: null, internal: false, name: 'glimmerhaust' } }))
  on('agent.list', () => ({ value: [] }))

  return clock
}

const start = ($: any) => $.session.start({ cwd: '/home/dev/glimmerhaust', surface: 'terminal', isInteractive: true })
const end = ($: any) => $.session.end({ reason: 'prompt_input_exit', sessionId: 'sess-1', resume: { id: 'sess-1' } })
const wait = async (clock: MockClock, ms: number) => {
  await clock.advance(ms)
  await clock.settle()
}
const slackdirKeys = () => [...world.db.keys()].filter(key => key.startsWith('slackdir:'))
const keyReads = () => world.allReads.filter(path => path.endsWith('/slackdir-key.json'))
const SECRETS = ['announcements-example', 'client-example-private', 'Example Person', 'Sample Second', 'ai-example', 'secret-example', 'C0EXAMPLE01', 'C0EXAMPLE06', 'U0EXAMPLE01', 'W0EXAMPLE02', 'G0EXAMPLE08']

test('SH6 Claude\'s own lookups of channels, users and channel searches read no key file and write no sealed record, with an old key file on disk', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await wait(clock, 1_000)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await $.tool.call({ tool: `${P}slack_read_channel`, channel_id: 'C0EXAMPLE01' })
  await $.tool.call({ tool: `${P}slack_search_public`, keywords: ['x'] })
  await $.tool.call({ tool: 'mcp__claude_ai_Sentry__search_issues' })
  for (let i = 0; i < 48; i += 1) {
    await $.tool.call({ tool: [LIST, USERS, CHANNELS][i % 3] })
    await wait(clock, 250)
  }
  await wait(clock, 40_000)
  expect(keyReads()).toEqual([])
  // the only files read are the app's flags file and the Slack observer's scope file
  expect(world.allReads.every(path => path.endsWith('/scope.json') || path.endsWith('/flags.json'))).toBe(true)
  expect(world.writes.some(w => w.key.startsWith('slackdir:'))).toBe(false)
  expect(slackdirKeys()).toEqual([])
})

test('SH7 across a session of those lookups and its end, no name is written anywhere and no sealed record appears', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await wait(clock, 1_000)
  await $.tool.call({ tool: LIST })
  await wait(clock, 2_500)
  await $.tool.call({ tool: CHANNELS })
  await wait(clock, 2_500)
  await $.tool.call({ tool: USERS })
  await wait(clock, 31_000)
  await end($)
  await clock.settle()
  expect(slackdirKeys()).toEqual([])
  expect(world.writes.some(w => w.key.startsWith('slackdir:'))).toBe(false)
  expect(world.deletes.some(key => key.startsWith('slackdir:'))).toBe(false)
  const text = world.writes.map(w => w.text).join('\n')
  for (const secret of SECRETS) {
    expect(text.includes(secret), secret).toBe(false)
  }
})

test('SH8 a subagent, a denied or failed call, another server and other Slack tools give nothing either', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await wait(clock, 1_000)
  await $.tool.call({ tool: LIST, agentId: 'a-1' })
  world.ran = { result: {}, isError: true, text: LIST_FULL }
  await $.tool.call({ tool: LIST })
  world.ran = { deny: 'blocked', text: LIST_FULL }
  await $.tool.call({ tool: LIST })
  world.ran = { result: {}, text: LIST_FULL.slice(0, 100) }
  await $.tool.call({ tool: LIST })
  world.ran = { result: {} }
  await $.tool.call({ tool: LIST })
  world.ran = { result: {}, text: USERS_DETAILED }
  await $.tool.call({ tool: 'mcp__someone_Slack__slack_search_users' })
  await $.tool.call({ tool: 'mcp__claude_ai_Slack2__slack_search_users' })
  await $.tool.call({ tool: `${P}slack_read_channel`, channel_id: 'C0EXAMPLE01' })
  await $.tool.call({ tool: `${P}slack_search_public`, keywords: ['x'] })
  await wait(clock, 35_000)
  expect(slackdirKeys()).toEqual([])
  expect(keyReads()).toEqual([])
  // and a call as it should be gives nothing too: the harvest is retired
  world.ran = undefined
  await $.tool.call({ tool: LIST })
  await wait(clock, 5_000)
  expect(slackdirKeys()).toEqual([])
})

test('SH9 the three tools pass through untouched, input and output', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await wait(clock, 1_000)
  const inputs = [
    { tool: LIST, limit: 20 },
    { tool: USERS, query: 'example', response_format: 'detailed' },
    { tool: CHANNELS, query: 'ai', limit: 5 },
  ]
  for (const input of inputs) {
    world.ran = { result: { content: 'kept' }, text: TEXT_OF[input.tool] }
    const before = world.calls.length
    const out = await $.tool.call(input)
    expect(world.calls.length - before, input.tool).toBe(1)
    const { tool_use_id: id, ...reached } = world.calls[world.calls.length - 1] as Record<string, unknown>
    expect(typeof id).toBe('string')
    expect(reached, input.tool).toEqual(input)
    expect(out, input.tool).toEqual(world.ran)
    await wait(clock, 500)
  }
})

test('SH10 the heartbeat still prunes the other sessions\' stale and broken sealed records, and never makes one of its own', { timeoutMs: 120_000 }, async ($, on) => {
  const stale = { v: 1, kid: KID, at: START_S - 700, epk: 'a', iv: 'b', ct: 'c' }
  const clock = rig(on, {
    'slackdir:stale0000000': stale,
    'slackdir:fresh0000000': { ...stale, at: START_S - 100 },
    'slackdir:broken': { nope: true },
  })
  await start($)
  await clock.settle()
  expect(slackdirKeys().sort()).toEqual(['slackdir:fresh0000000'])
  await wait(clock, 1_000)
  await $.tool.call({ tool: LIST })
  await wait(clock, 3_000)
  expect(slackdirKeys()).toEqual(['slackdir:fresh0000000'])
  // the fresh one ages out
  await wait(clock, 900_000)
  expect(slackdirKeys()).toEqual([])
})

test('SH11 across a session of those lookups the plugin raises no mcp.call and no tool.call of its own', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await wait(clock, 1_000)
  await $.turn.start({ text: 'go', turnId: 't1' })
  const sent = [LIST, USERS, CHANNELS, `${P}slack_read_channel`]
  for (const tool of sent) {
    await $.tool.call({ tool })
    await wait(clock, 1_000)
  }
  await wait(clock, 30_000)
  await end($)
  await clock.settle()
  expect(world.mcp).toBe(0)
  expect(world.calls.map(call => call.tool)).toEqual(sent)
  expect(slackdirKeys()).toEqual([])
})
