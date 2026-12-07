import { expect, mock, test } from 'claude-code/testing'
import type { MockClock } from 'claude-code/testing'

import { freshFarm } from '../hooks/homestead'
import { liveTokenOf, sessionKeyOf } from '../hooks/anonymize'
import { scopePathOf } from '../hooks/flags'
import type { SeenRecord } from '../hooks/observe'
import { idsOfCall, isInScope, scopeOf, SCOPE_MAX_BYTES, SCOPE_FILE } from '../hooks/scope'
import type { Scope } from '../hooks/scope'

// The Slack scope: the pure reader and filter tested by return value, and the
// plugin's use of them tested by what reaches the store.

const P = 'mcp__claude_ai_Slack__'
const CH = 'C024BE7LR'
const CH2 = 'C0AAAAAAAA'
const DM = 'D024BE7LR'
const USER = 'U012AB3CD'
const USER2 = 'W0BBBBBBBB'
const file = (channels: string[], people: string[], on = true) => JSON.stringify({ v: 1, on, channels, people }) + '\n'
const scope = (channels: string[], people: string[], on = true, dms = true): Scope => ({ isOn: on, dms, channels: new Set(channels), people: new Set(people) })

test('SC1 a valid file is read; no file is undefined', () => {
  expect(scopeOf(file([CH], [USER]))).toEqual(scope([CH], [USER]))
  expect(scopeOf(file([CH], [USER]).trim())).toEqual(scope([CH], [USER]))
  expect(scopeOf(file([], [], false))).toEqual(scope([], [], false))
  expect(scopeOf(file([], []))).toEqual(scope([], []))
  expect(scopeOf(JSON.stringify({ v: 1, on: true, dms: false, channels: [CH], people: [USER] }))).toEqual(scope([CH], [USER], true, false))
  expect(scopeOf(JSON.stringify({ v: 1, on: true, dms: true, channels: [CH], people: [USER] }))).toEqual(scope([CH], [USER]))
  expect(scopeOf(undefined)).toBeUndefined()
  expect(scopeOf(null)).toBeUndefined()
  expect(SCOPE_FILE).toBe('scope.json')
  expect(scopePathOf('/j/', '/h')).toBe('/j/scope.json')
  expect(scopePathOf(undefined, '/h')).toBe('/h/Library/Application Support/Jeb/scope.json')
})

test('SC2 anything else that is present is none', () => {
  const ids = (n: number) => Array.from({ length: n }, (_, i) => `C${String(i).padStart(8, '0')}`)
  const bad: unknown[] = [
    '',
    'nope',
    '[]',
    '{}',
    5,
    JSON.stringify({ v: 2, on: true, channels: [], people: [] }),
    JSON.stringify({ v: '1', on: true, channels: [], people: [] }),
    JSON.stringify({ v: 1, on: 'true', channels: [], people: [] }),
    JSON.stringify({ v: 1, on: true, channels: [], people: [], extra: 1 }),
    JSON.stringify({ v: 1, on: true, dms: 'no', channels: [], people: [] }),
    JSON.stringify({ v: 1, on: true, dms: 1, channels: [], people: [] }),
    JSON.stringify({ v: 1, on: true, dms: null, channels: [], people: [] }),
    JSON.stringify({ v: 1, on: true, dms: false, channels: [], people: [], extra: 1 }),
    JSON.stringify({ v: 1, on: true, channels: [] }),
    file(['general'], []),
    file(['c024be7lr'], []),
    file([USER], []),
    file([DM], []),
    file([], [CH]),
    file([CH2, CH], []),
    file([CH, CH], []),
    file(ids(51), []),
    JSON.stringify({ v: 1, on: true, channels: [1], people: [] }),
    JSON.stringify({ v: 1, on: true, channels: 'C024BE7LR', people: [] }),
    file([CH], []) + ' '.repeat(SCOPE_MAX_BYTES),
  ]
  for (const text of bad) {
    expect(scopeOf(text), String(text).slice(0, 60)).toBe('none')
  }
  expect(scopeOf(file(ids(50), []))).not.toBe('none')
  const exact = file([CH], []).trimEnd()
  expect(scopeOf(exact + ' '.repeat(SCOPE_MAX_BYTES - exact.length))).not.toBe('none')
})

