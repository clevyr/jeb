import { SLACK_SERVER } from './observe'
import { NAME_MAX } from './slack-dir'
import type { Directory } from './slack-dir'

// The Slack name reader (docs/design/connectors.md, section 3.18): while the desktop's "Load Slack
// names" setting is on, the names in the results of the three lookups Jeb itself makes (see
// slack-fetch.ts) are sealed for the app (see slack-dir.ts). Claude's own Slack lookups are never
// read for names. This module only reads what a finished call returned, and only the exact output
// grammar the connector was seen to give; anything else gives nothing. It is pure and nothing here
// uses `$`.

// The app's key, as the `slackLoad` signal in the flags file carries it (see harvestKeyOf).
export const KEY_MAX_BYTES = 512
// The key's session may not run longer than this (seconds) from now.
export const KEY_MAX_AHEAD_S = 900
export const SLACKDIR_PREFIX = 'slackdir:'
export const SLACKDIR_VERSION = 1
// A sealed record older than this (ms) is not kept.
export const SLACKDIR_TTL_MS = 600_000
// A sealed record is written at most this often (ms).
export const HARVEST_FLUSH_MS = 2000

export const RESULT_MAX_CHARS = 200_000
export const RESULT_MAX_RECORDS = 200
export const HELD_MAX = 1000
export const PLAIN_MAX_BYTES = 44 * 1024

const SERVER_PREFIX = `mcp__${SLACK_SERVER}__`

export type HarvestKind = 'channels' | 'people'
export type HarvestKey = { kid: string; pub: Uint8Array; until: number }
export type Pairs = { pairs: [string, string][]; more: boolean }

// What a tool gives, by the part after the server: the list of the user's channels, or a search of users or of channels.
const TOOLS: Record<string, { format: 'list' | 'users' | 'channels'; kind: HarvestKind }> = {
  slack_list_user_channels: { format: 'list', kind: 'channels' },
  slack_search_users: { format: 'users', kind: 'people' },
  slack_search_channels: { format: 'channels', kind: 'channels' },
}

export const HARVEST_TOOLS: readonly string[] = Object.freeze(Object.keys(TOOLS).map(name => SERVER_PREFIX + name))

const toolOf = (tool: string) => (tool.startsWith(SERVER_PREFIX) && Object.prototype.hasOwnProperty.call(TOOLS, tool.slice(SERVER_PREFIX.length)) ? TOOLS[tool.slice(SERVER_PREFIX.length)] : undefined)

// Whether a tool is one of the three, and what kind of name it gives.
export const harvestKindOf = (tool: string): HarvestKind | undefined => toolOf(tool)?.kind

const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)

const unb64 = (text: string): Uint8Array | undefined => {
  try {
    const bytes = Uint8Array.from(atob(text), ch => ch.charCodeAt(0))

    return btoa(String.fromCharCode(...bytes)) === text ? bytes : undefined
  } catch {
    return undefined
  }
}

// The app's key, read strictly (slack-fetch.ts hands it the signal's own fields): exactly {v:1, kid, pub, until}, `kid` 32 lowercase hex, `pub` a base64 uncompressed
// P-256 point (65 bytes, 0x04 first), `until` (unix seconds) still ahead and at most KEY_MAX_AHEAD_S away. Anything else
// (or no text) is no key, and nothing is loaded.
export const harvestKeyOf = (text: unknown, nowS: number): HarvestKey | undefined => {
  if (typeof text !== 'string' || new TextEncoder().encode(text).length > KEY_MAX_BYTES) {
    return undefined
  }
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    return undefined
  }
  if (!isRecord(parsed) || Object.keys(parsed).sort().join() !== 'kid,pub,until,v' || parsed.v !== 1) {
    return undefined
  }
  const { kid, pub, until } = parsed
  if (typeof kid !== 'string' || !/^[0-9a-f]{32}$/.test(kid) || typeof pub !== 'string') {
    return undefined
  }
  const point = unb64(pub)
  if (point === undefined || point.length !== 65 || point[0] !== 0x04) {
    return undefined
  }
  if (typeof until !== 'number' || !Number.isSafeInteger(until) || until <= nowS || until > nowS + KEY_MAX_AHEAD_S) {
    return undefined
  }

  return { kid, pub: point, until }
}

