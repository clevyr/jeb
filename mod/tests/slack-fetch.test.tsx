import { expect, mock, test } from 'claude-code/testing'
import type { MockClock } from 'claude-code/testing'

import { liveTokenOf, sessionKeyOf } from '../hooks/anonymize'
import { FLAGS_MAX_BYTES, isDropsOffByApp } from '../hooks/flags'
import { freshFarm } from '../hooks/homestead'
import { WRITE_TOOL_NAMES } from '../hooks/observe'
import {
  ACK_MS,
  argsFor,
  CHECK_GAP_MS,
  cursorOf,
  EMPTY_AFTER_MS,
  failureOf,
  FOUND_MAX,
  freshLoadState,
  HUNG_MS,
  isCheckDue,
  isClaimer,
  isPollDue,
  isRetryDue,
  isStartupDue,
  isWarmupRetry,
  keywordsOf,
  LIST_MAX,
  loadOf,
  lookupName,
  PAGE_MAX,
  payloadOf,
  Q_MAX,
  recentOf,
  SEARCH_MAX,
  STARTUP_MS,
  textOfMcp,
  WARMUP_GAP_MS,
  WARMUP_MS,
  WARMUP_TRIES,
  WINDOW_MS,
} from '../hooks/slack-fetch'
import { aesGcmOpen, hkdfSha256, p256Shared } from '../hooks/slack-crypto'
import { harvestKindOf, PLAIN_MAX_BYTES } from '../hooks/slack-harvest'
import { SLACK_READ_ALLOW } from '../hooks/slack-read'
import { SLACKDIR_VECTOR } from './fixtures/slackdir-vector'
import { CHANNELS_DETAILED, CHANNELS_PAIRS, envelope, LIST_FULL, NO_RESULTS, USERS_DETAILED, USERS_PAIRS } from './fixtures/slack-harvest-samples'

// The plugin's own Slack lookups, while the desktop's "Load Slack names" setting is on: the pure pieces by return value, and the
// plugin by what reaches the connector (a spy), what it reads and what it seals. This is the one place Jeb calls Slack, so
// the file is locked. Names, IDs and cursors here are placeholders.

const KID = '0123456789abcdef0123456789abcdef'
const NOW = 1_800_000_000
const point = (first = 4) => {
  const bytes = new Uint8Array(65).fill(7)
  bytes[0] = first

  return btoa(String.fromCharCode(...bytes))
}
const signalOf = (over: Record<string, unknown> = {}) => ({ k: '', kid: KID, lr: 0, pub: point(), q: '', seq: 0, until: NOW + 600, v: 1, w: 0, ...over })
const flagsText = (over: Record<string, unknown> = {}, other: Record<string, unknown> = { creativeDrops: true }) => JSON.stringify({ ...other, slackLoad: signalOf(over) }) + '\n'

test('SF1 loadOf accepts the canonical signal beside the other flags, and nothing else', () => {
  const got = loadOf(flagsText({ k: 'users', q: 'exam', seq: 3, lr: 2, w: 1 }), NOW)
  expect(got?.kid).toBe(KID)
  expect(got?.until).toBe(NOW + 600)
  expect(got?.seq).toBe(3)
  expect(got?.lr).toBe(2)
  expect(got?.k).toBe('users')
  expect(got?.q).toBe('exam')
  expect(got?.w).toBe(1)
  expect(got?.pub.length).toBe(65)
  expect(loadOf(flagsText({ k: 'channels' }), NOW)?.k).toBe('channels')
  expect(loadOf(flagsText({}), NOW)?.k).toBe('')
  expect(loadOf(flagsText({}), NOW)?.w).toBe(0)
  // beside creativeDrops, the setting `slackNames` and unknown keys
  expect(loadOf(flagsText({}, { creativeDrops: false, later: [1, 2] }), NOW)?.kid).toBe(KID)
  expect(loadOf(flagsText({}, { creativeDrops: true, slackNames: true }), NOW)?.kid).toBe(KID)
  expect(loadOf(flagsText({}, { slackNames: false }), NOW)?.kid).toBe(KID)
  expect(loadOf(flagsText({ until: NOW + 900 }), NOW)).toBeDefined()
  expect(loadOf(flagsText({ q: 'é'.repeat(Q_MAX) }), NOW)?.q.length).toBe(Q_MAX)
  expect(loadOf(flagsText({ lr: 2 ** 53 - 1, seq: 2 ** 53 - 1 }), NOW)?.lr).toBe(2 ** 53 - 1)
  // the app numbers its requests from the clock: about 1.8e9, not 1, 2, 3
  expect(loadOf(flagsText({ lr: 1_800_000_123, seq: 1_800_000_456 }), NOW)).toMatchObject({ lr: 1_800_000_123, seq: 1_800_000_456 })

  const { kid, ...noKid } = signalOf()
  const { w, ...noW } = signalOf()
  const { v, ...noV } = signalOf()
  const bad: unknown[] = [
    undefined,
    5,
    '',
    'nope',
    '[]',
    '{}',
    '{"creativeDrops":true}',
    JSON.stringify({ slackLoad: noKid }),
    JSON.stringify({ slackLoad: noW }),
    JSON.stringify({ slackLoad: noV }),
    JSON.stringify({ slackLoad: [] }),
    JSON.stringify({ slackLoad: 'x' }),
    flagsText({ extra: 1 }),
    flagsText({ v: 2 }),
    flagsText({ v: '1' }),
    flagsText({ k: 'people' }),
    flagsText({ k: 'list' }),
    flagsText({ k: 'USERS' }),
    flagsText({ k: null }),
    flagsText({ k: 1 }),
    flagsText({ w: 2 }),
    flagsText({ w: -1 }),
    flagsText({ w: true }),
    flagsText({ w: '1' }),
    flagsText({ kid: KID.toUpperCase() }),
    flagsText({ kid: KID.slice(1) }),
    flagsText({ pub: point(2) }),
    flagsText({ pub: point().slice(4) }),
    flagsText({ pub: 5 }),
    flagsText({ until: NOW }),
    flagsText({ until: NOW - 5 }),
    flagsText({ until: NOW + 901 }),
    flagsText({ until: String(NOW + 60) }),
    flagsText({ lr: -1 }),
    flagsText({ lr: 1.5 }),
    flagsText({ lr: '1' }),
    flagsText({ lr: 2 ** 60 }),
    flagsText({ lr: null }),
    flagsText({ seq: -1 }),
    flagsText({ seq: 1.5 }),
    flagsText({ seq: '1' }),
    flagsText({ seq: 2 ** 60 }),
    flagsText({ q: 5 }),
    flagsText({ q: 'x'.repeat(Q_MAX + 1) }),
    flagsText({}, { pad: 'x'.repeat(FLAGS_MAX_BYTES) }),
    flagsText({ q: 'é'.repeat(Q_MAX) }, { pad: 'é'.repeat(1900) }),
  ]
  for (const text of bad) {
    expect(loadOf(text, NOW), String(text).slice(0, 70)).toBeUndefined()
  }
  // The old collecting signal is not read, with or without a load beside it.
  const old = { v: 1, kid: KID, pub: point(), q: '', seq: 0, until: NOW + 600 }
  expect(loadOf(JSON.stringify({ slackCollect: old }), NOW)).toBeUndefined()
  expect(loadOf(JSON.stringify({ slackCollect: old, slackLoad: signalOf({ lr: 4 }) }), NOW)?.lr).toBe(4)
  expect(loadOf(JSON.stringify({ slackCollect: old, slackLoad: { ...old } }), NOW)).toBeUndefined()
})

test('SF2 the drops flag reads the same with and without the load signal and the setting', () => {
  const cases: [string, boolean][] = [
    ['{"creativeDrops":false}', true],
    ['{"creativeDrops":false,"later":1}', true],
    ['{"creativeDrops":true}', false],
    ['{}', false],
    ['{"creativeDrops":"false"}', false],
    ['{"creativeDrops":0}', false],
    ['[false]', false],
    ['not json', false],
  ]
  for (const [text, off] of cases) {
    expect(isDropsOffByApp(text), text).toBe(off)
    if (text.startsWith('{') && text.endsWith('}') && text !== '{}') {
      expect(isDropsOffByApp(text.replace(/\}$/, `,"slackLoad":${JSON.stringify(signalOf())}}`)), text).toBe(off)
      expect(isDropsOffByApp(text.replace(/\}$/, `,"slackNames":true,"slackLoad":${JSON.stringify(signalOf({ lr: 1, w: 1 }))}}`)), text).toBe(off)
      expect(isDropsOffByApp(text.replace(/\}$/, ',"slackNames":false}')), text).toBe(off)
    }
  }
  expect(isDropsOffByApp(flagsText({}, { creativeDrops: false }))).toBe(true)
  expect(isDropsOffByApp(flagsText({}, {}))).toBe(false)
  expect(isDropsOffByApp(flagsText({}, { creativeDrops: false, slackNames: true }))).toBe(true)
})

test('SF3 keywordsOf and argsFor: the words, and the only argument objects ever sent', () => {
  expect(keywordsOf('exam')).toEqual(['exam'])
  expect(keywordsOf('  Example   Person ')).toEqual(['Example', 'Person'])
  expect(keywordsOf('a b c d e')).toEqual(['a', 'b', 'c'])
  expect(keywordsOf('ab')).toEqual([])
  expect(keywordsOf('a b')).toEqual([])
  expect(keywordsOf('a b c')).toEqual(['a', 'b', 'c'])
  expect(keywordsOf('"quoted" exa\u0007mple ‮bidi')).toEqual(['quoted', 'example', 'bidi'])
  expect(keywordsOf('x'.repeat(50))).toEqual(['x'.repeat(32)])
  expect(keywordsOf('')).toEqual([])
  expect(keywordsOf(5)).toEqual([])
  // a leading `-` means "leave this out" to the search, so it is not sent
  expect(keywordsOf('-exam')).toEqual(['exam'])
  expect(keywordsOf('--exam -ple')).toEqual(['exam', 'ple'])
  expect(keywordsOf('Example -Person')).toEqual(['Example', 'Person'])
  expect(keywordsOf('x-ray')).toEqual(['x-ray'])
  expect(keywordsOf('-')).toEqual([])
  expect(keywordsOf('- - -')).toEqual([])
  expect(keywordsOf('-"-ab')).toEqual([])
  expect(keywordsOf('-a -b -c')).toEqual(['a', 'b', 'c'])
  expect(keywordsOf('-ab')).toEqual([])
  for (const word of keywordsOf('-one --two ---three')) {
    expect(word.startsWith('-')).toBe(false)
  }

  const list = argsFor('list')
  expect(list).toEqual({ types: 'public_channel,private_channel', exclude_archived: true, limit: 200, format: 'full' })
  expect(argsFor('list', { cursor: 'ZXhhbXBsZTE=' })).toEqual({ ...list, cursor: 'ZXhhbXBsZTE=' })
  for (const cursor of ['', 'a b', 'x'.repeat(257), 5, '"q"', 'a\nb']) {
    expect(argsFor('list', { cursor }), String(cursor)).toBeUndefined()
  }
  const users = argsFor('users', { keywords: ['exam', 'ple'] })
  expect(users).toEqual({ keywords: ['exam', 'ple'], natural_language_query: '', limit: 20, response_format: 'detailed' })
  expect(argsFor('channels', { keywords: ['exam'] })).toEqual({ keywords: ['exam'], natural_language_query: '', limit: 20, response_format: 'detailed', channel_types: 'public_channel,private_channel' })
  for (const keywords of [undefined, [], ['a', 'b', 'c', 'd'], [''], ['a b'], ['"x'], [5], 'exam', ['x'.repeat(33)]]) {
    expect(argsFor('users', { keywords }), JSON.stringify(keywords)).toBeUndefined()
  }
  // Every key of every argument object is one the allowlist gives its tool.
  const tools = { list: 'slack_list_user_channels', users: 'slack_search_users', channels: 'slack_search_channels' } as const
  for (const [kind, args] of [['list', argsFor('list', { cursor: 'abc=' })], ['users', users], ['channels', argsFor('channels', { keywords: ['exam'] })]] as const) {
    expect(lookupName(kind)).toBe(`mcp__claude_ai_Slack__${tools[kind]}`)
    expect(harvestKindOf(lookupName(kind))).toBeDefined()
    for (const key of Object.keys(args as object)) {
      expect(SLACK_READ_ALLOW[tools[kind]], `${kind} ${key}`).toContain(key)
    }
  }
  // exactly the three read tools are allowed
  expect(Object.keys(SLACK_READ_ALLOW).sort()).toEqual(['slack_list_user_channels', 'slack_search_channels', 'slack_search_users'])
})