test('SC3 idsOfCall reads only the ID-shaped arguments of each tool family', () => {
  const ids = (name: string, input: Record<string, unknown>) => idsOfCall(P + name, input)
  for (const name of ['slack_read_channel', 'slack_read_thread', 'slack_get_reactions', 'slack_add_reaction', 'slack_send_message', 'slack_send_message_draft', 'slack_schedule_message', 'slack_list_channel_members', 'slack_complete_file_upload']) {
    expect(ids(name, { channel_id: CH, message: 'hi' }), name).toEqual({ channels: [CH], people: [] })
    // A user ID as the channel is a DM: a person.
    expect(ids(name, { channel_id: USER }), name).toEqual({ channels: [], people: [USER] })
    expect(ids(name, { channel_id: DM }), name).toEqual({ channels: [DM], people: [] })
    expect(ids(name, { channel_id: 'general' }), name).toEqual({ channels: [], people: [] })
    expect(ids(name, {}), name).toEqual({ channels: [], people: [] })
  }
  expect(ids('slack_read_user_profile', { user_id: USER })).toEqual({ channels: [], people: [USER] })
  expect(ids('slack_read_user_profile', {})).toEqual({ channels: [], people: [] })
  expect(ids('slack_create_conversation', { user_ids: [USER, USER2, 'x'] })).toEqual({ channels: [], people: [USER, USER2] })
  expect(ids('slack_create_conversation', { channel_name: 'x', user_ids: 'U012AB3CD' })).toEqual({ channels: [], people: [] })
  for (const name of ['slack_search_public', 'slack_search_public_and_private']) {
    expect(ids(name, { filters: `in:<#${CH}> from:<@${USER}> with:<@${USER2}|bob> creator:${USER} after:2026-01-01` }), name).toEqual({ channels: [CH], people: [USER, USER2, USER] })
    expect(ids(name, { filters: `in:<#${CH}|general> in:${CH2}` }), name).toEqual({ channels: [CH, CH2], people: [] })
    expect(ids(name, { filters: 'in:#general in:@bob from:bob is:thread' }), name).toEqual({ channels: [], people: [] })
    expect(ids(name, { filters: `-in:<#${CH}> -from:<@${USER}>` }), name).toEqual({ channels: [], people: [] })
    expect(ids(name, { keywords: [CH, USER], context_channel_id: CH, natural_language_query: USER }), name).toEqual({ channels: [], people: [] })
    expect(ids(name, { filters: 5 }), name).toEqual({ channels: [], people: [] })
  }
  for (const name of ['slack_search_channels', 'slack_search_users', 'slack_search_emojis', 'slack_list_user_channels', 'slack_read_canvas', 'slack_update_canvas', 'slack_read_file', 'slack_read_list', 'authenticate']) {
    expect(ids(name, { channel_id: CH, user_id: USER, filters: `in:<#${CH}>`, canvas_id: 'F024BE7LR', team_id: 'T024BE7LR' }), name).toEqual({ channels: [], people: [] })
  }
  expect(idsOfCall('mcp__other__slack_read_channel', { channel_id: CH })).toEqual({ channels: [], people: [] })
})

