import { FLAGS_MAX_BYTES } from './flags'
import { SLACK_SERVER } from './observe'
import { harvestKeyOf, PLAIN_MAX_BYTES } from './slack-harvest'

// What the plugin needs to look Slack names up itself while the desktop's "Load Slack names" setting is on
// (docs/design/connectors.md, section 3.18): the app's load signal as it sits in the flags file, the
// argument objects of the three read-only lookups, the paging cursor of a result, the text of a result,
// what a failed call is called, the v2 plaintext that is sealed for the app, and which of several open
// sessions fetches. Jeb only reads: the three tools are on the allowlist in slack-read.ts, and the
// arguments here are the only literal ones ever sent. This module is pure and nothing here uses `$`.

// The flags file is looked at no more often than this while Claude works (ms).
export const CHECK_GAP_MS = 2000
// A list is followed this many pages at most (200 channels a page).
export const PAGE_MAX = 5
// At most this many list loads, and this many single searches, in any WINDOW_MS (a rolling window).
export const LIST_MAX = 3
export const SEARCH_MAX = 40
export const WINDOW_MS = 600_000
// A single search starts at least this long after the last one ended (ms).
export const SEARCH_GAP_MS = 2000
// A call that has not answered after this long (ms) is taken as lost.
export const HUNG_MS = 60_000
// A sealed record of another session with the same key, newer than this (ms), is that session's claim.
export const CLAIM_MS = 90_000
// The sealed record that says the plugin answered is written again at least this often (ms).
export const ACK_MS = 60_000
// Names held for the app that it has not taken are let go this long (ms) after the request finished.
export const EMPTY_AFTER_MS = 120_000
// Claude Code connects its connectors a little after a session starts, and a call made before then throws. So no lookup is made
// until STARTUP_MS after the session started; a call that throws within WARMUP_MS of the start is "not ready yet", not "not
// connected", and is made again (at a check moment at least WARMUP_GAP_MS after the throw) until WARMUP_TRIES calls have thrown.
export const STARTUP_MS = 5_000
export const WARMUP_MS = 120_000
export const WARMUP_TRIES = 3
export const WARMUP_GAP_MS = 10_000
export const Q_MAX = 64
export const WORDS_MAX = 3
export const WORD_MAX = 32
export const CURSOR_MAX = 256
// The v2 plaintext holds at most FOUND_MAX found names, and is cut to PLAIN_MAX_BYTES (the found names first, then the newest channels).
export const FOUND_MAX = 20

export type Load = { kid: string; pub: Uint8Array; until: number; lr: number; seq: number; k: SearchKind | ''; q: string; w: 0 | 1 }
export type SearchKind = 'users' | 'channels'
export type LookupKind = 'list' | 'users' | 'channels'

const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)
const isCount = (value: unknown): value is number => typeof value === 'number' && Number.isSafeInteger(value) && value >= 0

// The app's load signal: the `slackLoad` object of the flags file, read strictly: exactly {k, kid, lr, pub, q, seq, until, v, w},
// `v` 1, `k` '', 'users' or 'channels', `lr` and `seq` safe integers from 0, `w` 0 or 1, `q` a string of at most Q_MAX characters,
// and `kid`, `pub` and `until` as the app's key has them (see harvestKeyOf: a P-256 point, `until` still ahead and at most 15
// minutes away). Anything else, or a file over the flags file's size, is no signal. An old `slackCollect` is not read.
export const loadOf = (text: unknown, nowS: number): Load | undefined => {
  if (typeof text !== 'string' || new TextEncoder().encode(text).length > FLAGS_MAX_BYTES) {
    return undefined
  }
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    return undefined
  }
  const raw = isRecord(parsed) ? parsed.slackLoad : undefined
  if (!isRecord(raw) || Object.keys(raw).sort().join() !== 'k,kid,lr,pub,q,seq,until,v,w' || raw.v !== 1) {
    return undefined
  }
  const { k, kid, lr, pub, q, seq, until, w } = raw
  if ((k !== '' && k !== 'users' && k !== 'channels') || (w !== 0 && w !== 1) || !isCount(lr) || !isCount(seq)) {
    return undefined
  }
  if (typeof q !== 'string' || Array.from(q).length > Q_MAX) {
    return undefined
  }
  const key = harvestKeyOf(JSON.stringify({ v: 1, kid, pub, until }), nowS)

  return key === undefined ? undefined : { kid: key.kid, pub: key.pub, until: key.until, lr, seq, k, q, w }
}