// ---- names ----

const CHANNEL_ID = /^[CG][A-Z0-9]{8,14}$/
const PERSON_ID = /^[UW][A-Z0-9]{8,14}$/
const ANY_ID = /^[A-Z][A-Z0-9]{8,14}$/
const TOKEN_SHAPE = /xox[a-z]-|xapp-/i
const STRIP = /[\p{Cc}\p{Cf}\p{Cs}\p{Co}\p{Cn}\p{Zl}\p{Zp}]/gu

// A name as the app keeps it: controls, format and bidi characters out, trimmed, cut to NAME_MAX characters. Undefined for an
// empty, ID-shaped or token-shaped name.
export const cleanName = (raw: string): string | undefined => {
  const name = Array.from(raw.replace(STRIP, '').trim()).slice(0, NAME_MAX).join('').trim()
  if (name === '' || ANY_ID.test(name) || TOKEN_SHAPE.test(name)) {
    return undefined
  }

  return name
}

// A whole result is refused (undefined) for anything out of the grammar.
const REFUSED = undefined

// The markdown a result holds: the bare text, or the JSON envelope's string (`result` for the list, `results` for the searches;
// only a string `pagination_info` may sit beside it).
const markdownOf = (format: 'list' | 'users' | 'channels', text: string): string | undefined => {
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    return text
  }
  if (!isRecord(parsed)) {
    return text
  }
  const key = format === 'list' ? 'result' : 'results'
  const body = parsed[key]
  if (typeof body !== 'string') {
    return REFUSED
  }
  for (const other of Object.keys(parsed)) {
    if (other !== key && !(other === 'pagination_info' && typeof parsed[other] === 'string')) {
      return REFUSED
    }
  }

  return body
}

type Block = { head: string; lines: string[] }

// The text's `### ` blocks (a `---` line closes one), and the lines before the first block.
const blocksOf = (markdown: string) => {
  const pre: string[] = []
  const blocks: Block[] = []
  let current: Block | undefined
  for (const line of markdown.split(/\r?\n/)) {
    if (line.startsWith('### ')) {
      current = { head: line.trimEnd(), lines: [] }
      blocks.push(current)
    } else if (line.trim() === '---') {
      current = undefined
    } else if (current !== undefined) {
      current.lines.push(line)
    } else {
      pre.push(line)
    }
  }

  return { pre, blocks }
}

// The values of the lines that start with a label, in order.
const valuesOf = (lines: string[], label: string) =>
  lines.flatMap(line => (line.startsWith(label) ? [line.slice(label.length).trim()] : []))

// Whether a line holds an ID-shaped token of the kind other than `id`.
const hasStray = (lines: string[], kind: RegExp, id: string) => {
  const token = new RegExp(`(?<![A-Za-z0-9])${kind.source.slice(1, -1)}(?![A-Za-z0-9])`, 'g')

  return lines.some(line => (line.match(token) ?? []).some(found => found !== id))
}

const LIST_FREE = ['- **Topic:**', '- **Purpose:**']
const LIST_TYPES = new Set(['Public Channel', 'Private Channel'])
const SEARCH_TYPES = new Set(['public_channel', 'private_channel'])

// The connector's answer to a search that found nothing: `# Search Results for: …`, then `No results found.`, no blocks. It is a
// normal, empty result (not an error and not unreadable).
const isEmptyResult = (first: string | undefined, pre: string[], blocks: Block[]) =>
  blocks.length === 0 && first !== undefined && first.startsWith('# Search Results for:') && pre.some(line => line.trim() === 'No results found.')

// How many `### ` blocks a result has (0 for a result out of the grammar): a list page that has some and gives no names is
// not one Jeb can read.
export const blockCountOf = (tool: string, text: unknown): number => {
  const spec = toolOf(tool)
  if (spec === undefined || typeof text !== 'string' || text.length > RESULT_MAX_CHARS) {
    return 0
  }
  const markdown = markdownOf(spec.format, text)

  return markdown === undefined ? 0 : blocksOf(markdown).blocks.length
}