test('SF4 cursorOf: only the one Pagination line, in its charset and length', () => {
  const page = (tail: string) => `## My Channels (showing 2, more results available)\n\n### #chan-example\n- **ID:** C0EX00001\n- **Type:** Public Channel\n\n---\n${tail}`
  const line = 'Pagination: More results available. Use cursor: "ZXhhbXBsZTE="'
  expect(cursorOf(page(`${line}\n`))).toBe('ZXhhbXBsZTE=')
  expect(cursorOf(page(line))).toBe('ZXhhbXBsZTE=')
  expect(cursorOf(JSON.stringify({ result: page(`${line}\n`) }))).toBe('ZXhhbXBsZTE=')
  expect(cursorOf(JSON.stringify({ result: page(''), pagination_info: `${line}\n` }))).toBe('ZXhhbXBsZTE=')
  expect(cursorOf(page(''))).toBeUndefined()
  expect(cursorOf(page('Pagination: End of results.\n'))).toBeUndefined()
  expect(cursorOf(page(`${line}\n${line.replace('TE=', 'Tg=')}\n`))).toBeUndefined()
  expect(cursorOf(page('Pagination: More results available. Use cursor: "bad cursor!"\n'))).toBeUndefined()
  expect(cursorOf(page(`Pagination: More results available. Use cursor: "${'x'.repeat(257)}"\n`))).toBeUndefined()
  expect(cursorOf(page('Pagination: More results available. Use cursor: ""\n'))).toBeUndefined()
  expect(cursorOf(page(`  ${line}\n`))).toBeUndefined()
  expect(cursorOf(page(`text ${line}\n`))).toBeUndefined()
  expect(cursorOf(JSON.stringify({ other: page(`${line}\n`) }))).toBeUndefined()
  expect(cursorOf(JSON.stringify({ result: page(''), pagination_info: 5 }))).toBeUndefined()
  expect(cursorOf(undefined)).toBeUndefined()
  expect(cursorOf(5)).toBeUndefined()
})

test('SF5 textOfMcp joins text blocks and refuses an error, no content or another block', () => {
  expect(textOfMcp({ content: [{ type: 'text', text: 'one' }], isError: false })).toBe('one')
  expect(textOfMcp({ content: [{ type: 'text', text: 'one' }, { type: 'text', text: 'two' }] })).toBe('one\ntwo')
  expect(textOfMcp({ content: [{ type: 'text', text: 'one' }], isError: true })).toBeUndefined()
  expect(textOfMcp({ content: [], isError: false })).toBeUndefined()
  expect(textOfMcp({ isError: false })).toBeUndefined()
  expect(textOfMcp({ content: [{ type: 'text', text: 'one' }, { type: 'image', data: 'x' }] })).toBeUndefined()
  expect(textOfMcp({ content: [{ type: 'text', text: 5 }] })).toBeUndefined()
  expect(textOfMcp({ content: 'one' })).toBeUndefined()
  expect(textOfMcp(undefined)).toBeUndefined()
  expect(textOfMcp('one')).toBeUndefined()
})

test('SF5b isClaimer: a fresh record of the same key under a lower token wins; its own, stale, other-key and higher ones do not', () => {
  const now = 1_700_000_000_000
  const rec = (token: string, over: Record<string, unknown> = {}) => ({ token, kid: KID, atMs: now - 10_000, ...over })
  expect(isClaimer([], 'm', KID, now)).toBe(true)
  expect(isClaimer([rec('a')], 'm', KID, now)).toBe(false)
  expect(isClaimer([rec('z')], 'm', KID, now)).toBe(true)
  expect(isClaimer([rec('m')], 'm', KID, now)).toBe(true)
  expect(isClaimer([rec('a', { atMs: now - 90_000 })], 'm', KID, now)).toBe(false)
  expect(isClaimer([rec('a', { atMs: now - 90_001 })], 'm', KID, now)).toBe(true)
  expect(isClaimer([rec('a', { atMs: now + 91_000 })], 'm', KID, now)).toBe(true)
  expect(isClaimer([rec('a', { kid: 'other' })], 'm', KID, now)).toBe(true)
  expect(isClaimer([rec('a', { atMs: undefined })], 'm', KID, now)).toBe(true)
  expect(isClaimer([rec('z'), rec('b', { atMs: now - 200_000 }), rec('a')], 'm', KID, now)).toBe(false)
})

test('SF5c isCheckDue: not under 2 s, not while one is under way, yes at 2 s', () => {
  expect(CHECK_GAP_MS).toBe(2000)
  expect(isCheckDue(10_000, 0, false)).toBe(true)
  expect(isCheckDue(10_000, 8_001, false)).toBe(false)
  expect(isCheckDue(10_000, 8_000, false)).toBe(true)
  expect(isCheckDue(10_000, 8_000, true)).toBe(false)
  expect(isCheckDue(10_000, 0, true)).toBe(false)
})

test('SF5d failureOf: a throw is auth, rate limit and other errors are busy, auth words are auth; only an enum comes out', () => {
  const err = (text: string) => ({ isError: true, content: [{ type: 'text', text }] })
  expect(failureOf({ thrown: true })).toBe('auth')
  expect(failureOf({ result: err('Rate limit exceeded, try later') })).toBe('busy')
  expect(failureOf({ result: err('ratelimited') })).toBe('busy')
  expect(failureOf({ result: err('Too many requests') })).toBe('busy')
  expect(failureOf({ result: err('HTTP 429') })).toBe('busy')
  expect(failureOf({ result: err('Unauthorized') })).toBe('auth')
  expect(failureOf({ result: err('You are not connected to Slack. Please reconnect.') })).toBe('auth')
  expect(failureOf({ result: err('token_revoked') })).toBe('auth')
  expect(failureOf({ result: err('Sign in required') })).toBe('auth')
  expect(failureOf({ result: err('authentication failed') })).toBe('auth')
  // rate limit wins over a word that is also an auth word
  expect(failureOf({ result: err('rate limit on this token') })).toBe('busy')
  // any other error is busy
  expect(failureOf({ result: err('denied') })).toBe('busy')
  expect(failureOf({ result: err('') })).toBe('busy')
  expect(failureOf({ result: { isError: true } })).toBe('busy')
  expect(failureOf({ result: { isError: true, content: [{ type: 'image' }, { type: 'text', text: 'nope' }] } })).toBe('busy')
  // an answer that is not an error and has no text is not readable
  expect(failureOf({ result: { content: [], isError: false } })).toBe('unreadable')
  expect(failureOf({ result: {} })).toBe('unreadable')
  expect(failureOf({ result: undefined })).toBe('unreadable')
  expect(failureOf({ result: 'text' })).toBe('unreadable')
  // never the connector's words
  for (const result of [err('secret-token-example'), err('Unauthorized xoxb-1234'), err('rate limit')]) {
    expect(['auth', 'busy', 'hung', 'unreadable']).toContain(failureOf({ result }))
  }
})

const PAIR = (n: number, name = `example-${n}`): [string, string] => [`C0EX${String(n).padStart(5, '0')}`, name]

