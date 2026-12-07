import type { McpToolResult } from 'claude-code'

import { SLACK_SERVER, WRITE_TOOL_NAMES } from './observe'

// The only way Jeb reads from the claude.ai Slack connector (see
// docs/design/connectors.md, section 3.16). Jeb never writes to Slack or acts on
// Claude's behalf: a tool is called only if it is on the allowlist below, with
// only the argument keys listed for it. This module is pure; the caller does the
// call, and nothing here uses `$`.

// Tool name -> the argument keys it may be given. Three reads are made, only while the
// desktop's "Load Slack names" setting is on and only from register's one call site: the
// channel list and a search of users or of channels, behind its picker (see slack-fetch.ts
// for the arguments and slack-dir.ts for the seal). team_id, name_prefix, shared, include_archived
// and a cursor on a search are deliberately not allowed.
export const SLACK_READ_ALLOW: Readonly<Record<string, readonly string[]>> = Object.freeze({
  slack_list_user_channels: Object.freeze(['types', 'limit', 'cursor', 'exclude_archived', 'format']),
  slack_search_users: Object.freeze(['keywords', 'natural_language_query', 'limit', 'response_format']),
  slack_search_channels: Object.freeze(['keywords', 'natural_language_query', 'limit', 'channel_types', 'response_format']),
})

// A numeric `limit` never goes past this.
const LIMIT_MAX = 200

export type McpCaller = (server: string, tool: string, args: Record<string, unknown>) => Promise<McpToolResult>
export type SlackRead = { ok: true; result: McpToolResult } | { ok: false; reason: 'not-allowed' | 'bad-args' | 'error' }

const has = (table: object, name: string) => Object.prototype.hasOwnProperty.call(table, name)
const isPlain = (value: unknown): value is Record<string, unknown> => {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    return false
  }
  const proto = Object.getPrototypeOf(value)

  return proto === Object.prototype || proto === null
}

// Reads one tool of the connector. `allow` is a seam for tests; the plugin passes
// nothing. The call never throws: a failed call is `error`.
export const slackRead = async (
  call: McpCaller,
  tool: string,
  args: Record<string, unknown>,
  allow: Readonly<Record<string, readonly string[]>> = SLACK_READ_ALLOW,
): Promise<SlackRead> => {
  if (typeof tool !== 'string' || !has(allow, tool) || WRITE_TOOL_NAMES.includes(tool)) {
    return { ok: false, reason: 'not-allowed' }
  }
  const keys = allow[tool] as readonly string[]
  if (!isPlain(args) || !Object.keys(args).every(key => keys.includes(key))) {
    return { ok: false, reason: 'bad-args' }
  }
  const sent: Record<string, unknown> = { ...args }
  if (typeof sent.limit === 'number' && sent.limit > LIMIT_MAX) {
    sent.limit = LIMIT_MAX
  }
  try {
    return { ok: true, result: await call(SLACK_SERVER, tool, sent) }
  } catch {
    return { ok: false, reason: 'error' }
  }
}