// The search words of what was typed: up to WORDS_MAX words, quotes, controls and bidi characters out, a leading `-` (the
// search's "leave this out") off each, each cut to WORD_MAX characters. Fewer than 3 characters in all searches nothing.
const WORD_STRIP = /["\p{Cc}\p{Cf}\p{Cs}\p{Co}\p{Cn}\p{Zl}\p{Zp}]/gu

export const keywordsOf = (q: unknown): string[] => {
  if (typeof q !== 'string') {
    return []
  }
  const words = q
    .split(/\s+/u)
    .map(word => Array.from(word.replace(WORD_STRIP, '').replace(/^-+/, '')).slice(0, WORD_MAX).join(''))
    .filter(word => word !== '')
    .slice(0, WORDS_MAX)

  return Array.from(words.join('')).length >= 3 ? words : []
}

// The tool each lookup calls (the part after the server), and its full name as the harvest knows it.
export const LOOKUP_TOOL: Readonly<Record<LookupKind, string>> = Object.freeze({
  list: 'slack_list_user_channels',
  users: 'slack_search_users',
  channels: 'slack_search_channels',
})

export const lookupName = (kind: LookupKind) => `mcp__${SLACK_SERVER}__${LOOKUP_TOOL[kind]}`

const CURSOR = /^[A-Za-z0-9+/=_-]{1,256}$/
const TYPES = 'public_channel,private_channel'

// The one argument object each lookup is sent with (the only literal ones): the list of the person's channels (public and
// private, not archived, 200 a page, and a cursor for a later page) and a search of users or of channels by up to three
// words. Undefined for a cursor or words out of shape.
export const argsFor = (kind: LookupKind, input: { cursor?: unknown; keywords?: unknown } = {}): Record<string, unknown> | undefined => {
  if (kind === 'list') {
    if (input.cursor === undefined) {
      return { types: TYPES, exclude_archived: true, limit: 200, format: 'full' }
    }
    if (typeof input.cursor !== 'string' || !CURSOR.test(input.cursor)) {
      return undefined
    }

    return { types: TYPES, exclude_archived: true, limit: 200, format: 'full', cursor: input.cursor }
  }
  const words = input.keywords
  if (!Array.isArray(words) || words.length < 1 || words.length > WORDS_MAX || !words.every(word => typeof word === 'string' && word !== '' && Array.from(word).length <= WORD_MAX && word === word.replace(WORD_STRIP, '') && !/\s/u.test(word))) {
    return undefined
  }
  const base = { keywords: [...(words as string[])], natural_language_query: '', limit: 20, response_format: 'detailed' }

  return kind === 'users' ? base : { ...base, channel_types: TYPES }
}

const PAGINATION = /^Pagination: More results available\. Use cursor: "([A-Za-z0-9+/=_-]{1,256})"[ \t]*$/gm

const cursorIn = (markdown: string) => {
  const found = [...markdown.matchAll(PAGINATION)]

  return found.length === 1 ? (found[0] as RegExpMatchArray)[1] : undefined
}

// The cursor of the next page of a list result: from the markdown's `Pagination: More results available. Use cursor: "…"`
// line, or from the same line in a JSON envelope's `result` (or its string `pagination_info`). Exactly one such line, in the
// cursor's charset and length, or nothing: no cursor means the end, or a form not seen.
export const cursorOf = (text: unknown): string | undefined => {
  if (typeof text !== 'string') {
    return undefined
  }
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    return cursorIn(text)
  }
  if (!isRecord(parsed)) {
    return cursorIn(text)
  }
  const body = parsed.result
  if (typeof body === 'string' && cursorIn(body) !== undefined) {
    return cursorIn(body)
  }

  return typeof parsed.pagination_info === 'string' ? cursorIn(parsed.pagination_info) : undefined
}

// The text of a connector's result: its text blocks joined by a newline. Undefined for an error, for no content, or for a
// block that is not text.
export const textOfMcp = (result: unknown): string | undefined => {
  if (!isRecord(result) || result.isError === true || !Array.isArray(result.content) || result.content.length === 0) {
    return undefined
  }
  const texts: string[] = []
  for (const block of result.content as unknown[]) {
    if (!isRecord(block) || block.type !== 'text' || typeof block.text !== 'string') {
      return undefined
    }
    texts.push(block.text)
  }

  return texts.join('\n')
}

// Whether this session does the fetching for `kid`: unless another session's sealed record carries the same key, is newer
// than CLAIM_MS and is under a token that sorts lower. Its own record never counts.
export const isClaimer = (records: readonly { token: string; kid: unknown; atMs: number | undefined }[], self: string, kid: string, nowMs: number) =>
  !records.some(rec => rec.token !== self && rec.token < self && rec.kid === kid && rec.atMs !== undefined && Math.abs(nowMs - rec.atMs) <= CLAIM_MS)

// Whether the flags file is due a look: not while one is under way, and not within CHECK_GAP_MS of the last.
export const isCheckDue = (nowMs: number, flagsAt: number, isChecking: boolean) => !isChecking && nowMs - flagsAt >= CHECK_GAP_MS

// Whether the session has run long enough for its connectors to be up, so a lookup may be made: STARTUP_MS after it started.
export const isStartupDue = (nowMs: number, startedAtMs: number) => nowMs - startedAtMs >= STARTUP_MS

// Whether a call that threw is "not ready yet": it is within WARMUP_MS of the session's start, and fewer than WARMUP_TRIES calls of
// its request have thrown (`throws` counts this one). If so it is made again, with no error told; if not, it is `auth`.
export const isWarmupRetry = (nowMs: number, startedAtMs: number, throws: number) => throws < WARMUP_TRIES && nowMs - startedAtMs < WARMUP_MS

