import { expect, mock, test } from 'claude-code/testing'
import type { MockClock } from 'claude-code/testing'

import { freshFarm } from '../hooks/homestead'
import { liveTokenOf, sessionKeyOf } from '../hooks/anonymize'
import {
  appendSeen,
  freshSeen,
  KINDS,
  OPS,
  OUTCOMES,
  SEEN_MAX,
  SEEN_TTL_MS,
  seenOf,
  seenPrune,
  slackFactOf,
} from '../hooks/observe'
import type { SeenInput, SeenRecord } from '../hooks/observe'

// The observer for the claude.ai Slack connector: a pure module tested by return
// value, and the plugin's use of it tested by what reaches the store.

const P = 'mcp__claude_ai_Slack__'
const NOW = 1_800_000_000

const READ: [string, string][] = [
  ['slack_search_public', 'search'],
  ['slack_search_public_and_private', 'search'],
  ['slack_search_channels', 'search'],
  ['slack_search_users', 'search'],
  ['slack_search_emojis', 'search'],
  ['slack_read_channel', 'read'],
  ['slack_read_thread', 'read'],
  ['slack_read_file', 'read'],
  ['slack_read_list', 'read'],
  ['slack_read_list_comments', 'read'],
  ['slack_get_reactions', 'read'],
  ['slack_list_channel_members', 'read'],
  ['slack_list_user_channels', 'read'],
  ['slack_read_canvas', 'canvas'],
  ['slack_read_user_profile', 'profile'],
]
const WRITE: [string, string][] = [
  ['slack_send_message', 'send'],
  ['slack_send_message_draft', 'draft'],
  ['slack_schedule_message', 'schedule'],
  ['slack_create_canvas', 'canvas'],
  ['slack_update_canvas', 'canvas'],
  ['slack_add_reaction', 'other'],
  ['slack_create_conversation', 'other'],
  ['slack_create_list', 'other'],
  ['slack_update_list', 'other'],
  ['slack_add_list_record', 'other'],
  ['slack_update_list_record', 'other'],
  ['slack_add_list_comment', 'other'],
  ['slack_update_list_comment', 'other'],
  ['slack_get_file_upload_url', 'other'],
  ['slack_complete_file_upload', 'other'],
]

test('OB1 only the exact claude_ai_Slack server is observed', () => {
  expect(slackFactOf(`${P}slack_search_public`, {}, NOW)).toBeDefined()
  for (const tool of [
    'mcp__slack__slack_search_public',
    'mcp__claude_ai_Slack2__slack_search_public',
    'mcp__my_slack__slack_send_message',
    'mcp__claude_ai_slack__slack_send_message',
    'mcp__claude_ai_Sentry__search_issues',
    'Bash',
    'slack_send_message',
    'mcp__',
  ]) {
    expect(slackFactOf(tool, {}, NOW), tool).toBeUndefined()
  }
})

test('OB2 every known tool maps to its op, and the read tools are read-only', () => {
  for (const [name, op] of READ) {
    expect(slackFactOf(P + name, {}, NOW), name).toEqual({ k: 'call', op, o: 'ok', ro: 1, at: NOW })
  }
  for (const [name, op] of WRITE) {
    expect(slackFactOf(P + name, {}, NOW), name).toEqual({ k: 'call', op, o: 'ok', at: NOW })
  }
  expect(READ.length).toBe(15)
  expect(WRITE.length).toBe(15)
})

test('OB3 an unknown tool is other and a write, unless the server says read-only', () => {
  expect(slackFactOf(`${P}slack_frobnicate`, {}, NOW)).toEqual({ k: 'call', op: 'other', o: 'ok', at: NOW })
  expect(slackFactOf(`${P}slack_frobnicate`, { isReadOnly: true }, NOW)).toEqual({ k: 'call', op: 'other', o: 'ok', ro: 1, at: NOW })
  expect(slackFactOf(`${P}slack_send_message`, { isReadOnly: true }, NOW)?.ro).toBe(1)
  // A name that only looks like a table key (an inherited property) is unknown.
  expect(slackFactOf(`${P}constructor`, {}, NOW)).toEqual({ k: 'call', op: 'other', o: 'ok', at: NOW })
  expect(slackFactOf(`${P}toString`, {}, NOW)?.ro).toBeUndefined()
})