test('SF5e payloadOf: the exact bytes, found before channels under the cut, `more` when cut, enums, ints and pairs only', () => {
  const ack = freshLoadState()
  expect(payloadOf(ack)).toBe('{"v":2,"lr":0,"sq":0}')

  // a list in progress, then done
  const reading = { ...ack, lr: 3, lp: 'reading' as const, pg: 2, chan: [PAIR(1, 'one-example'), PAIR(2, 'two-example')] }
  expect(payloadOf(reading)).toBe('{"v":2,"lr":3,"lp":"reading","pg":2,"more":false,"chan":[["C0EX00001","one-example"],["C0EX00002","two-example"]],"sq":0}')
  expect(payloadOf({ ...reading, lp: 'done', more: true })).toBe('{"v":2,"lr":3,"lp":"done","pg":2,"more":true,"chan":[["C0EX00001","one-example"],["C0EX00002","two-example"]],"sq":0}')
  // a search only
  const searched = { ...ack, sq: 7, sk: 'users' as const, sp: 'done' as const, found: [['U0EXAMPLE01', 'Example Person'] as [string, string]] }
  expect(payloadOf(searched)).toBe('{"v":2,"lr":0,"sq":7,"sk":"users","sp":"done","found":[["U0EXAMPLE01","Example Person"]]}')
  expect(payloadOf({ ...searched, sp: 'searching', found: [] })).toBe('{"v":2,"lr":0,"sq":7,"sk":"users","sp":"searching","found":[]}')
  // both, in the order the plan gives
  expect(payloadOf({ ...reading, ...{ sq: 7, sk: 'channels' as const, sp: 'done' as const, found: [PAIR(9, 'nine-example')] } })).toBe(
    '{"v":2,"lr":3,"lp":"reading","pg":2,"more":false,"chan":[["C0EX00001","one-example"],["C0EX00002","two-example"]],"sq":7,"sk":"channels","sp":"done","found":[["C0EX00009","nine-example"]]}',
  )
  // an error carries its enum in `err`, from the phase that failed
  expect(payloadOf({ ...ack, lr: 1, lp: 'error', lerr: 'busy' })).toBe('{"v":2,"lr":1,"lp":"error","pg":0,"more":false,"chan":[],"sq":0,"err":"busy"}')
  expect(payloadOf({ ...ack, sq: 2, sk: 'users', sp: 'error', serr: 'unreadable' })).toBe('{"v":2,"lr":0,"sq":2,"sk":"users","sp":"error","found":[],"err":"unreadable"}')
  expect(payloadOf({ ...ack, lr: 1, lp: 'done', lerr: 'auth', sq: 2, sk: 'users', sp: 'error', serr: 'hung' })).toContain('"err":"hung"')
  // a leftover error of a phase that is not `error` is not sent
  expect(payloadOf({ ...ack, lr: 1, lp: 'done', lerr: 'auth' })).not.toContain('err')
  // no more than FOUND_MAX found
  const many = Array.from({ length: 30 }, (_, n) => PAIR(n))
  expect(JSON.parse(payloadOf({ ...ack, sq: 1, sk: 'channels', sp: 'done', found: many })).found.length).toBe(FOUND_MAX)

  // the cut: found stay, the oldest channels go, `more` is set, and the bytes are within the cap
  const wide = Array.from({ length: 1000 }, (_, n): [string, string] => [`C0EX${String(n).padStart(5, '0')}`, `${'é'.repeat(70)}${n}`])
  const full = { ...ack, lr: 4, lp: 'done' as const, pg: 5, chan: wide, sq: 5, sk: 'users' as const, sp: 'done' as const, found: many.slice(0, FOUND_MAX) }
  const text = payloadOf(full)
  expect(new TextEncoder().encode(text).length).toBeLessThanOrEqual(PLAIN_MAX_BYTES)
  expect(new TextEncoder().encode(text).length).toBeGreaterThan(PLAIN_MAX_BYTES - 400)
  const cut = JSON.parse(text)
  expect(cut.more).toBe(true)
  expect(cut.found).toEqual(many.slice(0, FOUND_MAX))
  expect(cut.chan.length).toBeGreaterThan(100)
  expect(cut.chan.length).toBeLessThan(1000)
  expect(cut.chan[cut.chan.length - 1]).toEqual(wide[999])
  expect(cut.chan[0]).toEqual(wide[1000 - cut.chan.length])
  // the same names but under the cap are all there and not `more`
  const small = JSON.parse(payloadOf({ ...full, chan: wide.slice(0, 50) }))
  expect(small.chan.length).toBe(50)
  expect(small.more).toBe(false)
  // nothing but enums, integers, booleans and pairs of strings
  for (const state of [reading, searched, full, { ...ack, lr: 1, lp: 'error' as const, lerr: 'hung' as const }]) {
    const parsed = JSON.parse(payloadOf(state)) as Record<string, unknown>
    expect(Object.keys(parsed).every(key => ['v', 'lr', 'lp', 'pg', 'more', 'chan', 'sq', 'sk', 'sp', 'found', 'err'].includes(key))).toBe(true)
    for (const [key, value] of Object.entries(parsed)) {
      if (key === 'chan' || key === 'found') {
        expect((value as unknown[]).every(pair => Array.isArray(pair) && pair.length === 2 && pair.every(part => typeof part === 'string'))).toBe(true)
      } else if (['lp', 'sk', 'sp', 'err'].includes(key)) {
        expect(['reading', 'done', 'error', 'users', 'channels', 'searching', 'auth', 'busy', 'hung', 'unreadable']).toContain(value)
      } else {
        expect(['number', 'boolean']).toContain(typeof value)
      }
    }
  }
})

test('SF5f isPollDue and recentOf: the poll needs the claimer, the open window and nothing in flight; the caps count a rolling window', () => {
  const base = { kid: KID, isClaimer: true, w: 1, inFlightAt: 0 }
  expect(isPollDue(base, 10_000, 0, false)).toBe(true)
  expect(isPollDue({ ...base, kid: '' }, 10_000, 0, false)).toBe(false)
  expect(isPollDue({ ...base, isClaimer: false }, 10_000, 0, false)).toBe(false)
  expect(isPollDue({ ...base, w: 0 }, 10_000, 0, false)).toBe(false)
  expect(isPollDue({ ...base, inFlightAt: 5 }, 10_000, 0, false)).toBe(false)
  expect(isPollDue(base, 10_000, 8_001, false)).toBe(false)
  expect(isPollDue(base, 10_000, 8_000, false)).toBe(true)
  expect(isPollDue(base, 10_000, 0, true)).toBe(false)
  expect([LIST_MAX, SEARCH_MAX, WINDOW_MS, EMPTY_AFTER_MS, HUNG_MS, PAGE_MAX]).toEqual([3, 40, 600_000, 120_000, 60_000, 5])
  expect(recentOf([1_000, 400_000, 700_000], 1_000_000)).toEqual([700_000])
  expect(recentOf([400_000, 400_001], 1_000_000)).toEqual([400_001])
  expect(recentOf([], 5)).toEqual([])
})

test('SF5g isStartupDue, isWarmupRetry and isRetryDue: no lookup before 5 s into a session; a throw within 120 s of the start is tried again, up to 3 calls, 10 s apart', () => {
  expect([STARTUP_MS, WARMUP_MS, WARMUP_TRIES, WARMUP_GAP_MS]).toEqual([5_000, 120_000, 3, 10_000])
  const t0 = 1_700_000_000_000
  expect(isStartupDue(t0, t0)).toBe(false)
  expect(isStartupDue(t0 + 4_999, t0)).toBe(false)
  expect(isStartupDue(t0 + 5_000, t0)).toBe(true)
  expect(isStartupDue(t0 + 3_600_000, t0)).toBe(true)
  // `throws` counts the call that just threw: the 1st and 2nd are held, the 3rd is told
  expect(isWarmupRetry(t0 + 5_000, t0, 1)).toBe(true)
  expect(isWarmupRetry(t0 + 5_000, t0, 2)).toBe(true)
  expect(isWarmupRetry(t0 + 5_000, t0, 3)).toBe(false)
  expect(isWarmupRetry(t0 + 5_000, t0, 4)).toBe(false)
  // within WARMUP_MS of the start (120 s itself is out)
  expect(isWarmupRetry(t0 + 119_999, t0, 1)).toBe(true)
  expect(isWarmupRetry(t0 + 120_000, t0, 1)).toBe(false)
  expect(isWarmupRetry(t0 + 900_000, t0, 1)).toBe(false)
  const threw = t0 + 25_000
  expect(isRetryDue(threw, threw)).toBe(false)
  expect(isRetryDue(threw + 9_999, threw)).toBe(false)
  expect(isRetryDue(threw + 10_000, threw)).toBe(true)
})

// ---- the plugin's use of it ----

const P = 'mcp__claude_ai_Slack__'
const vector = JSON.parse(SLACKDIR_VECTOR) as { app: { privateRaw: string; publicX963: string } }
const unb64 = (text: string) => Uint8Array.from(atob(text), ch => ch.charCodeAt(0))
type Plain = { v: number; lr: number; lp?: string; pg?: number; more?: boolean; chan?: [string, string][]; sq: number; sk?: string; sp?: string; found?: [string, string][]; err?: string }
const openSealed = async (sealed: { epk: string; iv: string; ct: string }, reqId: string) => {
  const text = new TextEncoder()
  const key = await hkdfSha256(p256Shared(unb64(vector.app.privateRaw), unb64(sealed.epk)), text.encode(reqId), text.encode('jeb slackdir v1'))
  const plain = aesGcmOpen(key, unb64(sealed.iv), unb64(sealed.ct))

  return plain === undefined ? undefined : (JSON.parse(new TextDecoder().decode(plain)) as Plain)
}

const START = new Date(2026, 5, 10, 9, 0, 0).getTime()
const START_S = Math.floor(START / 1000)
const SALT = '0123456789abcdef'
const TOKEN = liveTokenOf(SALT, '2026-06-10', sessionKeyOf(SALT, 'sess-1'))
const OWN = `slackdir:${TOKEN}`
const FLAGS = '/home/jeb/Library/Application Support/Jeb/flags.json'
const copy = (value: unknown) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)))
const KID2 = 'fedcba9876543210fedcba9876543210'
const SECRETS = ['chan-example', 'C0EX0', 'Example Person', 'Sample Second', 'ai-example', 'secret-example', 'zorbq', 'U0EXAMPLE01']
const ACK = { v: 2, lr: 0, sq: 0 }

type Call = { server: string; tool: string; args: Record<string, unknown>; at: number }
type Responder = (call: Call) => unknown

const world = {
  db: new Map<string, unknown>(),
  writes: [] as { at: number; key: string; text: string; value: unknown }[],
  deletes: [] as string[],
  reads: [] as { at: number; path: string }[],
  flags: undefined as string | undefined,
  mcp: [] as Call[],
  tools: [] as string[],
  respond: undefined as Responder | undefined,
  ran: undefined as unknown,
  lastPage: Infinity,
}

// A page of the channel list in the form the connector gives (a JSON envelope over markdown), with a cursor to the next.
const listPage = (n: number, prefix = 'chan-example') => {
  const block = (id: number) => [`### #${prefix}-${id}`, `- **ID:** C0EX${String(id).padStart(5, '0')}`, '- **Type:** Public Channel', '- **Archived:** No', '']
  const rows = [`## My Channels (showing 2${n < world.lastPage ? ', more results available' : ''})`, '', ...block(n * 2), ...block(n * 2 + 1), '---']
  if (n < world.lastPage) {
    rows.push(`Pagination: More results available. Use cursor: "cursor${n}="`)
  }

  return JSON.stringify({ result: rows.join('\n') + '\n' })
}
const ok = (text: string) => ({ content: [{ type: 'text', text }], isError: false })
const answer = (call: Call): unknown => {
  if (call.tool === 'slack_list_user_channels') {
    const cursor = call.args.cursor
    const n = typeof cursor === 'string' ? Number(/^cursor(\d+)=$/.exec(cursor)?.[1]) + 1 : 1

    return ok(listPage(n))
  }

  return ok(envelope('results', call.tool === 'slack_search_users' ? USERS_DETAILED : CHANNELS_DETAILED))
}

