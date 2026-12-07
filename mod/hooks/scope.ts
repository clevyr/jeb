import { mcpServerOf } from './mcp'
import { SLACK_SERVER } from './observe'

// The Slack scope (see docs/design/connectors.md, 3.17): an opt-in filter on which
// Slack calls Jeb records. The app writes scope.json (desktop/src/Scope.swift); this
// module reads it strictly and decides. It is pure: the file read is in register.tsx.
// The IDs are only ever compared, never stored, logged or put in a fact.
//
//   {"v":1,"on":true,"channels":["C024BE7LR"],"people":["U012AB3CD"]}
//   {"v":1,"on":true,"dms":false,"channels":[...],"people":[...]}   ("dms" is optional; absent means true)

export const SCOPE_FILE = 'scope.json'
// A file larger than this (in bytes) is not a scope file.
export const SCOPE_MAX_BYTES = 2048
export const SCOPE_MAX_ITEMS = 50

export type Scope = { isOn: boolean; dms: boolean; channels: ReadonlySet<string>; people: ReadonlySet<string> }

export const CHANNEL_ID = /^[CGD][A-Z0-9]{8,14}$/
export const PERSON_ID = /^[UW][A-Z0-9]{8,14}$/
// A channel the scope file may list: as CHANNEL_ID but never a DM (D...), which is not a pick. A call can still name a DM.
export const PICK_CHANNEL_ID = /^[CG][A-Z0-9]{8,14}$/

const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)

// A list of IDs as the app writes it: each of the shape, strictly ascending (so unique), at most SCOPE_MAX_ITEMS.
const idsOf = (value: unknown, shape: RegExp): string[] | undefined => {
  if (!Array.isArray(value) || value.length > SCOPE_MAX_ITEMS) {
    return undefined
  }
  const out: string[] = []
  for (const item of value) {
    const last = out[out.length - 1]
    if (typeof item !== 'string' || !shape.test(item) || (last !== undefined && last >= item)) {
      return undefined
    }
    out.push(item)
  }

  return out
}

// The scope a file's text holds. Undefined: there is no file (the filter is off).
// 'none': a file is there but is not a valid scope (too big, not JSON, an unknown key,
// a wrong version, a `dms` that is not a boolean, a bad ID, unsorted, duplicated or too long), so nothing is recorded.
export const scopeOf = (text: unknown): Scope | 'none' | undefined => {
  if (text === undefined || text === null) {
    return undefined
  }
  if (typeof text !== 'string' || new TextEncoder().encode(text).length > SCOPE_MAX_BYTES) {
    return 'none'
  }
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    return 'none'
  }
  if (!isRecord(parsed)) {
    return 'none'
  }
  const keys = Object.keys(parsed).sort()
  const joined = keys.join(',')
  if ((joined !== 'channels,on,people,v' && joined !== 'channels,dms,on,people,v') || parsed.v !== 1 || typeof parsed.on !== 'boolean') {
    return 'none'
  }
  if ('dms' in parsed && typeof parsed.dms !== 'boolean') {
    return 'none'
  }
  const channels = idsOf(parsed.channels, PICK_CHANNEL_ID)
  const people = idsOf(parsed.people, PERSON_ID)
  if (channels === undefined || people === undefined) {
    return 'none'
  }

  return { isOn: parsed.on, dms: parsed.dms !== false, channels: new Set(channels), people: new Set(people) }
}

// Where each tool of the connector (verified 2026-12-01) names a channel or a person:
//   channel_id (string): slack_read_channel, slack_read_thread, slack_get_reactions,
//     slack_add_reaction, slack_send_message, slack_send_message_draft,
//     slack_schedule_message, slack_list_channel_members, slack_complete_file_upload.
//     It may be a user ID (a DM), which then counts as a person.
//   user_id (string): slack_read_user_profile (no user_id means the user's own profile,
//     which names no one).
//   user_ids (array): slack_create_conversation.
//   filters (string): slack_search_public, slack_search_public_and_private. The
//     modifiers in:, from:, with: and creator: when they hold an ID, as <#C...>,
//     <@U...> (with an optional |label) or the bare ID. in:#name, in:@name,
//     from:name and negated (-in:) modifiers name no ID and match nothing.
//   Everything else names no channel or person: slack_search_channels,
//   slack_search_users, slack_search_emojis, slack_list_user_channels, the canvas, file
//   and list tools (their IDs are not channels), and authenticate. context_channel_id
//   of a search only boosts results, so it is not read.
const CHANNEL_ARG = new Set([
  'slack_read_channel',
  'slack_read_thread',
  'slack_get_reactions',
  'slack_add_reaction',
  'slack_send_message',
  'slack_send_message_draft',
  'slack_schedule_message',
  'slack_list_channel_members',
  'slack_complete_file_upload',
])
const SEARCH = new Set(['slack_search_public', 'slack_search_public_and_private'])
const FILTER_ID = /(?<![\w-])(?:in|from|with|creator):(?:<[#@]([A-Z0-9]+)(?:\|[^>]*)?>|([A-Z0-9]+)(?![\w]))/g

export type CallIds = { channels: string[]; people: string[] }

// The channel and person IDs a call names, nothing else of it.
export const idsOfCall = (tool: string, input: Record<string, unknown>): CallIds => {
  const found: CallIds = { channels: [], people: [] }
  if (mcpServerOf(tool) !== SLACK_SERVER) {
    return found
  }
  const name = tool.slice(`mcp__${SLACK_SERVER}__`.length)
  const add = (value: unknown) => {
    if (typeof value !== 'string') {
      return
    }
    if (CHANNEL_ID.test(value)) {
      found.channels.push(value)
    } else if (PERSON_ID.test(value)) {
      found.people.push(value)
    }
  }
  if (CHANNEL_ARG.has(name)) {
    add(input.channel_id)
  } else if (name === 'slack_read_user_profile') {
    add(input.user_id)
  } else if (name === 'slack_create_conversation') {
    if (Array.isArray(input.user_ids)) {
      input.user_ids.forEach(add)
    }
  } else if (SEARCH.has(name) && typeof input.filters === 'string') {
    for (const match of input.filters.matchAll(FILTER_ID)) {
      add(match[1] ?? match[2])
    }
  }

  return found
}

// Whether a call (or an auth step, kind 'auth') is recorded under the scope: with no
// file or the filter off, always; with an invalid file, never; with the filter on, an
// auth step always (it names nothing) and a call only when it names a listed channel
// or person. Empty lists record nothing.
export const isInScope = (scope: Scope | 'none' | undefined, tool: string, input: Record<string, unknown>, kind: 'call' | 'auth'): boolean => {
  if (scope === 'none') {
    return false
  }
  if (scope === undefined || !scope.isOn || kind === 'auth') {
    return true
  }
  const ids = idsOfCall(tool, input)

  return ids.channels.some(id => scope.channels.has(id)) || ids.people.some(id => scope.people.has(id))
}