test('OB4 auth events are auth, other and never read-only', () => {
  for (const name of ['authenticate', 'complete_authentication']) {
    expect(slackFactOf(P + name, {}, NOW), name).toEqual({ k: 'auth', op: 'other', o: 'ok', at: NOW })
    expect(slackFactOf(P + name, { isReadOnly: true }, NOW)?.ro, name).toBeUndefined()
  }
})

test('OB5 the outcome is denied for a deny, error for an error, else ok', () => {
  const tool = `${P}slack_send_message`
  expect(slackFactOf(tool, { deny: 'no' }, NOW)?.o).toBe('denied')
  expect(slackFactOf(tool, { deny: { reason: 'x' }, isError: true }, NOW)?.o).toBe('denied')
  expect(slackFactOf(tool, { isError: true }, NOW)?.o).toBe('error')
  expect(slackFactOf(tool, { deny: undefined }, NOW)?.o).toBe('ok')
  expect(slackFactOf(tool, { result: 'x', text: 'secret' } as any, NOW)?.o).toBe('ok')
  expect(slackFactOf(tool, undefined, NOW)?.o).toBe('ok')
  // Time is whole seconds.
  expect(slackFactOf(tool, {}, NOW + 0.9)?.at).toBe(NOW)
})

test('OB6 every string in any fact is one of the fixed values', () => {
  const tools = [...READ, ...WRITE].map(([name]) => name).concat(['authenticate', 'complete_authentication', 'slack_made_up'])
  const rans = [{}, { isError: true }, { deny: 'secret text' }, { isReadOnly: true }, { result: 'secret', text: 'secret', ref: 'secret' }]
  const allowed = new Set<string>([...KINDS, ...OPS, ...OUTCOMES])
  for (const name of tools) {
    for (const ran of rans) {
      const fact = slackFactOf(P + name, ran as any, NOW) as SeenInput
      expect(Object.keys(fact).every(key => ['k', 'op', 'o', 'ro', 'at'].includes(key))).toBe(true)
      for (const [key, value] of Object.entries(fact)) {
        if (typeof value === 'string') {
          expect(allowed.has(value), `${key}=${value}`).toBe(true)
        }
      }
      expect(JSON.stringify(fact)).not.toContain('secret')
      expect(JSON.stringify(fact)).not.toContain('slack')
    }
  }
})

const fact = (at: number, over: Partial<SeenInput> = {}): SeenInput => ({ k: 'call', op: 'read', o: 'ok', at, ...over })

test('OB7 the ring takes sequence numbers, keeps 64 and drops facts older than 48 h', () => {
  let record = freshSeen()
  const nowMs = NOW * 1000
  for (let i = 0; i < 70; i += 1) {
    record = appendSeen(record, fact(NOW), nowMs)
  }
  expect(record.next).toBe(70)
  expect(record.facts.length).toBe(SEEN_MAX)
  expect(record.facts.map(f => f.q)).toEqual(Array.from({ length: 64 }, (_, i) => 6 + i))
  // Monotonic, and a record of its own shape.
  expect(Object.keys(record)).toEqual(['v', 'next', 'facts'])
  expect(record.v).toBe(1)

  const stale = appendSeen(freshSeen(), fact(NOW - 48 * 3600 + 5), nowMs)
  expect(stale.facts.length).toBe(1)
  const later = appendSeen(stale, fact(NOW), nowMs + 10_000)
  expect(later.facts.map(f => f.q)).toEqual([1])
  expect(later.next).toBe(2)
  const edge = appendSeen(freshSeen(), fact(NOW - 48 * 3600 + 1), nowMs)
  expect(edge.facts.length).toBe(1)
  expect(SEEN_TTL_MS).toBe(48 * 3600_000)
})