test('SC4 isInScope: off, empty, in, out, no target, auth, invalid', () => {
  const t = (name: string, input: Record<string, unknown>, s: Scope | 'none' | undefined, kind: 'call' | 'auth' = 'call') => isInScope(s, P + name, input, kind)
  const read = { channel_id: CH }
  // no file or off: everything
  expect(t('slack_read_channel', read, undefined)).toBe(true)
  expect(t('slack_search_users', {}, undefined)).toBe(true)
  expect(t('slack_read_channel', read, scope([], [], false))).toBe(true)
  // on and empty: nothing, auth excepted
  expect(t('slack_read_channel', read, scope([], []))).toBe(false)
  expect(t('authenticate', {}, scope([], []), 'auth')).toBe(true)
  // on: only a listed channel or person
  expect(t('slack_read_channel', read, scope([CH], []))).toBe(true)
  expect(t('slack_read_channel', { channel_id: CH2 }, scope([CH], []))).toBe(false)
  expect(t('slack_read_channel', { channel_id: USER }, scope([CH], [USER]))).toBe(true)
  expect(t('slack_read_channel', { channel_id: USER }, scope([USER], []))).toBe(false)
  expect(t('slack_search_public', { filters: `from:<@${USER}>` }, scope([], [USER]))).toBe(true)
  expect(t('slack_search_public', { filters: `in:<#${CH2}> from:<@${USER}>` }, scope([CH], [USER]))).toBe(true)
  expect(t('slack_search_public', { keywords: ['x'] }, scope([CH], [USER]))).toBe(false)
  expect(t('slack_search_users', {}, scope([CH], [USER]))).toBe(false)
  expect(t('slack_list_user_channels', {}, scope([CH], [USER]))).toBe(false)
  expect(t('slack_read_canvas', { canvas_id: 'F024BE7LR' }, scope([CH], [USER]))).toBe(false)
  expect(t('slack_read_user_profile', {}, scope([CH], [USER]))).toBe(false)
  // invalid file: nothing at all
  expect(t('slack_read_channel', read, 'none')).toBe(false)
  expect(t('authenticate', {}, 'none', 'auth')).toBe(false)
})

// ---- the plugin's use of it ----

const MINUTE = 60_000
const START = new Date(2026, 5, 10, 9, 0, 0).getTime()
const SALT = '0123456789abcdef'
const copy = (value: unknown) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)))
const world = {
  db: new Map<string, unknown>(),
  writes: [] as string[],
  reads: [] as { at: number; path: string }[],
  scope: undefined as string | undefined | Error,
}
const OWN = `seen:${liveTokenOf(SALT, '2026-06-10', sessionKeyOf(SALT, 'sess-1'))}`