// Whether a call that threw at `threwAtMs` may be made again now: at least WARMUP_GAP_MS later.
export const isRetryDue = (nowMs: number, threwAtMs: number) => nowMs - threwAtMs >= WARMUP_GAP_MS

// ---- what a failed call is called, and what is sealed for the app ----

// What the app is told of a failure: an enum, never the connector's own words.
export type Failure = 'auth' | 'busy' | 'hung' | 'unreadable'

const RATE_LIMITED = /rate.?limit|ratelimited|too many|429/i
const AUTH_FAILED = /auth|unauthori[sz]ed|not connected|reconnect|sign.?in|token/i

// What a call that gave no text is called: a throw is `auth` (not connected); an error result whose text says rate limit is
// `busy`, one that says auth is `auth`, any other is `busy`; an answer that is not an error and has no text is `unreadable`.
// (A call lost for HUNG_MS is `hung`, judged by the clock, not here.) Only the enum is kept; the error text is not.
export const failureOf = (outcome: { thrown: true } | { result: unknown }): Failure => {
  if ('thrown' in outcome) {
    return 'auth'
  }
  const result = outcome.result
  if (!isRecord(result) || result.isError !== true) {
    return 'unreadable'
  }
  const text = Array.isArray(result.content)
    ? (result.content as unknown[]).map(block => (isRecord(block) && typeof block.text === 'string' ? block.text : '')).join('\n')
    : ''

  return RATE_LIMITED.test(text) ? 'busy' : AUTH_FAILED.test(text) ? 'auth' : 'busy'
}

export type Pair = [string, string]
// What Jeb holds for the app, as sealed (see payloadOf): the list load `lr` (`lp` its phase, `pg` the pages read, `more` for a
// list cut short, `chan` its channels), the search `sq` of kind `sk` (`sp` its phase, `found`), and the failure each ended in.
export type LoadState = {
  lr: number
  lp: '' | 'reading' | 'done' | 'error'
  pg: number
  more: boolean
  chan: Pair[]
  lerr: Failure | ''
  sq: number
  sk: SearchKind | ''
  sp: '' | 'searching' | 'done' | 'error'
  found: Pair[]
  serr: Failure | ''
}

export const freshLoadState = (): LoadState => ({ lr: 0, lp: '', pg: 0, more: false, chan: [], lerr: '', sq: 0, sk: '', sp: '', found: [], serr: '' })

const bytesOf = (text: string) => new TextEncoder().encode(text).length

// The v2 plaintext, exact: {"v":2,"lr":N,["lp","pg","more","chan",] "sq":N,["sk","sp","found",] ["err"]}. The list's keys are
// there while a list load is held (`lr` above 0), the search's while a search is (`sq` above 0), `err` while a phase is `error`.
// Nothing held is the ack, {"v":2,"lr":0,"sq":0}. Over PLAIN_MAX_BYTES the oldest channels go first (the found names stay)
// and `more` is set.
export const payloadOf = (state: LoadState): string => {
  const found = state.found.slice(0, FOUND_MAX)
  const err = state.sp === 'error' ? state.serr : state.lp === 'error' ? state.lerr : ''
  const build = (chan: Pair[], more: boolean) => {
    const out: Record<string, unknown> = { v: 2, lr: state.lr }
    if (state.lr > 0) {
      Object.assign(out, { lp: state.lp, pg: state.pg, more, chan })
    }
    out.sq = state.sq
    if (state.sq > 0) {
      Object.assign(out, { sk: state.sk, sp: state.sp, found })
    }
    if (err !== '') {
      out.err = err
    }

    return JSON.stringify(out)
  }
  const whole = build(state.chan, state.more)
  if (state.lr === 0 || bytesOf(whole) <= PLAIN_MAX_BYTES) {
    return whole
  }
  let room = PLAIN_MAX_BYTES - bytesOf(build([], true))
  let kept = state.chan.length
  while (kept > 0) {
    const cost = bytesOf(JSON.stringify(state.chan[kept - 1])) + (kept < state.chan.length ? 1 : 0)
    if (cost > room) {
      break
    }
    room -= cost
    kept -= 1
  }

  return build(state.chan.slice(kept), true)
}

// The times (ms) within WINDOW_MS before now.
export const recentOf = (times: readonly number[], nowMs: number) => times.filter(at => nowMs - at < WINDOW_MS)

// Whether the flags file is due a poll on a tick: this session fetches, the picker window is open (`w` 1), no lookup is out
// and a look is due (see isCheckDue). Otherwise a tick asks nothing of the host.
export const isPollDue = (state: { kid: string; isClaimer: boolean; w: number; inFlightAt: number }, nowMs: number, flagsAt: number, isChecking: boolean) =>
  state.kid !== '' && state.isClaimer && state.w === 1 && state.inFlightAt === 0 && isCheckDue(nowMs, flagsAt, isChecking)
