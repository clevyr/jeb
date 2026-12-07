import { expect, mock, test } from 'claude-code/testing'

import { freshFarm } from '../hooks/homestead'
import { READ_TOOL_NAMES, WRITE_TOOL_NAMES } from '../hooks/observe'
import { SLACK_READ_ALLOW, slackRead } from '../hooks/slack-read'
import type { McpCaller } from '../hooks/slack-read'

// The guard that keeps Jeb from ever writing to Slack: slackRead tested by return
// value and by what a spy caller receives, and the plugin tested by what reaches
// and leaves the tool call.

const P = 'mcp__claude_ai_Slack__'
const OK = { content: [], isError: false }
const TABLE = { slack_read_channel: ['channel', 'limit'] }

const spy = () => {
  const calls: [string, string, Record<string, unknown>][] = []
  const call: McpCaller = async (server, tool, args) => {
    calls.push([server, tool, args])

    return OK
  }

  return { calls, call }
}

test('SR1 no write, unknown, odd-cased or inherited name is allowed, and the caller is never invoked', async () => {
  const names = [
    ...WRITE_TOOL_NAMES,
    // the allowlisted reads are tested in slack-fetch.test.tsx (SF8)
    ...READ_TOOL_NAMES.filter(name => !Object.hasOwn(SLACK_READ_ALLOW, name)),
    'authenticate',
    'complete_authentication',
    'slack_delete_everything',
    `${P}slack_send_message`,
    'SLACK_SEND_MESSAGE',
    ' slack_send_message',
    '__proto__',
    'constructor',
    'toString',
    'hasOwnProperty',
  ]
  const s = spy()
  for (const name of names) {
    expect(await slackRead(s.call, name, {}), name).toEqual({ ok: false, reason: 'not-allowed' })
  }
  // The same with a table that allows a read: a write name is still refused.
  const writeAllowed = Object.fromEntries(WRITE_TOOL_NAMES.map(name => [name, ['text']]))
  for (const name of WRITE_TOOL_NAMES) {
    expect(await slackRead(s.call, name, { text: 'x' }, writeAllowed), name).toEqual({ ok: false, reason: 'not-allowed' })
  }
  for (const name of ['__proto__', 'constructor', 'toString']) {
    expect(await slackRead(s.call, name, {}, TABLE), name).toEqual({ ok: false, reason: 'not-allowed' })
  }
  expect(s.calls.length).toBe(0)
})

test('SR2 an allowed tool takes only its keys, caps limit, names the server and never throws', async () => {
  const s = spy()
  expect(await slackRead(s.call, 'slack_read_channel', { channel: 'C1', extra: 1 }, TABLE)).toEqual({ ok: false, reason: 'bad-args' })
  expect(await slackRead(s.call, 'slack_read_channel', [] as any, TABLE)).toEqual({ ok: false, reason: 'bad-args' })
  expect(await slackRead(s.call, 'slack_read_channel', null as any, TABLE)).toEqual({ ok: false, reason: 'bad-args' })
  expect(s.calls.length).toBe(0)

  const args = { channel: 'C1', limit: 5000 }
  expect(await slackRead(s.call, 'slack_read_channel', args, TABLE)).toEqual({ ok: true, result: OK })
  expect(s.calls).toEqual([['claude_ai_Slack', 'slack_read_channel', { channel: 'C1', limit: 200 }]])
  expect(args).toEqual({ channel: 'C1', limit: 5000 })
  await slackRead(s.call, 'slack_read_channel', { limit: 10 }, TABLE)
  expect((s.calls[1] as any)[2]).toEqual({ limit: 10 })

  const rejects: McpCaller = () => Promise.reject(new Error('boom'))
  const throws: McpCaller = () => {
    throw new Error('boom')
  }
  expect(await slackRead(rejects, 'slack_read_channel', {}, TABLE)).toEqual({ ok: false, reason: 'error' })
  expect(await slackRead(throws, 'slack_read_channel', {}, TABLE)).toEqual({ ok: false, reason: 'error' })
})