test('OB8 a stored record is read strictly; anything malformed is no record', () => {
  const good: SeenRecord = { v: 1, next: 3, facts: [{ k: 'call', op: 'send', o: 'ok', at: NOW, q: 1 }, { k: 'auth', op: 'other', o: 'error', ro: 1, at: NOW, q: 2 }] }
  expect(seenOf(JSON.parse(JSON.stringify(good)))).toEqual(good)
  expect(seenOf(freshSeen())).toEqual(freshSeen())
  const bad: unknown[] = [
    undefined,
    null,
    [],
    'x',
    { ...good, v: 2 },
    { ...good, extra: 1 },
    { ...good, next: -1 },
    { ...good, next: 1.5 },
    { ...good, next: 2 },
    { ...good, facts: 'x' },
    { ...good, facts: Array.from({ length: 65 }, (_, q) => ({ k: 'call', op: 'read', o: 'ok', at: NOW, q })), next: 100 },
    { ...good, facts: [{ ...good.facts[0], op: 'search_x' }] },
    { ...good, facts: [{ ...good.facts[0], k: 'x' }] },
    { ...good, facts: [{ ...good.facts[0], o: 'maybe' }] },
    { ...good, facts: [{ ...good.facts[0], ro: 0 }] },
    { ...good, facts: [{ ...good.facts[0], at: 1.5 }] },
    { ...good, facts: [{ ...good.facts[0], tool: 'x' }] },
    { ...good, facts: [good.facts[1], good.facts[0]] },
    { ...good, facts: [good.facts[0], good.facts[0]] },
  ]
  for (const value of bad) {
    expect(seenOf(value), JSON.stringify(value)).toBeUndefined()
  }
})

test('OB9 stale and unreadable seen records are pruned, never the own', () => {
  const nowMs = NOW * 1000
  const records = [
    { token: 'own', at: undefined },
    { token: 'old', at: nowMs - SEEN_TTL_MS },
    { token: 'edge', at: nowMs - SEEN_TTL_MS + 1 },
    { token: 'bad', at: undefined },
  ]
  expect(seenPrune(records, 'own', nowMs)).toEqual(['old', 'bad'])
})

// ---- the plugin's use of it ----

const MINUTE = 60_000
const START = new Date(2026, 5, 10, 9, 0, 0).getTime()
const SALT = '0123456789abcdef'
const copy = (value: unknown) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)))
const world = {
  db: new Map<string, unknown>(),
  seenSets: [] as { at: number; key: string; value: any }[],
  calls: [] as string[],
  deletes: [] as string[],
  ran: { result: {} } as Record<string, unknown>,
}
const OWN = `seen:${liveTokenOf(SALT, '2026-06-10', sessionKeyOf(SALT, 'sess-1'))}`