const rig = (on: any): MockClock => {
  world.db = new Map([['farm', { ...freshFarm(), anonSalt: SALT }]])
  world.writes = []
  world.reads = []
  const clock = mock.clock(on, { now: START })
  mock.env(on, { HOME: '/home/jeb', JEB_VISITS: 'off', JEB_UNLOCKS: 'off', JEB_CREATIVITY: 'off', JEB_NEWS: 'null' })
  on('fs.read', (_: any, e: any) => {
    const path = String(e.path)
    if (!path.endsWith(`/${SCOPE_FILE}`)) {
      throw new Error(`ENOENT ${path}`)
    }
    world.reads.push({ at: clock.now(), path })
    // A host that finds the file but gives back something that is not its text.
    if (world.scope instanceof Error) {
      return { value: 12345 }
    }
    if (world.scope === undefined) {
      throw new Error(`ENOENT: no such file ${path}`)
    }

    return { value: world.scope }
  })
  on('store.get', (_: any, e: any) => ({ value: copy(world.db.get(e.key)) }))
  on('store.set', (_: any, e: any) => {
    world.writes.push(JSON.stringify([e.key, e.value]))
    world.db.set(e.key, copy(e.value))

    return { value: undefined }
  })
  on('store.delete', (_: any, e: any) => {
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
  on('tool.call', () => ({ result: {} }))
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

// Runs one session of calls and returns the facts that were stored.
const run = async ($: any, on: any, text: string | undefined | Error, calls: [string, Record<string, unknown>][]) => {
  world.scope = text
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  for (const [tool, input] of calls) {
    await $.tool.call({ tool: P + tool, ...input })
    await clock.advance(100)
  }
  await $.session.end({ reason: 'prompt_input_exit', sessionId: 'sess-1', resume: { id: 'sess-1' } })
  await clock.settle()

  return ((world.db.get(OWN) as SeenRecord | undefined)?.facts ?? []).map(f => `${f.k}:${f.op}`)
}

const MIX: [string, Record<string, unknown>][] = [
  ['slack_read_channel', { channel_id: CH }],
  ['slack_read_channel', { channel_id: CH2 }],
  ['slack_send_message', { channel_id: USER, message: 'private words' }],
  ['slack_search_public', { filters: `from:<@${USER2}>`, keywords: ['x'] }],
  ['slack_search_public', { keywords: ['x'] }],
  ['slack_search_users', { keywords: ['x'] }],
  ['slack_list_user_channels', {}],
  ['authenticate', {}],
]

const ALL = ['call:read', 'call:read', 'call:send', 'call:search', 'call:search', 'call:search', 'call:read', 'auth:other']
const CASES: [string, string | undefined | Error, string[]][] = [
  ['SC5a no file: every call is recorded', undefined, ALL],
  ['SC5b filter off: every call is recorded', file([], [], false), ALL],
  ['SC6a on: only calls naming a listed channel or person are recorded, auth too', file([CH], [USER]), ['call:read', 'call:send', 'auth:other']],
  ['SC6b on: a listed person in a search filter', file([], [USER2]), ['call:search', 'auth:other']],
  ['SC7 on with empty lists records nothing but auth', file([], []), ['auth:other']],
  ['SC8a malformed file records nothing', 'not json', []],
  ['SC8b oversize file records nothing', file([CH], [USER]) + ' '.repeat(3000), []],
  ['SC8c file with an extra key records nothing', JSON.stringify({ v: 1, on: false, channels: [], people: [], x: 1 }), []],
  ['SC8d a read that gives no text records nothing', new Error('unreadable'), []],
]
for (const [name, text, want] of CASES) {
  test(name, { timeoutMs: 60_000 }, async ($, on) => {
    expect(await run($, on, text, MIX)).toEqual(want)
  })
}

test('SC9 the file is read at most once a minute, and only when a Slack call is seen', { timeoutMs: 120_000 }, async ($, on) => {
  world.scope = file([CH], [])
  const clock = rig(on)
  await start($)
  await clock.advance(30_000)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await $.tool.call({ tool: 'mcp__claude_ai_Sentry__search_issues' })
  expect(world.reads.length).toBe(0)
  for (let i = 0; i < 40; i += 1) {
    await $.tool.call({ tool: `${P}slack_read_channel`, channel_id: CH })
    await clock.advance(250)
  }
  expect(world.reads.length).toBe(1)
  await clock.advance(MINUTE)
  await $.tool.call({ tool: `${P}slack_read_channel`, channel_id: CH })
  expect(world.reads.length).toBe(2)
  // The change is seen on that read: the owner turns the filter on with nothing listed.
  world.scope = file([], [])
  await clock.advance(MINUTE)
  await $.tool.call({ tool: `${P}slack_read_channel`, channel_id: CH })
  expect(world.reads.length).toBe(3)
  const before = (world.db.get(OWN) as SeenRecord).next
  await $.tool.call({ tool: `${P}slack_read_channel`, channel_id: CH })
  expect((world.db.get(OWN) as SeenRecord).next).toBe(before)
})

test('SC10 no ID or argument of a call reaches any store write', { timeoutMs: 60_000 }, async ($, on) => {
  await run($, on, file([CH], [USER]), [
    ...MIX,
    ['slack_read_thread', { channel_id: CH, message_ts: '1700000000.000100' }],
  ])
  const text = world.writes.join('\n')
  expect(text).toContain('seen:')
  for (const secret of [CH, CH2, USER, USER2, 'private words', '1700000000', 'channel_id', SCOPE_FILE]) {
    expect(text.includes(secret), secret).toBe(false)
  }
})