const rig = (on: any, seed: Record<string, unknown> = {}, flags: string | undefined = undefined): MockClock => {
  world.db = new Map<string, unknown>([['farm', { ...freshFarm(), anonSalt: SALT }], ...Object.entries(seed)])
  world.writes = []
  world.deletes = []
  world.reads = []
  world.flags = flags
  world.mcp = []
  world.tools = []
  world.respond = undefined
  world.ran = undefined
  world.lastPage = Infinity
  const clock = mock.clock(on, { now: START })
  mock.env(on, { HOME: '/home/jeb', JEB_VISITS: 'off', JEB_UNLOCKS: 'off', JEB_CREATIVITY: 'off', JEB_NEWS: 'null' })
  on('fs.read', (_: any, e: any) => {
    const path = String(e.path)
    world.reads.push({ at: clock.now(), path })
    if (path === FLAGS && world.flags !== undefined) {
      return { value: world.flags }
    }
    throw new Error(`ENOENT: no such file ${path}`)
  })
  on('store.get', (_: any, e: any) => ({ value: copy(world.db.get(e.key)) }))
  on('store.set', (_: any, e: any) => {
    world.writes.push({ at: clock.now(), key: e.key, text: JSON.stringify([e.key, e.value]), value: copy(e.value) })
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
  on('tool.call', (_: any, e: any) => {
    world.tools.push(String(e.tool))

    return world.ran ?? { result: {} }
  })
  on('mcp.call', async (_: any, e: any) => {
    const call: Call = { server: String(e.server), tool: String(e.tool), args: copy(e.args), at: clock.now() }
    world.mcp.push(call)

    return { value: await (world.respond ?? answer)(call) }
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

// The load signal as the app writes it, with its lease ten minutes on from the clock.
const signal = (clock: MockClock, over: Record<string, unknown> = {}) => {
  world.flags = flagsText({ pub: vector.app.publicX963, until: Math.floor(clock.now() / 1000) + 600, ...over })
}
const start = ($: any, isInteractive = true) => $.session.start({ cwd: '/home/dev/glimmerhaust', surface: 'terminal', isInteractive })
const end = ($: any) => $.session.end({ reason: 'prompt_input_exit', sessionId: 'sess-1', resume: { id: 'sess-1' } })
const nap = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))
// A seal is real work (big-number arithmetic, an async key derivation) that the mock clock does not wait for, and under load it
// can take long. So the clock is moved in steps of at most 10 s, and after each the world is let settle: until nothing has been
// written or called for a few real polls. The times asserted are still the mock clock's.
const quiesce = async (clock: MockClock) => {
  let last = -1
  let stable = 0
  for (let i = 0; i < 80 && stable < 2; i += 1) {
    await clock.settle()
    await nap(10)
    const seen = world.writes.length + world.mcp.length
    stable = seen === last ? stable + 1 : 0
    last = seen
  }
}
const adv = async (clock: MockClock, ms: number) => {
  for (let left = ms; left > 0; left -= 10_000) {
    await clock.advance(Math.min(left, 10_000))
    await quiesce(clock)
  }
}
const wait = async (clock: MockClock, ms: number, until: () => boolean = () => true) => {
  await adv(clock, ms)
  for (let i = 0; i < 150 && !until(); i += 1) {
    await nap(20)
    await clock.advance(500)
    await quiesce(clock)
  }
}
const sealed = async (kid = KID) => (world.db.has(OWN) ? openSealed(world.db.get(OWN) as any, kid) : undefined)
// Every record the plugin wrote under its token, opened, in order.
const history = async () => {
  const out: Plain[] = []
  for (const w of world.writes.filter(write => write.key === OWN)) {
    const opened = await openSealed(w.value as any, KID)
    if (opened !== undefined) {
      out.push(opened)
    }
  }

  return out
}
// Waits until the record under the plugin's token satisfies a test.
const until = (test: (plain: Plain | undefined) => boolean) => {
  let held: Plain | undefined
  let seen = -1

  return () => {
    const mine = world.writes.filter(write => write.key === OWN).length
    if (mine !== seen) {
      seen = mine
      void sealed().then(plain => {
        held = plain
      })
    }

    return test(held)
  }
}
const slackdirKeys = () => [...world.db.keys()].filter(key => key.startsWith('slackdir:'))
const lists = () => world.mcp.filter(call => call.tool === 'slack_list_user_channels')
const searches = (tool: string) => world.mcp.filter(call => call.tool === tool)
const allSearches = () => world.mcp.filter(call => call.tool !== 'slack_list_user_channels')
const flagReads = () => world.reads.filter(read => read.path === FLAGS)
const work = async ($: any, clock: MockClock, n: number, gap = 500) => {
  for (let i = 0; i < n; i += 1) {
    await $.tool.call({ tool: 'Bash', command: 'ls' })
    await adv(clock, gap)
  }
}
const LIST_ARGS = { types: 'public_channel,private_channel', exclude_archived: true, limit: 200, format: 'full' }

// What the connector was asked, against the allowlist; used by every rig test.
const expectSafe = () => {
  for (const call of world.mcp) {
    expect(call.server).toBe('claude_ai_Slack')
    expect(Object.keys(SLACK_READ_ALLOW), call.tool).toContain(call.tool)
    expect(WRITE_TOOL_NAMES.includes(call.tool), call.tool).toBe(false)
    for (const key of Object.keys(call.args)) {
      expect(SLACK_READ_ALLOW[call.tool], `${call.tool} ${key}`).toContain(key)
    }
  }
  // Jeb raised no tool call of its own.
  expect(world.tools.filter(tool => tool.startsWith(P) || tool.includes('slack'))).toEqual([])
}

test('SF6 without the signal, an hour idle and a stretch of work make no connector call, read only the flags file, and write no record', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on, {}, '{"creativeDrops":true,"slackNames":true}')
  await start($)
  await adv(clock, 2 * 60_000)
  let most = 0
  for (let minute = 0; minute < 58; minute += 1) {
    const before = flagReads().length
    await adv(clock, 60_000)
    most = Math.max(most, flagReads().length - before)
  }
  expect(most).toBeLessThanOrEqual(2)
  const mark = world.reads.length
  await work($, clock, 20, 700)
  await $.prompt.submit({ text: 'go' })
  await $.turn.start({ text: 'go', turnId: 't1' })
  await adv(clock, 1_000)
  await $.turn.complete({ turnId: 't1', text: 'done' })
  await clock.settle()
  expect(world.mcp.length).toBe(0)
  expect(world.reads.every(read => read.path === FLAGS)).toBe(true)
  const during = world.reads.slice(mark)
  for (let i = 1; i < during.length; i += 1) {
    expect((during[i] as any).at - (during[i - 1] as any).at).toBeGreaterThanOrEqual(2_000)
  }
  expect(world.writes.some(w => w.key.startsWith('slackdir:'))).toBe(false)
  expect(slackdirKeys()).toEqual([])
  expectSafe()
})

test('SF6b the old collecting signal makes no call and no record', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  world.flags = JSON.stringify({ creativeDrops: true, slackCollect: { v: 1, kid: KID, pub: vector.app.publicX963, q: '', seq: 0, until: START_S + 600 } })
  await start($)
  await adv(clock, 90_000)
  expect(world.mcp.length).toBe(0)
  expect(slackdirKeys()).toEqual([])
})

test('SF7 with a load seeded while idle, the first call waits for the next housekeeping, 5 pages follow the cursors, and the record goes reading to done with the page count', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on, {}, '{"creativeDrops":true}')
  // the third page is held, so the record is seen part way
  let release: (value: unknown) => void = () => undefined
  let isHeld = false
  world.respond = call => {
    if (call.tool === 'slack_list_user_channels' && call.args.cursor === 'cursor2=' && !isHeld) {
      isHeld = true

      return new Promise(resolve => {
        release = resolve
      })
    }

    return answer(call)
  }
  await start($)
  await adv(clock, 10_000)
  signal(clock, { lr: 1 })
  await wait(clock, 19_000)
  // not before the housekeeping at 30 s: nothing was asked, and nothing is written but the claim's empty record
  expect(world.mcp.length).toBe(0)
  await wait(clock, 2_000, () => lists().length >= 3)
  expect((lists()[0] as Call).at - START).toBeLessThanOrEqual(30_500)
  expect((lists()[0] as Call).at - START).toBeGreaterThanOrEqual(10_000)
  expect(lists()[0]?.args).toEqual(LIST_ARGS)
  expect(lists()[1]?.args).toEqual({ ...LIST_ARGS, cursor: 'cursor1=' })
  expect(lists()[2]?.args).toEqual({ ...LIST_ARGS, cursor: 'cursor2=' })
  expect(lists().length).toBe(3)
  await wait(clock, 3_000, until(plain => plain?.lp === 'reading' && plain.pg === 2))
  const part = await sealed()
  expect(part?.v).toBe(2)
  expect(part?.lr).toBe(1)
  expect(part?.lp).toBe('reading')
  expect(part?.pg).toBe(2)
  expect(part?.chan?.length).toBe(4)
  expect(part?.sq).toBe(0)
  release(answer({ tool: 'slack_list_user_channels', args: { cursor: 'cursor2=' }, server: '', at: 0 }))
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  expect(lists().length).toBe(PAGE_MAX)
  for (let n = 1; n < PAGE_MAX; n += 1) {
    expect(lists()[n]?.args).toEqual({ ...LIST_ARGS, cursor: `cursor${n}=` })
  }
  expect(allSearches()).toEqual([])
  const opened = await sealed()
  expect(opened).toEqual({
    v: 2,
    lr: 1,
    lp: 'done',
    pg: PAGE_MAX,
    more: true,
    chan: Array.from({ length: PAGE_MAX * 2 }, (_, n) => [`C0EX${String(n + 2).padStart(5, '0')}`, `chan-example-${n + 2}`]),
    sq: 0,
  })
  // the record's phases only ever went forward: reading (pg up), then done
  const phases = (await history()).filter(plain => plain.lr === 1)
  expect(phases.length).toBeGreaterThan(1)
  expect(phases[phases.length - 1]?.lp).toBe('done')
  let pg = 0
  for (const plain of phases) {
    expect(plain.pg ?? 0).toBeGreaterThanOrEqual(pg)
    pg = plain.pg ?? 0
  }
  // it is the app's "answered": its key is the signal's
  expect((world.db.get(OWN) as any).kid).toBe(KID)
  expectSafe()
})

test('SF7 a short last page ends the list, says it is not more, and a page with a cursor goes on', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 3
  signal(clock, { lr: 1 })
  await start($)
  await wait(clock, 31_000, until(plain => plain?.lp === 'done'))
  expect(lists().length).toBe(3)
  const opened = await sealed()
  expect(opened?.chan?.length).toBe(6)
  expect(opened?.pg).toBe(3)
  expect(opened?.more).toBe(false)
  // done: no further list at later beats
  await wait(clock, 60_000)
  expect(lists().length).toBe(3)
  expectSafe()
})

test('SF7b with the load seeded and a tool call 1 s later, no call is made before 5 s; a tool call after 5 s makes it within 2 s, before any housekeeping', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on, {}, '{"creativeDrops":true}')
  await start($)
  await adv(clock, 1_000)
  signal(clock, { lr: 1 })
  await adv(clock, 1_000)
  expect(world.mcp.length).toBe(0)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await wait(clock, 1_500)
  // a moment before the connector can be up: the load is seen (its record says reading) but not asked for
  expect(world.mcp.length).toBe(0)
  await adv(clock, STARTUP_MS - (clock.now() - START) + 1_000)
  expect(world.mcp.length).toBe(0)
  const at = clock.now()
  expect(at - START).toBeGreaterThanOrEqual(STARTUP_MS)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await wait(clock, 1_500)
  expect(lists().length).toBeGreaterThan(0)
  expect((lists()[0] as Call).at - at).toBeLessThanOrEqual(2_000)
  expect((lists()[0] as Call).at - START).toBeLessThan(30_000)
  expectSafe()
})

test('SF7c with a load waiting before the session starts, no call is made before 5 s (the record says reading meanwhile); the first call is at the first moment after 5 s, the housekeeping', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  signal(clock, { lr: 1 })
  await start($)
  await wait(clock, 2_000, () => world.db.has(OWN))
  await wait(clock, 1_000, until(plain => plain?.lp === 'reading'))
  // at the session start and for the rest of STARTUP_MS: nothing asked of the connector, but the app is told it is seen
  await adv(clock, STARTUP_MS - 3_000 - 1_000)
  expect(clock.now() - START).toBeLessThan(STARTUP_MS)
  expect(world.mcp.length).toBe(0)
  expect(await sealed()).toMatchObject({ lr: 1, lp: 'reading', pg: 0, chan: [], sq: 0 })
  expect((await sealed())?.err).toBeUndefined()
  // no moment between 5 s and the housekeeping at 30 s (the window is closed, so nothing polls): the first call is the housekeeping's
  await adv(clock, 20_000)
  expect(clock.now() - START).toBeGreaterThanOrEqual(STARTUP_MS)
  expect(clock.now() - START).toBeLessThan(30_000)
  expect(world.mcp.length).toBe(0)
  await wait(clock, 12_000, () => lists().length > 0)
  expect(lists().length).toBeGreaterThan(0)
  // the housekeeping beat made it: the call follows the beat's own flags read (the first read after 5 s) within the rig's steps,
  // not a fixed instant, since under load the beat lands a step or two late
  const first = (lists()[0] as Call).at
  const beat = flagReads().find(read => read.at - START >= STARTUP_MS) as { at: number }
  expect(beat.at - START).toBeGreaterThanOrEqual(30_000)
  expect(first).toBeGreaterThanOrEqual(beat.at)
  expect(first - beat.at).toBeLessThanOrEqual(1_000)
  await wait(clock, 1_000, until(plain => (plain?.chan?.length ?? 0) > 0))
  expect((await sealed())?.chan?.length).toBeGreaterThan(0)
  expectSafe()
})

