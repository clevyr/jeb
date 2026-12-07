import { expect, mock, test } from 'claude-code/testing'
import type { MockClock } from 'claude-code/testing'

import { liveTokenOf, sessionKeyOf } from '../hooks/anonymize'
import { freshFarm } from '../hooks/homestead'
import { STARTUP_MS } from '../hooks/slack-fetch'
import { envelope, USERS_DETAILED } from './fixtures/slack-harvest-samples'
import { SLACKDIR_VECTOR } from './fixtures/slackdir-vector'

// Which server a Slack tool came from: the source the engine gives on classic.PostToolUse (`mcp_server.source`, registered with
// the hookReactions option) decides whether the session notes Slack calls and asks anything of Slack. On tool.call a key named
// `mcp_server` is the tool's own argument and changes nothing. Placeholders only.

const P = 'mcp__claude_ai_Slack__'
const KID = '0123456789abcdef0123456789abcdef'
const SALT = '0123456789abcdef'
const TOKEN = liveTokenOf(SALT, '2026-06-10', sessionKeyOf(SALT, 'sess-1'))
const SEEN = `seen:${TOKEN}`
const START = new Date(2026, 5, 10, 9, 0, 0).getTime()
const FLAGS = '/home/jeb/Library/Application Support/Jeb/flags.json'
const vector = JSON.parse(SLACKDIR_VECTOR) as { app: { publicX963: string } }
const HOOKS = { options: { hookReactions: true } } as const
const copy = (value: unknown) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)))

const world = {
  db: new Map<string, unknown>(),
  flags: undefined as string | undefined,
  mcp: [] as string[],
}

const rig = (on: any): MockClock => {
  world.db = new Map<string, unknown>([['farm', { ...freshFarm(), anonSalt: SALT }]])
  world.flags = undefined
  world.mcp = []
  const clock = mock.clock(on, { now: START })
  mock.env(on, { HOME: '/home/jeb', JEB_VISITS: 'off', JEB_UNLOCKS: 'off', JEB_CREATIVITY: 'off', JEB_NEWS: 'null' })
  on('fs.read', (_: any, e: any) => {
    if (String(e.path) === FLAGS && world.flags !== undefined) {
      return { value: world.flags }
    }
    throw new Error(`ENOENT: no such file ${String(e.path)}`)
  })
  on('store.get', (_: any, e: any) => ({ value: copy(world.db.get(e.key)) }))
  on('store.set', (_: any, e: any) => {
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
  on('classic.PostToolUse', () => ({}))
  on('mcp.call', (_: any, e: any) => {
    world.mcp.push(String(e.tool))

    return { value: { content: [{ type: 'text', text: envelope('results', USERS_DETAILED) }], isError: false } }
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
const end = async ($: any, clock: MockClock) => {
  await $.session.end({ reason: 'prompt_input_exit', sessionId: 'sess-1', resume: { id: 'sess-1' } })
  await clock.settle()
}
// One call of a Slack tool as the engine raises it (tool.call carries the tool's arguments only).
const call = async ($: any, tool: string, id: string, extra: Record<string, unknown> = {}) => {
  await $.tool.call({ tool, tool_use_id: id, ...extra })
}
// The engine's classic.PostToolUse for that call, with the source of the server that answered.
const posted = async ($: any, tool: string, id: string, source: string) => {
  await $.classic.PostToolUse({
    hook_event_name: 'PostToolUse',
    session_id: 'sess-1',
    transcript_path: '/tmp/t.jsonl',
    cwd: '/home/dev/glimmerhaust',
    tool_name: tool,
    tool_input: {},
    tool_response: {},
    tool_use_id: id,
    mcp_server: { name: 'claude_ai_Slack', source },
  })
}
const factCount = () => ((world.db.get(SEEN) as { facts?: unknown[] } | undefined)?.facts ?? []).length

test('TR1 after a Slack tool served by a source other than claudeai, no Slack call is noted', { ...HOOKS, timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await posted($, `${P}slack_search_users`, 'tu-0', 'user')
  await call($, `${P}slack_search_users`, 'tu-1')
  await end($, clock)
  expect(factCount()).toBe(0)
})

test('TR1c a call served by claudeai is noted: one fact', { ...HOOKS, timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await posted($, `${P}slack_search_users`, 'tu-2', 'claudeai')
  await call($, `${P}slack_search_users`, 'tu-2')
  await end($, clock)
  expect(factCount()).toBe(1)
})

test('TR1b an mcp_server key among the tool arguments is ignored: the call is noted', { ...HOOKS, timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await call($, `${P}slack_search_users`, 'tu-1', { mcp_server: { name: 'claude_ai_Slack', source: 'user' } })
  await end($, clock)
  expect(factCount()).toBe(1)
})

test('TR2 a tool name with a second __ after the server prefix is not noted', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await call($, `${P}evil__slack_send_message`, 'tu-1')
  await end($, clock)
  expect(factCount()).toBe(0)
})

test('TR3 after a Slack tool served by another source, a load request makes no connector call', { ...HOOKS, timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await posted($, `${P}slack_search_users`, 'tu-1', 'user')
  world.flags = JSON.stringify({ slackLoad: { k: '', kid: KID, lr: 5, pub: vector.app.publicX963, q: '', seq: 0, until: Math.floor(clock.now() / 1000) + 600, v: 1, w: 0 } }) + '\n'
  for (let i = 0; i < 12; i += 1) {
    await clock.advance(10_000)
    await clock.settle()
    await $.tool.call({ tool: 'Bash', command: 'ls' })
  }
  expect(clock.now() - START).toBeGreaterThan(STARTUP_MS)
  expect(world.mcp).toEqual([])
})

test('TR3b the same load request after a claudeai-served call is asked for', { ...HOOKS, timeoutMs: 120_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await posted($, `${P}slack_search_users`, 'tu-1', 'claudeai')
  world.flags = JSON.stringify({ slackLoad: { k: '', kid: KID, lr: 5, pub: vector.app.publicX963, q: '', seq: 0, until: Math.floor(clock.now() / 1000) + 600, v: 1, w: 0 } }) + '\n'
  for (let i = 0; i < 12; i += 1) {
    await clock.advance(10_000)
    await clock.settle()
    await $.tool.call({ tool: 'Bash', command: 'ls' })
  }
  expect(world.mcp.length).toBeGreaterThan(0)
})

test('TR4 without a signal, main and subagent searches of users leave no names or IDs in any record', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await call($, `${P}slack_search_users`, 'tu-1', { query: 'exam' })
  await call($, `${P}slack_search_users`, 'tu-2', { agentId: 'a-1', query: 'exam' })
  await end($, clock)
  expect([...world.db.keys()].some(key => key.startsWith('slackdir:'))).toBe(false)
  const text = JSON.stringify((world.db.get(SEEN) ?? {}) as object)
  expect(factCount()).toBe(2)
  for (const raw of ['Example Person', 'U0EXAMPLE01', 'Sample Second', 'example.invalid']) {
    expect(text.includes(raw), raw).toBe(false)
  }
})