const rig = (on: any, entries: Record<string, unknown> = {}): MockClock => {
  world.db = new Map(Object.entries({ farm: { ...freshFarm(), anonSalt: SALT }, ...entries }).map(([key, value]) => [key, copy(value)]))
  world.seenSets = []
  world.calls = []
  world.deletes = []
  world.ran = { result: {} }
  const clock = mock.clock(on, { now: START })
  mock.env(on, { HOME: '/home/jeb', JEB_VISITS: 'off', JEB_UNLOCKS: 'off', JEB_CREATIVITY: 'off', JEB_NEWS: 'null' })
  on('fs.read', (_: any, e: any) => {
    throw new Error(`ENOENT ${String(e.path)}`)
  })
  on('store.get', (_: any, e: any) => ({ value: copy(world.db.get(e.key)) }))
  on('store.set', (_: any, e: any) => {
    if (String(e.key).startsWith('seen:')) {
      world.seenSets.push({ at: clock.now(), key: e.key, value: copy(e.value) })
    }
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
  on('tool.call', () => world.ran)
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

test('OB10 a Slack call is written to seen:<token> at most every 2 s, and once more at session end', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await $.turn.start({ text: 'go', turnId: 't1' })
  const from = world.seenSets.length
  for (let i = 0; i < 40; i += 1) {
    await $.tool.call({ tool: `${P}slack_read_channel`, channel: 'C0SECRET', text: 'secret words' })
    await clock.advance(250)
  }
  const writes = world.seenSets.slice(from)
  const perWindow = new Map<number, number>()
  for (const write of writes) {
    expect(write.key).toBe(OWN)
    const bucket = Math.floor((write.at - START) / 2_000)
    perWindow.set(bucket, (perWindow.get(bucket) ?? 0) + 1)
  }
  expect(writes.length).toBeGreaterThanOrEqual(4)
  expect(writes.length).toBeLessThanOrEqual(6)
  for (let i = 1; i < writes.length; i += 1) {
    expect((writes[i] as any).at - (writes[i - 1] as any).at).toBeGreaterThanOrEqual(2_000)
  }
  const last = world.db.get(OWN) as SeenRecord
  expect(seenOf(last)).toBeDefined()
  expect(last.facts.map(f => f.q)).toEqual(Array.from({ length: last.facts.length }, (_, i) => i))
  const text = JSON.stringify(world.seenSets.map(w => w.value))
  for (const raw of ['SECRET', 'secret', 'slack', 'Slack', 'sess-']) {
    expect(text.includes(raw), raw).toBe(false)
  }

  // A call right before the end is flushed by the end itself.
  await $.tool.call({ tool: `${P}slack_send_message` })
  const before = world.seenSets.length
  await $.session.end({ reason: 'prompt_input_exit', sessionId: 'sess-1', resume: { id: 'sess-1' } })
  await clock.settle()
  expect(world.seenSets.length).toBe(before + 1)
  expect((world.db.get(OWN) as SeenRecord).facts.length).toBe(41)
  // The record stays for the app: ending takes only the live record.
  expect(world.deletes).not.toContain(OWN)
})

test('OB11 a quiet tick makes no $ call, and a call of another server writes nothing', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await $.tool.call({ tool: 'mcp__claude_ai_Sentry__search_issues' })
  await $.tool.call({ tool: 'mcp__slack__slack_send_message' })
  await $.tool.call({ tool: 'mcp__claude_ai_Slack2__slack_send_message' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await clock.advance(5_000)
  expect(world.seenSets.length).toBe(0)
  expect([...world.db.keys()].some(key => key.startsWith('seen:'))).toBe(false)

  await $.tool.call({ tool: `${P}slack_search_public` })
  await clock.advance(3_000)
  expect(world.seenSets.length).toBe(1)
  // Nothing new: ten quiet seconds write no seen record.
  await clock.advance(10_000)
  expect(world.seenSets.length).toBe(1)
})

test('OB12 outcomes reach the record: error, denied and ro', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  world.ran = { result: {}, isError: true }
  await $.tool.call({ tool: `${P}slack_send_message` })
  world.ran = { deny: 'blocked' }
  await $.tool.call({ tool: `${P}slack_send_message_draft` })
  world.ran = { result: {} }
  await $.tool.call({ tool: `${P}authenticate` })
  await $.session.end({ reason: 'prompt_input_exit', sessionId: 'sess-1', resume: { id: 'sess-1' } })
  await clock.settle()
  const record = world.db.get(OWN) as SeenRecord
  expect(record.facts.map(f => [f.k, f.op, f.o, f.ro])).toEqual([
    ['call', 'send', 'error', undefined],
    ['call', 'draft', 'denied', undefined],
    ['auth', 'other', 'ok', undefined],
  ])
})

test('OB13 stale and unreadable seen keys are pruned with the live keys; fresh ones and the own stay', { timeoutMs: 60_000 }, async ($, on) => {
  const old = Math.floor((START - SEEN_TTL_MS - MINUTE) / 1000)
  const fresh = Math.floor((START - MINUTE) / 1000)
  const rec = (at: number): SeenRecord => ({ v: 1, next: 1, facts: [{ k: 'call', op: 'read', o: 'ok', at, q: 0 }] })
  const clock = rig(on, {
    'seen:stale0000000': rec(old),
    'seen:fresh0000000': rec(fresh),
    'seen:broken': { nope: true },
    'seen:empty': freshSeen(),
    'live:stale0000000': { v: 1, at: START - 2 * 3_600_000, frame: 0 },
  })
  await start($)
  await clock.settle()
  const keys = [...world.db.keys()]
  expect(keys).not.toContain('seen:stale0000000')
  expect(keys).not.toContain('seen:broken')
  expect(keys).not.toContain('seen:empty')
  expect(keys).toContain('seen:fresh0000000')
  expect(keys).not.toContain('live:stale0000000')
})