test('SF7d with no load waiting, or one already handled, a new claimer makes no call; a load already handled is not redone', { timeoutMs: 180_000 }, async ($, on) => {
  // lr 0 at the start: nothing is waiting, so a session that becomes the claimer asks nothing (it only says it is there)
  const clock = rig(on)
  signal(clock, { lr: 0 })
  await start($)
  await wait(clock, 70_000)
  expect(world.mcp.length).toBe(0)
  expect(await sealed()).toEqual(ACK)
  // a load that is waiting is made once, and not again while it still waits
  world.lastPage = 1
  signal(clock, { lr: 1 })
  await wait(clock, 31_000, until(plain => plain?.lp === 'done'))
  expect(lists().length).toBe(1)
  await wait(clock, 125_000)
  expect(lists().length).toBe(1)
  // the app took it (lr 0): still not redone, and a later request is a new number
  signal(clock, { lr: 0 })
  await wait(clock, 65_000)
  expect(lists().length).toBe(1)
  signal(clock, { lr: 2 })
  await wait(clock, 31_000, () => lists().length === 2)
  expect(lists().length).toBe(2)
  expectSafe()
})

test('SF7e clock-sized request numbers work: a load and searches are made once per number, whatever its size or gaps', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  const LR = 1_800_000_000
  signal(clock, { lr: LR, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lr === LR && plain.lp === 'done'))
  expect(lists().length).toBe(1)
  await wait(clock, 30_000)
  expect(lists().length).toBe(1)
  signal(clock, { lr: LR + 7, w: 1, k: 'users', q: 'exam', seq: LR + 100 })
  await wait(clock, 3_000, until(plain => plain?.lr === LR + 7 && plain.lp === 'done' && plain.sq === LR + 100 && plain.sp === 'done'))
  expect(lists().length).toBe(2)
  expect(searches('slack_search_users').length).toBe(1)
  expect(await sealed()).toMatchObject({ lr: LR + 7, sq: LR + 100, sk: 'users', sp: 'done' })
  // the same number again is nothing new; a higher one is new
  signal(clock, { lr: LR + 7, w: 1, k: 'users', q: 'exam', seq: LR + 100 })
  await wait(clock, 6_000)
  expect(searches('slack_search_users').length).toBe(1)
  signal(clock, { lr: LR + 7, w: 1, k: 'users', q: 'more', seq: LR + 5_000 })
  await wait(clock, 3_000, () => searches('slack_search_users').length === 2)
  expect(searches('slack_search_users').length).toBe(2)
  expectSafe()
})

test('SF8 every connector call across a long session is an allowlisted read with allowed keys, and Jeb raises no tool call', { timeoutMs: 180_000 }, async ($, on) => {
  const clock = rig(on)
  signal(clock, { lr: 1 })
  await start($)
  await wait(clock, 5_000, () => world.db.has(OWN))
  for (let i = 1; i <= 4; i += 1) {
    signal(clock, { k: i % 2 === 0 ? 'channels' : 'users', q: `exam${i}`, seq: i, lr: 1 })
    await $.tool.call({ tool: 'Bash', command: 'ls' })
    await wait(clock, 31_000)
  }
  await end($)
  await clock.settle()
  expect(world.mcp.length).toBeGreaterThan(PAGE_MAX)
  expect(new Set(world.mcp.map(call => call.tool))).toEqual(new Set(['slack_list_user_channels', 'slack_search_users', 'slack_search_channels']))
  expectSafe()
})

test('SF9 a typed search is made within 2.5 s with the window open (idle) and within 2 s while busy, by its kind only; with the window closed it waits for the housekeeping', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  expect(allSearches().length).toBe(0)

  // window open, idle: the poll finds it within 2.5 s with no activity; the People tab asks users only, with the words derived
  await adv(clock, 30_000)
  signal(clock, { lr: 1, w: 1, k: 'users', q: 'Exam Ple', seq: 1 })
  const typedAt = clock.now()
  await wait(clock, 2_500, () => searches('slack_search_users').length > 0)
  expect(searches('slack_search_users').length).toBe(1)
  expect((searches('slack_search_users')[0] as Call).at - typedAt).toBeLessThanOrEqual(2_500)
  expect(searches('slack_search_users')[0]?.args).toEqual({ keywords: ['Exam', 'Ple'], natural_language_query: '', limit: 20, response_format: 'detailed' })
  expect(searches('slack_search_channels')).toEqual([])
  await wait(clock, 3_000, until(plain => plain?.sp === 'done'))
  let found = await sealed()
  expect(found?.sq).toBe(1)
  expect(found?.sk).toBe('users')
  expect(found?.sp).toBe('done')
  expect(found?.found).toEqual(USERS_PAIRS)
  // the list part is still there beside it
  expect(found?.lp).toBe('done')

  // "Search all of Slack" asks channels only
  signal(clock, { lr: 1, w: 1, k: 'channels', q: 'Exam Ple', seq: 2 })
  await wait(clock, 3_000, until(plain => plain?.sq === 2 && plain.sp === 'done'))
  expect(searches('slack_search_users').length).toBe(1)
  expect(searches('slack_search_channels').length).toBe(1)
  expect(searches('slack_search_channels')[0]?.args).toEqual({ keywords: ['Exam', 'Ple'], natural_language_query: '', limit: 20, response_format: 'detailed', channel_types: 'public_channel,private_channel' })
  found = await sealed()
  expect(found?.sk).toBe('channels')
  expect(found?.found).toEqual(CHANNELS_PAIRS)

  // the same number again gives nothing
  signal(clock, { lr: 1, w: 1, k: 'channels', q: 'Exam Ple', seq: 2 })
  await wait(clock, 30_000)
  expect(allSearches().length).toBe(2)

  // five quick ones (all before the next poll tick): the last only, one lookup
  for (let seq = 3; seq <= 7; seq += 1) {
    signal(clock, { lr: 1, w: 1, k: 'users', q: `abcd${seq}`, seq })
  }
  await wait(clock, 6_000)
  expect(searches('slack_search_users').length).toBe(2)
  expect(searches('slack_search_users')[1]?.args.keywords).toEqual(['abcd7'])
  expect(searches('slack_search_channels').length).toBe(1)

  // busy: within 2 s of a tool call (with the window known closed, so only the activity look can find it)
  signal(clock, { lr: 1, w: 0 })
  await adv(clock, 3_000)
  signal(clock, { lr: 1, w: 0, k: 'users', q: 'busy8', seq: 8 })
  await adv(clock, 2_500)
  const before = clock.now()
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await wait(clock, 1_500)
  expect(searches('slack_search_users').length, 'busy').toBe(3)
  expect((searches('slack_search_users')[2] as Call).at - before).toBeLessThanOrEqual(2_000)

  // window closed (w 0): nothing polls, so it waits for the 30 s housekeeping (typed 5 s after one: nothing for 20 s, then the beat)
  // (the beat is found by its own flags read, not by arithmetic on START: under load the beat need not sit on the 30 s grid)
  signal(clock, { lr: 1, w: 0 })
  await adv(clock, 5_000)
  const readsBefore = flagReads().length
  for (let i = 0; i < 80 && flagReads().length === readsBefore; i += 1) {
    await clock.advance(500)
    await quiesce(clock)
  }
  expect(flagReads().length, 'a housekeeping beat').toBeGreaterThan(readsBefore)
  await adv(clock, 5_000 - (clock.now() - (flagReads().at(-1) as { at: number }).at))
  signal(clock, { lr: 1, w: 0, k: 'users', q: 'later9', seq: 9 })
  const closedAt = clock.now()
  await wait(clock, 20_000)
  expect(searches('slack_search_users').length, 'closed').toBe(3)
  await wait(clock, 8_000, () => searches('slack_search_users').length === 4)
  expect(searches('slack_search_users').length).toBe(4)
  expect((searches('slack_search_users')[3] as Call).at - closedAt).toBeGreaterThanOrEqual(20_000)
  expect((searches('slack_search_users')[3] as Call).at - closedAt).toBeLessThanOrEqual(30_500)
  expectSafe()
})

test('SF9b a search with no result is a normal, empty answer (done, no error); a search of fewer than 3 letters makes no call', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  world.respond = call => (call.tool === 'slack_list_user_channels' ? answer(call) : ok(envelope('results', NO_RESULTS, { pagination_info: 'End of results - No more pages available.\\n' })))
  signal(clock, { lr: 1, w: 1, k: 'users', q: 'zzzz', seq: 1 })
  await wait(clock, 3_000, until(plain => plain?.sq === 1 && plain.sp === 'done'))
  expect(await sealed()).toMatchObject({ sq: 1, sk: 'users', sp: 'done', found: [], lp: 'done' })
  expect((await sealed())?.err).toBeUndefined()
  // two letters: no call
  const calls = world.mcp.length
  signal(clock, { lr: 1, w: 1, k: 'users', q: 'zz', seq: 2 })
  await wait(clock, 6_000)
  expect(world.mcp.length).toBe(calls)
  // the empty form from the channel search too
  signal(clock, { lr: 1, w: 1, k: 'channels', q: 'zzzz', seq: 3 })
  await wait(clock, 3_000, until(plain => plain?.sq === 3 && plain.sp === 'done'))
  expect(await sealed()).toMatchObject({ sq: 3, sk: 'channels', sp: 'done', found: [] })
  expectSafe()
})

test('SF9c at most 40 single searches in 10 minutes: the 41st is not sent and is answered busy; later the window lets go', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  for (let seq = 1; seq <= SEARCH_MAX; seq += 1) {
    signal(clock, { lr: 1, w: 1, k: seq % 2 === 0 ? 'channels' : 'users', q: `many${seq}`, seq })
    await wait(clock, 2_500, () => allSearches().length >= seq)
    expect(allSearches().length, `search ${seq}`).toBe(seq)
  }
  await wait(clock, 3_000)
  const sent = world.mcp.length
  signal(clock, { lr: 1, w: 1, k: 'users', q: 'one-too-many', seq: SEARCH_MAX + 1 })
  await wait(clock, 6_000, until(plain => plain?.sq === SEARCH_MAX + 1))
  expect(world.mcp.length).toBe(sent)
  expect(await sealed()).toMatchObject({ sq: SEARCH_MAX + 1, sp: 'error', err: 'busy' })
  // 10 minutes after the first search the window lets go
  await adv(clock, WINDOW_MS)
  signal(clock, { lr: 1, w: 1, k: 'users', q: 'after-window', seq: SEARCH_MAX + 2 })
  await wait(clock, 3_000, () => world.mcp.length > sent)
  expect(world.mcp.length).toBe(sent + 1)
  expectSafe()
})

