import { mcpServerOf } from './mcp'

// Observed connectors (see docs/design/connectors.md, section 3.15): when Claude
// Code uses the claude.ai Slack connector, Jeb notes the kind of operation, how it
// went and when. A fact is enums and integers only: never a tool or server name,
// an argument, or anything a call returned. This module is pure; the plugin
// registers the call, and the store write lives in register.tsx.

export const SLACK_SERVER = 'claude_ai_Slack'
export const SEEN_PREFIX = 'seen:'
export const SEEN_VERSION = 1
// The ring keeps this many of the newest facts.
export const SEEN_MAX = 64
// A fact older than this is dropped, in milliseconds.
export const SEEN_TTL_MS = 48 * 3_600_000

export const KINDS = ['call', 'auth'] as const
export const OPS = ['search', 'read', 'send', 'draft', 'schedule', 'canvas', 'profile', 'other'] as const
export const OUTCOMES = ['ok', 'error', 'denied'] as const

export type SeenKind = (typeof KINDS)[number]
export type SeenOp = (typeof OPS)[number]
export type SeenOutcome = (typeof OUTCOMES)[number]
// `q` is assigned when the fact joins a record.
export type SeenInput = { k: SeenKind; op: SeenOp; o: SeenOutcome; ro?: 1; at: number }
export type SeenFact = SeenInput & { q: number }
export type SeenRecord = { v: typeof SEEN_VERSION; next: number; facts: SeenFact[] }

// The tools of the connector (verified 2026-12-01), by the part after the server.
const READ_OPS: Record<string, SeenOp> = {
  slack_search_public: 'search',
  slack_search_public_and_private: 'search',
  slack_search_channels: 'search',
  slack_search_users: 'search',
  slack_search_emojis: 'search',
  slack_read_channel: 'read',
  slack_read_thread: 'read',
  slack_read_file: 'read',
  slack_read_list: 'read',
  slack_read_list_comments: 'read',
  slack_get_reactions: 'read',
  slack_list_channel_members: 'read',
  slack_list_user_channels: 'read',
  slack_read_canvas: 'canvas',
  slack_read_user_profile: 'profile',
}
const WRITE_OPS: Record<string, SeenOp> = {
  slack_send_message: 'send',
  slack_send_message_draft: 'draft',
  slack_schedule_message: 'schedule',
  slack_create_canvas: 'canvas',
  slack_update_canvas: 'canvas',
  slack_add_reaction: 'other',
  slack_create_conversation: 'other',
  slack_create_list: 'other',
  slack_update_list: 'other',
  slack_add_list_record: 'other',
  slack_update_list_record: 'other',
  slack_add_list_comment: 'other',
  slack_update_list_comment: 'other',
  slack_get_file_upload_url: 'other',
  slack_complete_file_upload: 'other',
}
// The names of the connector's tools by kind, for the guard in slack-read.ts.
export const READ_TOOL_NAMES: readonly string[] = Object.freeze(Object.keys(READ_OPS))
export const WRITE_TOOL_NAMES: readonly string[] = Object.freeze(Object.keys(WRITE_OPS))
const AUTH_TOOLS = new Set(['authenticate', 'complete_authentication'])

const has = (table: Record<string, SeenOp>, name: string) => Object.prototype.hasOwnProperty.call(table, name)

// What a finished call looks like to Jeb: a denial, an error, or the result.
type Ran = { deny?: unknown; isError?: unknown; isReadOnly?: unknown }

// The fact for a finished call of the Slack connector, or undefined for any other
// tool (another server, or a Slack server of someone's own, included). The server's
// `isReadOnly` is taken when it is set; the known read tools count as read-only
// either way, since the connector's own declaration is not confirmed.
export const slackFactOf = (tool: string, ran: Ran | undefined, at: number): SeenInput | undefined => {
  if (mcpServerOf(tool) !== SLACK_SERVER) {
    return undefined
  }
  const name = tool.slice(`mcp__${SLACK_SERVER}__`.length)
  const outcome: SeenOutcome = ran !== undefined && 'deny' in ran && ran.deny !== undefined ? 'denied' : ran?.isError ? 'error' : 'ok'
  const time = Math.floor(at)
  if (AUTH_TOOLS.has(name)) {
    return { k: 'auth', op: 'other', o: outcome, at: time }
  }
  const isRead = has(READ_OPS, name)
  const op: SeenOp = isRead ? (READ_OPS[name] as SeenOp) : has(WRITE_OPS, name) ? (WRITE_OPS[name] as SeenOp) : 'other'

  return { k: 'call', op, o: outcome, ...(isRead || ran?.isReadOnly === true ? { ro: 1 as const } : {}), at: time }
}