// The (id, name) pairs of one result of a harvest tool, or undefined for anything that is not exactly the grammar (an unknown
// format, a block with no ID or two, a stray ID, text that is too long, `names_only`, `ids_only`, `concise`, a result the host saved to
// a file). `more` is true when the result says there is more or it was cut to RESULT_MAX_RECORDS. Names are without a leading `#`.
export const namesOf = (tool: string, text: unknown): Pairs | undefined => {
  const spec = toolOf(tool)
  if (spec === undefined || typeof text !== 'string' || text.length > RESULT_MAX_CHARS) {
    return REFUSED
  }
  const markdown = markdownOf(spec.format, text)
  if (markdown === undefined || markdown.length > RESULT_MAX_CHARS) {
    return REFUSED
  }
  const { pre, blocks } = blocksOf(markdown)
  const first = pre.find(line => line.trim() !== '')
  const pairs: [string, string][] = []
  let more = /^Pagination: More results/m.test(markdown)

  if (spec.format === 'list') {
    if (first === undefined || !/^## My Channels( |$)/.test(first)) {
      return REFUSED
    }
    more = more || /more results available/i.test(first)
    for (const block of blocks) {
      const types = valuesOf(block.lines, '- **Type:**')
      if (types.length >= 2) {
        return REFUSED
      }
      if (types.length === 0 || !LIST_TYPES.has(types[0] as string)) {
        continue
      }
      const ids = valuesOf(block.lines, '- **ID:**')
      const named = /^### #(.+)$/.exec(block.head)
      const id = ids[0]
      if (ids.length !== 1 || id === undefined || !CHANNEL_ID.test(id) || named === null) {
        return REFUSED
      }
      const rest = block.lines.filter(line => !LIST_FREE.some(label => line.startsWith(label)))
      if (hasStray([block.head, ...rest], /^[CGD][A-Z0-9]{8,14}$/, id)) {
        return REFUSED
      }
      const name = cleanName(named[1] as string)
      if (name !== undefined && !name.startsWith('mpdm-')) {
        pairs.push([id, name])
      }
    }
  } else if (spec.format === 'users') {
    if (isEmptyResult(first, pre, blocks)) {
      return { pairs: [], more }
    }
    if (first === undefined || !pre.some(line => /^## Users \(\d+ results?\)$/.test(line.trim()))) {
      return REFUSED
    }
    for (const block of blocks) {
      if (!/^### Result \d+ of \d+$/.test(block.head)) {
        return REFUSED
      }
      const names = valuesOf(block.lines, 'Name:')
      const ids = valuesOf(block.lines, 'User ID:')
      const id = ids[0]
      if (names.length !== 1 || ids.length !== 1 || id === undefined || !ANY_ID.test(id)) {
        return REFUSED
      }
      // Slackbot, and any ID that is not a person's (a U or W ID), is no one to pick: the block is left out.
      if (id === 'USLACKBOT' || !PERSON_ID.test(id)) {
        continue
      }
      if (hasStray(block.lines.filter(line => line.startsWith('User ID:') || line.startsWith('Permalink:')), /^[UW][A-Z0-9]{8,14}$/, id)) {
        return REFUSED
      }
      const name = cleanName(names[0] as string)
      if (name !== undefined) {
        pairs.push([id, name])
      }
    }
  } else {
    if (isEmptyResult(first, pre, blocks)) {
      return { pairs: [], more }
    }
    if (first === undefined || !pre.some(line => /^## Channels \(\d+ results?\)$/.test(line.trim()))) {
      return REFUSED
    }
    for (const block of blocks) {
      if (!/^### Result \d+ of \d+$/.test(block.head)) {
        return REFUSED
      }
      const types = valuesOf(block.lines, 'Channel Type:')
      if (types.length >= 2) {
        return REFUSED
      }
      if (types.length === 0 || !SEARCH_TYPES.has(types[0] as string)) {
        continue
      }
      const names = valuesOf(block.lines, 'Name:')
      const links = block.lines.filter(line => line.startsWith('Permalink:'))
      const found = links.length === 1 ? [...(links[0] as string).matchAll(/\/archives\/([A-Z0-9]+)\)/g)] : []
      const id = found.length === 1 ? (found[0] as RegExpMatchArray)[1] : undefined
      if (names.length !== 1 || !(names[0] as string).startsWith('#') || id === undefined || !CHANNEL_ID.test(id)) {
        return REFUSED
      }
      if (hasStray(links, /^[CGD][A-Z0-9]{8,14}$/, id)) {
        return REFUSED
      }
      const name = cleanName((names[0] as string).slice(1))
      if (name !== undefined && !name.startsWith('mpdm-')) {
        pairs.push([id, name])
      }
    }
  }
  if (pairs.length > RESULT_MAX_RECORDS) {
    return { pairs: pairs.slice(0, RESULT_MAX_RECORDS), more: true }
  }

  return { pairs, more }
}

// ---- what a session holds ----

// Insertion order is age: an ID seen again moves to the end.
export type Held = { entries: Map<string, { kind: HarvestKind; name: string }>; more: boolean }

export const freshHeld = (): Held => ({ entries: new Map(), more: false })

// What is sealed for the app.
export const directoryOf = (held: Held): Directory => {
  const pick = (kind: HarvestKind): [string, string][] => [...held.entries].flatMap(([id, e]) => (e.kind === kind ? [[id, e.name] as [string, string]] : []))

  return { channels: pick('channels'), people: pick('people'), more: held.more }
}

// The size (bytes) of the plaintext sealDirectory makes of a directory.
export const plainBytes = (dir: Directory) => new TextEncoder().encode(JSON.stringify({ v: 1, channels: dir.channels, people: dir.people, more: dir.more })).length

// The held names with a result's added: the last name for an ID wins. The oldest go first when there are more than HELD_MAX
// or the plaintext would pass PLAIN_MAX_BYTES, and `more` is set when anything went.
export const mergeHarvest = (held: Held, kind: HarvestKind, pairs: readonly [string, string][], more = false): Held => {
  const entries = new Map(held.entries)
  for (const [id, name] of pairs) {
    entries.delete(id)
    entries.set(id, { kind, name })
  }
  const next: Held = { entries, more: held.more || more }
  while (entries.size > HELD_MAX || (entries.size > 0 && plainBytes(directoryOf(next)) > PLAIN_MAX_BYTES)) {
    entries.delete(entries.keys().next().value as string)
    next.more = true
  }

  return next
}

// ---- the sealed records ----

export const slackdirKey = (token: string) => `${SLACKDIR_PREFIX}${token}`

// The token of a store key, if it is a sealed record's.
export const slackdirTokenOfKey = (key: string) => (key.startsWith(SLACKDIR_PREFIX) ? key.slice(SLACKDIR_PREFIX.length) : undefined)

export type SlackdirRecord = { v: 1; kid: string; at: number; epk: string; iv: string; ct: string }

export const slackdirRecord = (kid: string, atS: number, sealed: { epk: string; iv: string; ct: string }): SlackdirRecord => ({
  v: SLACKDIR_VERSION,
  kid,
  at: Math.floor(atS),
  epk: sealed.epk,
  iv: sealed.iv,
  ct: sealed.ct,
})

// The time (ms) of a stored record, if it reads as one.
export const slackdirAtOf = (value: unknown): number | undefined => {
  if (!isRecord(value) || Object.keys(value).sort().join() !== 'at,ct,epk,iv,kid,v' || value.v !== SLACKDIR_VERSION) {
    return undefined
  }
  const { at, kid, epk, iv, ct } = value
  if (typeof at !== 'number' || !Number.isSafeInteger(at) || at < 0 || typeof kid !== 'string' || ![epk, iv, ct].every(part => typeof part === 'string')) {
    return undefined
  }

  return at * 1000
}

// The other sessions' sealed records to take out: one that does not read as a record or is older than SLACKDIR_TTL_MS. `self` is never among them.
export const slackdirPrune = (records: readonly { token: string; at: number | undefined }[], self: string, nowMs: number): string[] =>
  records.filter(({ token, at }) => token !== self && (at === undefined || at < nowMs - SLACKDIR_TTL_MS)).map(({ token }) => token)