// One list load that goes wrong: exactly one call, a record that says so with the enum, no automatic retry, and a new request tries again.
// `lateMs` is how long the session runs before the request is made (a throw within WARMUP_MS of the start is tried again).
const failingRun = async ($: any, on: any, respond: Responder, err: string, after: Responder = answer, lateMs = 0) => {
  const clock = rig(on)
  world.respond = respond
  world.lastPage = 1
  signal(clock, { lr: lateMs > 0 ? 0 : 1, w: 1 })
  await start($)
  if (lateMs > 0) {
    await adv(clock, lateMs)
    signal(clock, { lr: 1, w: 1 })
  }
  await wait(clock, 3_000, until(plain => plain?.lp === 'error'))
  expect(lists().length).toBe(1)
  expect(await sealed()).toEqual({ v: 2, lr: 1, lp: 'error', pg: 0, more: false, chan: [], sq: 0, err })
  // nothing is tried again by itself, in 10 minutes
  await adv(clock, 10 * 60_000)
  expect(lists().length).toBe(1)
  // the app asks again (a new number): one more try, which may now answer
  world.respond = after
  signal(clock, { lr: 2, w: 1 })
  await wait(clock, 3_000, () => lists().length === 2)
  expect(lists().length).toBe(2)
  expectSafe()

  return clock
}

test('SF10 a call that throws after the first WARMUP_MS gives one try and err auth, no retry, and a new request tries again', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = await failingRun(
    $,
    on,
    () => {
      throw new Error('connector gone')
    },
    'auth',
    answer,
    WARMUP_MS + 5_000,
  )
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  expect((await sealed())?.lr).toBe(2)
  expect((await sealed())?.err).toBeUndefined()
})

test('SF10 an error result gives one try and err busy, or err auth for auth words, with no retry', { timeoutMs: 300_000 }, async ($, on) => {
  await failingRun($, on, () => ({ content: [{ type: 'text', text: 'denied' }], isError: true }), 'busy')
})

test('SF10 a rate limit error is busy and an unauthorized one is auth', { timeoutMs: 300_000 }, async ($, on) => {
  await failingRun($, on, () => ({ content: [{ type: 'text', text: 'Rate limit exceeded' }], isError: true }), 'busy')
})

test('SF10 an unauthorized error is auth', { timeoutMs: 300_000 }, async ($, on) => {
  await failingRun($, on, () => ({ content: [{ type: 'text', text: 'Unauthorized: please reconnect Slack' }], isError: true }), 'auth')
})

test('SF10 a grammar it does not know gives one try and err unreadable', { timeoutMs: 300_000 }, async ($, on) => {
  await failingRun($, on, () => ok('Here are some channels: general, random'), 'unreadable')
})

test('SF10 a list page that has blocks and no names at all gives err unreadable', { timeoutMs: 300_000 }, async ($, on) => {
  const page = '## My Channels (showing 1)\n\n### @example-direct\n- **ID:** D0EXAMPLE03\n- **Type:** Direct Message\n- **Archived:** No\n\n---\n'
  await failingRun($, on, () => ok(page), 'unreadable')
})

test('SF10 an answer with no text (empty content) gives err unreadable', { timeoutMs: 300_000 }, async ($, on) => {
  await failingRun($, on, () => ({ content: [], isError: false }), 'unreadable')
})

test('SF10 a list that reads then fails keeps what it read and says the error', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.respond = call => (call.args.cursor === 'cursor1=' ? { content: [{ type: 'text', text: 'Slack is rate limited' }], isError: true } : answer(call))
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'error'))
  expect(lists().length).toBe(2)
  const record = await sealed()
  expect(record).toMatchObject({ lr: 1, lp: 'error', pg: 1, err: 'busy' })
  expect(record?.chan?.length).toBe(2)
  await adv(clock, 5 * 60_000)
  expect(lists().length).toBe(2)
  expectSafe()
})

test('SF10 a call that never answers is let go after 60 s, ends hung, is not retried by itself, and its late answer is not merged', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  let late: (value: unknown) => void = () => undefined
  let hung = 0
  world.respond = call => {
    if (hung === 0) {
      hung += 1

      return new Promise(resolve => {
        late = resolve
      })
    }

    return answer(call)
  }
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, STARTUP_MS, () => lists().length === 1)
  await wait(clock, 1_000)
  expect(lists().length).toBe(1)
  // the housekeeping after the minute is up: the request ends hung
  for (let i = 0; i < 4; i += 1) {
    signal(clock, { lr: 1, w: 1 })
    await wait(clock, 30_000)
  }
  await wait(clock, 3_000, until(plain => plain?.lp === 'error'))
  expect(lists().length).toBe(1)
  expect(await sealed()).toMatchObject({ lr: 1, lp: 'error', err: 'hung', chan: [] })
  late(ok(listPage(7, 'late-example')))
  await wait(clock, 10_000)
  expect(JSON.stringify(await sealed())).not.toContain('late-example')
  expect(lists().length).toBe(1)
  // a new request is tried
  signal(clock, { lr: 2, w: 1 })
  await wait(clock, 3_000, until(plain => plain?.lr === 2 && plain.lp === 'done'))
  expect(lists().length).toBe(2)
  expect((lists()[1] as Call).at - (lists()[0] as Call).at).toBeGreaterThanOrEqual(HUNG_MS)
  expect((await sealed())?.chan?.map(c => c[1])).toEqual(['chan-example-2', 'chan-example-3'])
  expectSafe()
})

test('SF-pause while a list call is out, activity moments make no flags read and no new call; once it answers, the next moment reads again', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  let release: (value: unknown) => void = () => undefined
  let held = false
  world.respond = call => {
    if (!held) {
      held = true

      return new Promise(resolve => {
        release = resolve
      })
    }

    return answer(call)
  }
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, STARTUP_MS, () => lists().length === 1)
  await wait(clock, 1_000)
  expect(lists().length).toBe(1)
  const reads = flagReads().length
  const calls = world.mcp.length
  for (let i = 0; i < 4; i += 1) {
    await adv(clock, 2_600)
    await $.tool.call({ tool: 'Bash', command: 'ls' })
    await $.tool.call({ tool: 'Read', agentId: 'a-1' })
    await $.prompt.submit({ text: 'go' })
    await $.turn.start({ text: 'go', turnId: `t${i}` })
    await $.turn.complete({ turnId: `t${i}`, text: 'done' })
    await clock.settle()
  }
  expect(flagReads().length).toBe(reads)
  expect(world.mcp.length).toBe(calls)
  // no tick-poll either while the lookup is out: ticks alone (no activity) for 6 s
  await adv(clock, 6_000)
  expect(flagReads().length).toBe(reads)
  release(ok(listPage(1)))
  await wait(clock, 100)
  await adv(clock, 2_600)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await clock.settle()
  expect(flagReads().length).toBeGreaterThanOrEqual(reads + 1)
  expect(world.mcp.length).toBe(calls)
  expectSafe()
})

// With a load done and held, the app turns the setting off (the signal is gone): no call follows, and the own record is deleted.
const takenRun = async ($: any, on: any, how: 'idle-open' | 'idle-closed' | 'busy') => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: how === 'idle-closed' ? 0 : 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  expect(world.db.has(OWN)).toBe(true)
  const calls = world.mcp.length
  await adv(clock, 5_000)
  world.flags = '{"creativeDrops":true}'
  if (how === 'busy') {
    await adv(clock, 2_500)
    await $.tool.call({ tool: 'Bash', command: 'ls' })
    await wait(clock, 500)
    expect(world.db.has(OWN)).toBe(false)
  } else if (how === 'idle-open') {
    // window open and the claimer: the poll tick sees the signal gone within 2.5 s
    await wait(clock, 2_500)
    expect(world.db.has(OWN)).toBe(false)
  } else {
    // window closed: nothing polls, so the next housekeeping sees it
    await wait(clock, 5_000)
    expect(world.db.has(OWN)).toBe(true)
    await wait(clock, 30_000, () => !world.db.has(OWN))
    expect(world.db.has(OWN)).toBe(false)
  }
  await wait(clock, 120_000)
  expect(world.mcp.length).toBe(calls)
  expect(world.deletes).toContain(OWN)
  expect(slackdirKeys()).toEqual([])
}

test('SF11 with the signal taken away while idle with the window open, no call is made and the own record is deleted within 2.5 s (the claimer polls)', { timeoutMs: 120_000 }, async ($, on) => {
  await takenRun($, on, 'idle-open')
})

test('SF11 with the signal taken away while busy, no call is made and the own record is deleted within 2 s', { timeoutMs: 120_000 }, async ($, on) => {
  await takenRun($, on, 'busy')
})

test('SF11 with the signal taken away while idle and the window closed, the record is deleted at the next housekeeping', { timeoutMs: 120_000 }, async ($, on) => {
  await takenRun($, on, 'idle-closed')
})

test('SF11 a signal taken away mid-load drops the late answer and deletes the record', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  let release: (value: unknown) => void = () => undefined
  let held = false
  world.lastPage = 1
  world.respond = call => {
    if (held) {
      return answer(call)
    }
    held = true

    return new Promise(resolve => {
      release = resolve
    })
  }
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, STARTUP_MS, () => held)
  await wait(clock, 1_000)
  expect(held).toBe(true)
  world.flags = '{"creativeDrops":true}'
  // no flags read while a call is out: the signal is seen once it answers (or at the hang), so let it answer
  release(ok(listPage(1)))
  await wait(clock, 3_000)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await wait(clock, 3_000)
  expect(world.db.has(OWN)).toBe(false)
  expect(slackdirKeys()).toEqual([])
  expect(lists().length).toBe(1)
})

test('SF12 a load the app has taken (lr back to 0) leaves an empty ack at the next moment; a search taken (q back to empty) empties its part; with no ack the record is emptied 120 s after the request', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  expect((await sealed())?.chan?.length).toBe(2)
  signal(clock, { lr: 1, w: 1, k: 'users', q: 'exam', seq: 1 })
  await wait(clock, 3_000, until(plain => plain?.sp === 'done'))
  expect((await sealed())?.found).toEqual(USERS_PAIRS)
  // the app has the search: q and k are cleared, and the search part goes; the list part stays
  signal(clock, { lr: 1, w: 1, k: '', q: '', seq: 1 })
  await wait(clock, 2_600, until(plain => plain?.sq === 0))
  const half = await sealed()
  expect(half?.sq).toBe(0)
  expect(half?.sp).toBeUndefined()
  expect(half?.found).toBeUndefined()
  expect(half?.lp).toBe('done')
  expect(half?.chan?.length).toBe(2)
  // the app has the list: lr is back to 0, and the record is the empty ack
  signal(clock, { lr: 0, w: 1, k: '', q: '', seq: 1 })
  const tookAt = clock.now()
  await wait(clock, 2_600, until(plain => plain?.lr === 0))
  expect(await sealed()).toEqual(ACK)
  // the poll (2 s) sees it and the record is rewritten at the next flush (at most 2 s after the last write)
  expect((world.writes.filter(write => write.key === OWN && write.at >= tookAt)[0] as { at: number }).at - tookAt).toBeLessThanOrEqual(4_600)
  expect(slackdirKeys()).toEqual([OWN])
  // no call was made for any of it
  expect(lists().length).toBe(1)
  // the next ack is the same empty one
  const text = world.writes
    .filter(write => write.at >= tookAt && write.key === OWN)
    .map(write => write.text)
    .join('\n')
  for (const secret of SECRETS) {
    expect(text.includes(secret), secret).toBe(false)
  }
  expectSafe()
})