export const freshSeen = (): SeenRecord => ({ v: SEEN_VERSION, next: 0, facts: [] })

// The record with a fact added: it takes the next sequence number, and the ring is
// trimmed to the newest SEEN_MAX facts, none older than SEEN_TTL_MS as of `nowMs`.
export const appendSeen = (record: SeenRecord, fact: SeenInput, nowMs: number): SeenRecord => {
  const facts = trimSeen([...record.facts, { ...fact, q: record.next }], nowMs)

  return { v: SEEN_VERSION, next: record.next + 1, facts }
}

// The same record with the stale and surplus facts dropped.
export const trimSeen = (facts: readonly SeenFact[], nowMs: number): SeenFact[] =>
  facts.filter(fact => fact.at * 1000 > nowMs - SEEN_TTL_MS).slice(-SEEN_MAX)

const isCount = (value: unknown): value is number => typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
const isOneOf = <T extends string>(list: readonly T[], value: unknown): value is T => typeof value === 'string' && (list as readonly string[]).includes(value)
const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)
const hasOnly = (value: Record<string, unknown>, keys: string[]) => Object.keys(value).every(key => keys.includes(key))

const factOf = (value: unknown): SeenFact | undefined => {
  if (!isRecord(value) || !hasOnly(value, ['k', 'op', 'o', 'ro', 'at', 'q'])) {
    return undefined
  }
  if (!isOneOf(KINDS, value.k) || !isOneOf(OPS, value.op) || !isOneOf(OUTCOMES, value.o) || !isCount(value.at) || !isCount(value.q)) {
    return undefined
  }
  if (value.ro !== undefined && value.ro !== 1) {
    return undefined
  }

  return { k: value.k, op: value.op, o: value.o, ...(value.ro === 1 ? { ro: 1 as const } : {}), at: value.at, q: value.q }
}

// A stored record, read strictly: anything malformed (a wrong version, an unknown
// field or value, facts out of order, a `next` that is not past every `q`) is no
// record, and the caller starts fresh.
export const seenOf = (value: unknown): SeenRecord | undefined => {
  if (!isRecord(value) || !hasOnly(value, ['v', 'next', 'facts']) || value.v !== SEEN_VERSION || !isCount(value.next) || !Array.isArray(value.facts)) {
    return undefined
  }
  if (value.facts.length > SEEN_MAX) {
    return undefined
  }
  const facts: SeenFact[] = []
  for (const raw of value.facts) {
    const fact = factOf(raw)
    const last = facts[facts.length - 1]
    if (fact === undefined || fact.q >= value.next || (last !== undefined && fact.q <= last.q)) {
      return undefined
    }
    facts.push(fact)
  }

  return { v: SEEN_VERSION, next: value.next, facts }
}

export const seenKey = (token: string) => `${SEEN_PREFIX}${token}`

// The token of a store key, if it is a seen record's.
export const seenTokenOfKey = (key: string) => (key.startsWith(SEEN_PREFIX) ? key.slice(SEEN_PREFIX.length) : undefined)

// The time (ms) of a stored record's newest fact, if it reads as a record with one.
export const seenAtOf = (value: unknown): number | undefined => {
  const record = seenOf(value)

  return record === undefined || record.facts.length === 0 ? undefined : Math.max(...record.facts.map(fact => fact.at)) * 1000
}

// The other sessions' seen records to take out: one that does not read as a record,
// has no facts, or whose newest fact is older than SEEN_TTL_MS. `self` is never among them.
export const seenPrune = (records: readonly { token: string; at: number | undefined }[], self: string, nowMs: number): string[] =>
  records.filter(({ token, at }) => token !== self && (at === undefined || at <= nowMs - SEEN_TTL_MS)).map(({ token }) => token)
