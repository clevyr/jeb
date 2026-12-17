import { expect, test } from 'claude-code/testing'
import type { EngineInterface } from 'claude-code'

import * as appFileMod from '../hooks/app-file'
import { APP_FILES, readAppFile } from '../hooks/app-file'
import type { AppFile } from '../hooks/app-file'
import * as flagsMod from '../hooks/flags'
import { SLACK_SERVER, WRITE_TOOL_NAMES } from '../hooks/observe'
import * as registerModule from '../hooks/register'
import * as slackCallMod from '../hooks/slack-call'
import { readSlack } from '../hooks/slack-call'
import * as slackReadMod from '../hooks/slack-read'

// The plugin's only file read and only MCP call live in two small modules the creative
// builder may not change (app-file.ts, slack-call.ts): tested by what a fake host is
// asked for and by the source of what the hook modules export.

const host = (files: Record<string, string>, error?: unknown) => {
  const reads: string[] = []
  const calls: [string, string, Record<string, unknown>][] = []
  const $ = {
    env: { get: async (name: string) => (name === 'JEB_HOME' ? '/scratch/jeb' : '/home/jeb') },
    fs: {
      read: async (path: string) => {
        reads.push(path)
        if (error !== undefined) {
          throw error
        }

        return files[path] ?? null
      },
    },
    mcp: {
      call: async (server: string, tool: string, args: Record<string, unknown>) => {
        calls.push([server, tool, args])

        return { content: [{ type: 'text', text: 'ok' }], isError: false }
      },
    },
  } as unknown as EngineInterface

  return { $, reads, calls }
}

test('PI1 readAppFile reads only flags.json, scope.json and story-ask.json, in the app folder', async () => {
  expect([...APP_FILES]).toEqual(['flags.json', 'scope.json', 'story-ask.json'])
  const h = host({ '/scratch/jeb/flags.json': '{"creativeDrops":false}', '/scratch/jeb/scope.json': '{"v":1}' })
  expect(await readAppFile(h.$, 'flags.json')).toBe('{"creativeDrops":false}')
  expect(await readAppFile(h.$, 'scope.json')).toBe('{"v":1}')
  for (const name of ['../.ssh/id_rsa', '/etc/passwd', 'world-view.json', 'flags.json/..', '', '__proto__']) {
    expect(await readAppFile(h.$, name as AppFile), name).toBeUndefined()
  }
  expect(h.reads).toEqual(['/scratch/jeb/flags.json', '/scratch/jeb/scope.json'])
})

test('PI2 readAppFile takes a missing file as absent and lets any other failure throw', async () => {
  expect(await readAppFile(host({}).$, 'flags.json')).toBeUndefined()
  expect(await readAppFile(host({}, Object.assign(new Error('gone'), { code: 'ENOENT' })).$, 'flags.json')).toBeUndefined()
  expect(await readAppFile(host({}, new Error('no implementation for fs.read')).$, 'scope.json')).toBeUndefined()
  let thrown: unknown
  try {
    await readAppFile(host({}, new Error('EACCES: permission denied')).$, 'flags.json')
  } catch (error) {
    thrown = error
  }
  expect(String(thrown)).toContain('EACCES')
})

test('PI3 readSlack never passes a write or unlisted tool to the host, and sends an allowed read to the Slack server', async () => {
  const h = host({})
  for (const tool of [...WRITE_TOOL_NAMES, 'slack_read_channel', 'authenticate', '__proto__']) {
    expect(await readSlack(h.$, tool, {}), tool).toEqual({ ok: false, reason: 'not-allowed' })
  }
  expect(h.calls).toEqual([])
  const done = await readSlack(h.$, 'slack_search_users', { keywords: 'ann', limit: 5000 })
  expect(done.ok).toBe(true)
  expect(h.calls).toEqual([[SLACK_SERVER, 'slack_search_users', { keywords: 'ann', limit: 200 }]])
})

test('PI4 the one file read and the one MCP call are in the pinned modules, not in register or flags', () => {
  const source = (mod: Record<string, unknown>) => Object.values(mod).filter(one => typeof one === 'function').map(String).join('\n')
  expect(Object.keys(slackCallMod)).toEqual(['readSlack'])
  expect(Object.keys(appFileMod).sort()).toEqual(['APP_FILES', 'appFilePathOf', 'readAppFile'])
  expect(source(slackCallMod)).toContain('.mcp.call(')
  expect(source(appFileMod)).toContain('.fs.read(')
  for (const [name, mod] of Object.entries({ register: registerModule, flags: flagsMod, 'slack-read': slackReadMod })) {
    expect(/\.mcp\.|\.fs\.read/.test(source(mod)), `${name} reads a file or calls MCP`).toBe(false)
  }
  expect(Object.isFrozen(APP_FILES)).toBe(true)
})