test('SR3 the allowlist holds only read tools, no write tool, and is frozen', () => {
  const keys = Object.keys(SLACK_READ_ALLOW)
  for (const key of keys) {
    expect(READ_TOOL_NAMES.includes(key), key).toBe(true)
    expect(WRITE_TOOL_NAMES.includes(key), key).toBe(false)
    expect(Object.isFrozen(SLACK_READ_ALLOW[key]), key).toBe(true)
  }
  expect(Object.isFrozen(SLACK_READ_ALLOW)).toBe(true)
  expect(Object.isFrozen(READ_TOOL_NAMES)).toBe(true)
  expect(Object.isFrozen(WRITE_TOOL_NAMES)).toBe(true)
  try {
    ;(SLACK_READ_ALLOW as any).slack_send_message = ['text']
  } catch {
    // a frozen object may throw in strict mode
  }
  expect(Object.keys(SLACK_READ_ALLOW)).toEqual(keys)
})

const world = { calls: [] as any[], mcp: 0, ran: { result: { content: 'kept' } } as Record<string, unknown> }

const rig = (on: any) => {
  world.calls = []
  world.mcp = 0
  world.ran = { result: { content: 'kept' } }
  const db = new Map<string, unknown>([['farm', { ...freshFarm(), anonSalt: '0123456789abcdef' }]])
  const clock = mock.clock(on, { now: new Date(2026, 5, 10, 9, 0, 0).getTime() })
  mock.env(on, { HOME: '/home/jeb', JEB_VISITS: 'off', JEB_UNLOCKS: 'off', JEB_CREATIVITY: 'off', JEB_NEWS: 'null' })
  on('fs.read', (_: any, e: any) => {
    throw new Error(`ENOENT ${String(e.path)}`)
  })
  on('store.get', (_: any, e: any) => ({ value: db.get(e.key) }))
  on('store.set', (_: any, e: any) => {
    db.set(e.key, JSON.parse(JSON.stringify(e.value ?? null)))

    return { value: undefined }
  })
  on('store.delete', (_: any, e: any) => {
    db.delete(e.key)

    return { value: undefined }
  })
  on('store.keys', () => ({ value: [...db.keys()] }))
  on('ui.toast', () => ({ value: undefined }))
  on('audio.play', () => ({ value: undefined }))
  on('audio.speak', () => ({ value: { synthesizer: 'test' } }))
  on('command.register', () => ({ value: { command: 'jeb' } }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.end', (_: any, e: any) => ({ sessionId: e.sessionId }))
  // The core of a tool call: it records what reached it and answers.
  on('tool.call', (_: any, e: any) => {
    world.calls.push(JSON.parse(JSON.stringify(e)))

    return world.ran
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

test('SR4 the plugin lets every tool call through untouched, Slack writes included', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  const inputs = [
    { tool: `${P}slack_send_message`, channel: 'C1', text: 'hello' },
    { tool: `${P}slack_read_channel`, channel: 'C1', limit: 5 },
    { tool: 'mcp__claude_ai_Sentry__search_issues', query: 'is:unresolved' },
    { tool: 'Bash', command: 'ls -la' },
  ]
  for (const input of inputs) {
    const before = world.calls.length
    world.ran = { result: { content: [{ type: 'text', text: `ran ${input.tool}` }] } }
    const out = await $.tool.call(input)
    expect(world.calls.length - before, input.tool).toBe(1)
    // The engine adds the call's own id; everything Claude sent is as sent.
    const { tool_use_id: id, ...reached } = world.calls[world.calls.length - 1]
    expect(typeof id, input.tool).toBe('string')
    expect(reached, input.tool).toEqual(input)
    expect(out, input.tool).toEqual(world.ran)
    expect('deny' in (out as object), input.tool).toBe(false)
  }
  expect(world.calls.length).toBe(inputs.length)
})

test('SR5 without the app\'s load signal, across a session the plugin raises no mcp.call and no tool.call of its own', { timeoutMs: 60_000 }, async ($, on) => {
  const clock = rig(on)
  await start($)
  await clock.advance(1_000)
  await $.turn.start({ text: 'go', turnId: 't1' })
  const sent = [`${P}slack_send_message`, `${P}slack_read_channel`, `${P}slack_search_public`, `${P}authenticate`]
  for (const tool of sent) {
    await $.tool.call({ tool })
    await clock.advance(500)
  }
  await clock.advance(30_000)
  await $.session.end({ reason: 'prompt_input_exit', sessionId: 'sess-1', resume: { id: 'sess-1' } })
  await clock.settle()
  expect(world.mcp).toBe(0)
  expect(world.calls.map(call => call.tool)).toEqual(sent)
})