test('SF12b with no ack the record is emptied EMPTY_AFTER_MS after the request finished, and the load is not redone', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 0 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  const doneAt = (world.writes.filter(write => write.key === OWN).pop() as { at: number }).at
  expect((await sealed())?.chan?.length).toBe(2)
  // the app is slow (or gone): lr stays 1; just before the limit the names are still there
  await wait(clock, EMPTY_AFTER_MS - 10_000 - (clock.now() - doneAt))
  expect((await sealed())?.chan?.length).toBe(2)
  await wait(clock, 25_000, until(plain => plain?.lr === 0))
  expect(await sealed()).toEqual(ACK)
  const emptied = world.writes.filter(write => write.key === OWN && write.text.includes('"ct"')).pop() as { at: number }
  expect(emptied.at - doneAt).toBeGreaterThanOrEqual(EMPTY_AFTER_MS)
  expect(emptied.at - doneAt).toBeLessThanOrEqual(EMPTY_AFTER_MS + 5_000)
  await wait(clock, 120_000)
  expect(lists().length).toBe(1)
  expect(await sealed()).toEqual(ACK)
  expectSafe()
})

test('SF13 a session that ends mid-load writes nothing from the late answer, makes no further call, and leaves its record as it stood (no names) for the app to call stopped part way', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  let release: (value: unknown) => void = () => undefined
  let held = false
  world.respond = () => {
    held = true

    return new Promise(resolve => {
      release = resolve
    })
  }
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, STARTUP_MS, () => held)
  await wait(clock, 1_000)
  expect(held).toBe(true)
  const calls = world.mcp.length
  await end($)
  await clock.settle()
  // the record stays under the session's token (the app sees that token is no longer live), unfinished and with no names
  expect(slackdirKeys()).toEqual([OWN])
  expect(await sealed()).toMatchObject({ lr: 1, lp: 'reading', pg: 0, chan: [] })
  const writes = world.writes.length
  release(ok(listPage(1)))
  await wait(clock, 60_000)
  expect(world.mcp.length).toBe(calls)
  expect(world.writes.slice(writes).filter(w => w.key.startsWith('slackdir:'))).toEqual([])
  expect(JSON.stringify(world.writes)).not.toContain('chan-example')
  expect(await sealed()).toMatchObject({ lr: 1, lp: 'reading', chan: [] })
  expectSafe()
})

test('SF13b a session that ends after a load took its record with it (the names do not stay on disk)', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  expect(world.db.has(OWN)).toBe(true)
  await end($)
  await clock.settle()
  expect(world.db.has(OWN)).toBe(false)
  expect(world.deletes).toContain(OWN)
})

test('SF14 a new key starts over: the list is fetched again and the record opens with the new key and its names only', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  expect(lists().length).toBe(1)
  world.respond = () => ok(listPage(5, 'other-example'))
  signal(clock, { kid: KID2, lr: 1, w: 1 })
  await wait(clock, 31_000, () => (world.db.get(OWN) as any)?.kid === KID2 && lists().length === 2)
  await wait(clock, 3_000)
  expect(lists().length).toBe(2)
  const record = world.db.get(OWN) as any
  expect(record.kid).toBe(KID2)
  const opened = await openSealed(record, KID2)
  expect(opened?.chan?.map(c => c[1])).toEqual(['other-example-10', 'other-example-11'])
  expect(await openSealed(record, KID)).toBeUndefined()
  expectSafe()
})

const slackdirRec = (token: string, at: number, kid = KID) => [`slackdir:${token}`, { v: 1, kid, at, epk: 'a', iv: 'b', ct: 'c' }] as const

test('SF14 with another session\'s fresh record of the same key under a lower token, no call is made; once it is stale, this session fetches', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on, Object.fromEntries([slackdirRec('!lower-token', START_S - 10)]))
  world.lastPage = 1
  signal(clock, { lr: 1 })
  await start($)
  await wait(clock, 60_000)
  expect(world.mcp.length).toBe(0)
  expect(world.db.has(OWN)).toBe(false)
  await wait(clock, 60_000, () => world.db.has(OWN))
  await wait(clock, 3_000, () => lists().length === 1)
  expect(lists().length).toBe(1)
  expect((lists()[0] as Call).at - START).toBeGreaterThan(80_000)
  expectSafe()
})

const unblocked = async ($: any, on: any, other: readonly [string, unknown]) => {
  const clock = rig(on, Object.fromEntries([other]))
  world.lastPage = 1
  signal(clock, { lr: 1 })
  await start($)
  await wait(clock, 2_000, () => world.db.has(OWN))
  await wait(clock, 1_000, () => lists().length === 1)
  expect(lists().length).toBe(1)
}

test('SF14 a fresh record of another key does not stop this session', { timeoutMs: 60_000 }, async ($, on) => {
  await unblocked($, on, slackdirRec('!lower-token', START_S - 10, KID2))
})

test('SF14 a fresh record under a higher token does not stop this session', { timeoutMs: 60_000 }, async ($, on) => {
  await unblocked($, on, slackdirRec('~higher-token', START_S - 10))
})

test('SF15 a non-interactive session with the signal reads no file and makes no call', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  signal(clock, { lr: 1, w: 1 })
  await start($, false)
  await work($, clock, 10, 2_500)
  await $.prompt.submit({ text: 'go' })
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.turn.complete({ turnId: 't1', text: 'done' })
  await adv(clock, 60_000)
  expect(world.reads).toEqual([])
  expect(world.mcp.length).toBe(0)
  expect(slackdirKeys()).toEqual([])
})

test('SF16 nothing sealed is written in the clear, and Jeb\'s own lookups leave no observed fact', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 2
  signal(clock, { lr: 1, w: 1, k: 'users', q: 'zorbq', seq: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await wait(clock, 35_000)
  await end($)
  await clock.settle()
  expect(searches('slack_search_users').length).toBe(1)
  expect(world.writes.some(w => w.key === OWN)).toBe(true)
  const text = world.writes.map(w => w.text).join('\n')
  for (const secret of SECRETS) {
    expect(text.includes(secret), secret).toBe(false)
  }
  expect(world.writes.filter(w => w.key.startsWith('seen:'))).toEqual([])
  expect([...world.db.keys()].filter(key => key.startsWith('seen:'))).toEqual([])
  // every record is the six-key envelope
  for (const write of world.writes.filter(w => w.key === OWN)) {
    expect(Object.keys(write.value as object).sort()).toEqual(['at', 'ct', 'epk', 'iv', 'kid', 'v'])
  }
})

test('SF17 with the window open as claimer, poll ticks (every 4th) make exactly 1 flags read and other quiet ticks 0', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  await wait(clock, 60_000)
  const host = () => world.reads.length + world.mcp.length + world.deletes.length
  let quiet = 0
  let polls = 0
  for (let i = 0; i < 240; i += 1) {
    const before = host()
    const readsBefore = flagReads().length
    await clock.advance(500)
    await clock.settle()
    // A poll's read is let finish before the next tick, so a slow machine is not taken for a skipped poll.
    await quiesce(clock)
    const made = host() - before
    if (made === 0) {
      quiet += 1
    } else {
      expect(made, `tick ${i}`).toBe(1)
      expect(flagReads().length - readsBefore, `tick ${i}`).toBe(1)
      polls += 1
    }
    if (i % 20 === 0) {
      signal(clock, { lr: 1, w: 1 })
    }
  }
  // 240 ticks = 120 s: a read every 2 s (every 4th tick), about 60 (the 30 s beat alone would give 4), and no tick makes more than one call
  expect(polls).toBeGreaterThanOrEqual(45)
  expect(polls).toBeLessThanOrEqual(62)
  expect(quiet).toBeGreaterThan(170)
  const reads = flagReads().map(read => read.at)
  for (let i = 1; i < reads.length; i += 1) {
    expect((reads[i] as number) - (reads[i - 1] as number)).toBeGreaterThanOrEqual(1_900)
  }
})

test('SF17b when the setting is off, quiet ticks make no host call and a minute reads the flags file at most twice', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await adv(clock, 5_000)
  const host = () => world.reads.length + world.mcp.length + world.deletes.length
  for (let i = 0; i < 240; i += 1) {
    const before = host()
    await clock.advance(500)
    await clock.settle()
    if (host() !== before) {
      expect(host() - before, `tick ${i}`).toBe(1)
    }
  }
  const perMinute = new Map<number, number>()
  for (const read of flagReads()) {
    const minute = Math.floor((read.at - START) / 60_000)
    perMinute.set(minute, (perMinute.get(minute) ?? 0) + 1)
  }
  for (const [minute, count] of perMinute) {
    expect(count, `minute ${minute}`).toBeLessThanOrEqual(2)
  }
  expect(world.mcp.length).toBe(0)
})

test('SF17c with the setting on and the window closed, as claimer, quiet ticks make 0 host calls and an idle minute makes at most 2 reads', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 0 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  await wait(clock, 60_000)
  const host = () => world.reads.length + world.mcp.length + world.deletes.length
  for (let i = 0; i < 240; i += 1) {
    const before = host()
    await clock.advance(500)
    await clock.settle()
    await quiesce(clock)
    if (host() !== before) {
      expect(host() - before, `tick ${i}`).toBe(1)
    }
    if (i % 20 === 0) {
      signal(clock, { lr: 1, w: 0 })
    }
  }
  const perMinute = new Map<number, number>()
  for (const read of flagReads()) {
    const minute = Math.floor((read.at - START) / 60_000)
    perMinute.set(minute, (perMinute.get(minute) ?? 0) + 1)
  }
  for (const [minute, count] of perMinute) {
    expect(count, `minute ${minute}`).toBeLessThanOrEqual(2)
  }
  expect(lists().length).toBe(1)
})

test('SF20 a session with the window open that is not the claimer does not tick-poll: its flags reads stay on the 30 s beat', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on, Object.fromEntries([slackdirRec('!lower-token', START_S - 10)]))
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  for (let i = 0; i < 3; i += 1) {
    signal(clock, { lr: 1, w: 1 })
    await adv(clock, 25_000)
  }
  expect(world.mcp.length).toBe(0)
  const reads = flagReads().map(read => read.at)
  for (let i = 1; i < reads.length; i += 1) {
    expect((reads[i] as number) - (reads[i - 1] as number)).toBeGreaterThanOrEqual(29_500)
  }
  expect(reads.length).toBeLessThanOrEqual(6)
})

test('SF18 with the setting on, across start, work and an hour, the only file read is the flags file, even after Claude\'s own Slack calls, which give no read and no record', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lp === 'done'))
  await work($, clock, 12, 800)
  for (let i = 0; i < 6; i += 1) {
    signal(clock, { lr: 1, w: 0 })
    await adv(clock, 10 * 60_000)
  }
  await work($, clock, 12, 800)
  expect(world.reads.length).toBeGreaterThan(0)
  expect(world.reads.every(read => read.path === FLAGS)).toBe(true)
  // Claude's own lookups of channels and people: nothing is read for them but the Slack observer's own scope file, and nothing is
  // taken from their results
  const calls = world.mcp.length
  const mine = world.writes.filter(write => write.key === OWN).length
  const ownTools = world.tools.length
  world.ran = { result: {}, text: LIST_FULL }
  for (const tool of [`${P}slack_list_user_channels`, `${P}slack_search_users`, `${P}slack_search_channels`]) {
    await $.tool.call({ tool })
    await adv(clock, 3_000)
  }
  await adv(clock, 20_000)
  expect(world.reads.every(read => read.path === FLAGS || read.path.endsWith('/scope.json'))).toBe(true)
  expect(world.reads.some(read => read.path.endsWith('slackdir-key.json'))).toBe(false)
  expect(world.mcp.length).toBe(calls)
  expect(JSON.stringify(world.writes.slice(mine))).not.toContain('chan-example')
  // (the three calls above are Claude's own, so they are not Jeb's tool calls)
  world.tools.length = ownTools
  expectSafe()
})

test('SF19 the caps: 3 list loads in 10 minutes, the 4th is not made and is answered busy; a lease renewal keeps loads going; the window lets go; the ack is written again about every minute', { timeoutMs: 300_000 }, async ($, on) => {
  expect(ACK_MS).toBe(60_000)
  const clock = rig(on)
  world.lastPage = 1
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 3_000, until(plain => plain?.lr === 1 && plain.lp === 'done'))
  for (let lr = 2; lr <= LIST_MAX; lr += 1) {
    signal(clock, { lr: 0, w: 1 })
    await wait(clock, 2_600, until(plain => plain?.lr === 0))
    signal(clock, { lr, w: 1 })
    await wait(clock, 3_000, until(plain => plain?.lr === lr && plain.lp === 'done'))
    expect(lists().length).toBe(lr)
  }
  const firstAt = (lists()[0] as Call).at
  // a 4th inside the window is not made, and the app is told it is busy
  signal(clock, { lr: 0, w: 1 })
  await wait(clock, 2_600, until(plain => plain?.lr === 0))
  signal(clock, { lr: 4, w: 1 })
  await wait(clock, 3_000, until(plain => plain?.lr === 4))
  expect(lists().length).toBe(LIST_MAX)
  expect(await sealed()).toMatchObject({ lr: 4, lp: 'error', err: 'busy', chan: [] })
  // not tried again by itself either
  await adv(clock, 5 * 60_000 - 30_000)
  expect(lists().length).toBe(LIST_MAX)
  // the lease is renewed along the way (each beat the app writes a later `until`), the session lives past 15 minutes, and once
  // the window has let go of the first load a new request is made
  for (let i = 0; i < 4; i += 1) {
    signal(clock, { lr: 4, w: 1 })
    await adv(clock, 150_000)
  }
  expect(clock.now() - firstAt).toBeGreaterThan(WINDOW_MS)
  expect(lists().length).toBe(LIST_MAX)
  signal(clock, { lr: 5, w: 1 })
  await wait(clock, 3_000, () => lists().length === LIST_MAX + 1)
  expect(lists().length).toBe(LIST_MAX + 1)
  await wait(clock, 3_000, until(plain => plain?.lr === 5 && plain.lp === 'done'))
  // the ack is written again about every minute, as the claimer
  const before = world.writes.filter(w => w.key === OWN).length
  for (let i = 0; i < 6; i += 1) {
    signal(clock, { lr: 5, w: 1 })
    await wait(clock, 30_000)
  }
  const more = world.writes.filter(w => w.key === OWN).length - before
  expect(more).toBeGreaterThanOrEqual(2)
  expect(more).toBeLessThanOrEqual(6)
  expectSafe()
})

// ---- the connector not being up yet: no call for STARTUP_MS, and an early throw is tried again, not told ----

const THROW = () => {
  throw new Error('connector not up yet')
}

test('SF21 a call that throws in the first 2 minutes is tried again 10 s or more later, no error is told meanwhile, and when it answers the names are delivered', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  let threw = 0
  world.respond = call => {
    if (threw < 1) {
      threw += 1

      return THROW()
    }

    return answer(call)
  }
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await adv(clock, STARTUP_MS - 1_000)
  expect(world.mcp.length).toBe(0)
  await wait(clock, 5_000, () => lists().length === 1)
  expect(lists().length).toBe(1)
  expect((lists()[0] as Call).at - START).toBeGreaterThanOrEqual(STARTUP_MS)
  // the throw leaves the request open: still reading, no error, and no second call before WARMUP_GAP_MS
  await wait(clock, 4_000)
  expect(lists().length).toBe(1)
  expect(await sealed()).toMatchObject({ lr: 1, lp: 'reading', pg: 0, chan: [] })
  expect((await sealed())?.err).toBeUndefined()
  await wait(clock, 20_000, until(plain => plain?.lp === 'done'))
  expect(lists().length).toBe(2)
  expect((lists()[1] as Call).at - (lists()[0] as Call).at).toBeGreaterThanOrEqual(WARMUP_GAP_MS)
  expect(lists()[1]?.args).toEqual(LIST_ARGS)
  expect(await sealed()).toMatchObject({ lr: 1, lp: 'done', pg: 1, chan: [['C0EX00002', 'chan-example-2'], ['C0EX00003', 'chan-example-3']] })
  // the app was shown the request moving after the throw, and never an error
  expect(world.writes.some(w => w.key === OWN && w.at > (lists()[0] as Call).at && w.at < (lists()[1] as Call).at)).toBe(true)
  for (const plain of await history()) {
    expect(plain.err).toBeUndefined()
    expect(plain.lp).not.toBe('error')
  }
  expectSafe()
})

test('SF21b three calls that throw in a row end err auth, and nothing is tried again by itself', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  world.respond = THROW
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 60_000, until(plain => plain?.lp === 'error'))
  expect(lists().length).toBe(WARMUP_TRIES)
  expect((lists()[0] as Call).at - START).toBeGreaterThanOrEqual(STARTUP_MS)
  for (let n = 1; n < WARMUP_TRIES; n += 1) {
    expect((lists()[n] as Call).at - (lists()[n - 1] as Call).at).toBeGreaterThanOrEqual(WARMUP_GAP_MS)
  }
  expect((lists()[WARMUP_TRIES - 1] as Call).at - START).toBeLessThan(WARMUP_MS)
  expect(await sealed()).toEqual({ v: 2, lr: 1, lp: 'error', pg: 0, more: false, chan: [], sq: 0, err: 'auth' })
  // only the last record carries the error
  const all = await history()
  expect(all.filter(plain => plain.err !== undefined).length).toBe(1)
  expect(all[all.length - 1]?.err).toBe('auth')
  await adv(clock, 10 * 60_000)
  expect(lists().length).toBe(WARMUP_TRIES)
  expectSafe()
})

test('SF21c a throw that comes after the first WARMUP_MS is told err auth at once, even with tries left', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  world.respond = THROW
  signal(clock, { lr: 0, w: 1 })
  await start($)
  await adv(clock, WARMUP_MS - 10_000)
  signal(clock, { lr: 1, w: 1 })
  await wait(clock, 60_000, until(plain => plain?.lp === 'error'))
  // the first call is inside the warm-up (held), the second is 10 s or more on, at or after it ends: told at once, 2 calls only
  expect(lists().length).toBe(2)
  expect((lists()[0] as Call).at - START).toBeLessThan(WARMUP_MS)
  expect((lists()[1] as Call).at - START).toBeGreaterThanOrEqual(WARMUP_MS)
  expect((await sealed())?.err).toBe('auth')
  await adv(clock, 5 * 60_000)
  expect(lists().length).toBe(2)
  expectSafe()
})

test('SF21d a search waiting before the session starts makes no call before 5 s, and a throw on it is tried again, not told', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  let threw = 0
  world.respond = call => {
    if (threw < 1) {
      threw += 1

      return THROW()
    }

    return answer(call)
  }
  signal(clock, { lr: 0, w: 1, k: 'users', q: 'exam', seq: 1 })
  await start($)
  await wait(clock, 2_000, until(plain => plain?.sp === 'searching'))
  await adv(clock, STARTUP_MS - 4_000)
  expect(clock.now() - START).toBeLessThan(STARTUP_MS)
  expect(world.mcp.length).toBe(0)
  expect(await sealed()).toMatchObject({ lr: 0, sq: 1, sk: 'users', sp: 'searching', found: [] })
  await wait(clock, 40_000, until(plain => plain?.sp === 'done'))
  expect(allSearches().length).toBe(2)
  expect((allSearches()[0] as Call).at - START).toBeGreaterThanOrEqual(STARTUP_MS)
  expect((allSearches()[1] as Call).at - (allSearches()[0] as Call).at).toBeGreaterThanOrEqual(WARMUP_GAP_MS)
  expect(allSearches()[1]?.args).toEqual(allSearches()[0]?.args)
  const done = await sealed()
  expect(done).toMatchObject({ sq: 1, sk: 'users', sp: 'done', found: USERS_PAIRS })
  expect(done?.err).toBeUndefined()
  for (const plain of await history()) {
    expect(plain.err).toBeUndefined()
  }
  expectSafe()
})

test('SF21e the tries of one request count once toward the load cap: 2 throws then an answer leave room for 2 more loads, and the 4th is busy', { timeoutMs: 300_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  let threw = 0
  world.respond = call => {
    if (threw < 2) {
      threw += 1

      return THROW()
    }

    return answer(call)
  }
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 60_000, until(plain => plain?.lr === 1 && plain.lp === 'done'))
  expect(lists().length).toBe(3)
  expect(LIST_MAX).toBe(3)
  for (const lr of [2, 3]) {
    signal(clock, { lr, w: 1 })
    await wait(clock, 6_000, until(plain => plain?.lr === lr && plain.lp === 'done'))
  }
  expect(lists().length).toBe(5)
  signal(clock, { lr: 4, w: 1 })
  await wait(clock, 6_000, until(plain => plain?.lr === 4))
  expect(lists().length).toBe(5)
  expect(await sealed()).toMatchObject({ lr: 4, lp: 'error', err: 'busy', chan: [] })
  expectSafe()
})

test('SF21f an error result in the first 2 minutes is not a throw: it gives one try and its own error, as before', { timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  world.lastPage = 1
  world.respond = () => ({ content: [{ type: 'text', text: 'Unauthorized: please reconnect Slack' }], isError: true })
  signal(clock, { lr: 1, w: 1 })
  await start($)
  await wait(clock, 60_000, until(plain => plain?.lp === 'error'))
  expect(lists().length).toBe(1)
  expect((lists()[0] as Call).at - START).toBeLessThan(WARMUP_MS)
  expect((await sealed())?.err).toBe('auth')
  await adv(clock, 5 * 60_000)
  expect(lists().length).toBe(1)
  expectSafe()
})
