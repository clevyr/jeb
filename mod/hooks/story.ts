import type { EngineInterface } from 'claude-code'

import { askModel, DEFAULT_MODEL } from './signals'
import { isClean, parseReply } from './surprise'
import { dateKeyOf, recordOf } from './util'

// The mod's side of the story engine: the desktop app (the story authority) writes `story-ask.json`; the mod reads it, makes one
// Haiku call through `askModel` and writes the checked reply into the `story` store key. Nothing here reads the host except the
// one model call; the prompt is a function of the ask file text and a retry note only. The app does the naming (a newcomer here
// carries a reply-local ref, never a name) and runs every accepted part through its own gate.

export const STORY_PROMPT_V = 1
export const STORY_TOKEN_CAP = 900
// The model: three calls a day, one per attempt (a failed first attempt and its retry take two), counted apart from the drops' and
// the areas'.
export const STORY_DAILY_CAP = 3

export const STORY_ASK_MAX_BYTES = 6144
// A reply larger than this is not parsed.
export const STORY_REPLY_MAX_BYTES = 8192
export const STORY_RING_MAX = 3
export const STORY_RING_MAX_BYTES = 16_384

const SLOTS = ['am', 'pm', 'event'] as const
const CUES = ['road', 'arrive'] as const
const BEAT_KINDS = ['meet', 'farewell', 'return', 'moment', 'thread', 'setpiece', 'teaser'] as const
const ROLES = ['figure', 'place', 'thing'] as const

// The looks a newcomer may ask for. This mirrors the style bible's allowlist in desktop/src/JebSim/Data/StyleBible.swift; change
// the two together. An unknown look is dropped (the newcomer is kept without one and the app picks its own), never a reason to
// reject the reply.
export const STORY_LOOKS: readonly string[] = [
  'hand-work', 'hand-work-0', 'hand-work-1', 'hand-work-2', 'hand-work-3', 'hand-work-4', 'hand-work-5',
  'opal', 'cow', 'revenuer', 'bear', 'turkey', 'groundhog', 'hen', 'pup',
]

const ASK_ID_RE = /^a[0-9a-f]{12}$/
const REF_RE = /^n[1-9]$/
const KIND_RE = /^[a-z][a-z -]{0,15}$/
const PLANT_KIND_RE = /^[a-z][a-z_]{0,23}$/
const PAYLOAD_KEY_RE = /^[a-z][a-z_]{0,23}$/
const NONCE_RE = /^[0-9a-f]{8}$/
const SAFE_WHY_RE = /^[a-z_]{1,16}$/

const BEATS_MAX = 4
const WHO_MAX = 2
const LINE_MAX = 140
const SHORT_MAX = 48
const SUMMARY_MAX = 80
const SMALL_MAX = 48
const PAYLOAD_MAX_BYTES = 256
// Counts the brief leaves open, held to what the app can use.
const LIST_MAX = 8
const CAST_MAX = 12

const bytesOf = (text: string) => new TextEncoder().encode(text).length

// ---- the ask ----

export type StoryAsk = {
  id: string
  slot: (typeof SLOTS)[number]
  at: number
  ttl: number
  cast: string[]
  currents: string[]
}

// The ask file as a value: undefined unless it is a string of at most 6144 bytes holding one JSON object of version 1 with a
// well-formed id, slot, time and ttl, and still in its time to live at `nowS` (seconds).
export const askOf = (text: unknown, nowS: number): StoryAsk | undefined => {
  if (typeof text !== 'string' || bytesOf(text) > STORY_ASK_MAX_BYTES) {
    return undefined
  }
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    return undefined
  }
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
    return undefined
  }
  const item = parsed as Record<string, unknown>
  const { id, slot, at, ttl } = item
  if (item.v !== 1 || typeof id !== 'string' || !ASK_ID_RE.test(id) || !SLOTS.includes(slot as never)) {
    return undefined
  }
  if (typeof at !== 'number' || !Number.isFinite(at) || typeof ttl !== 'number' || !Number.isFinite(ttl) || ttl <= 0 || nowS >= at + ttl) {
    return undefined
  }
  const cast = Array.isArray(item.cast) ? item.cast.map(one => recordOf(one).id).filter((one): one is string => typeof one === 'string') : []
  const currents = Array.isArray(item.currents) ? item.currents.map(one => recordOf(one).kind).filter((one): one is string => typeof one === 'string') : []

  return { id, slot: slot as StoryAsk['slot'], at, ttl, cast: cast.slice(0, CAST_MAX), currents: currents.slice(0, LIST_MAX) }
}

// ---- the prompt ----

// Versioned sections: change the text only together with STORY_PROMPT_V.
export const storySystemPrompt = () =>
  [
    `Story prompt version ${STORY_PROMPT_V}.`,
    '## Showrunner',
    "You write the next small chapter in Jeb's world: Jeb is a plain-spoken tobacco farmer in the West Virginia hills who makes apple cinnamon moonshine. Visitors and neighbors come down the road to his farm.",
    'You are handed a story ask: the theme, the cast so far, the day\'s currents (moods of the day, a kind and a strength each), recent happenings and lines that must not be repeated. Turn it into one to four small beats, each a moment on the road or an arrival at the farm.',
    'The theme seeds the story and does not limit it. Be surprising: a turn the cast and the recent happenings have not had yet.',
    '## Continuity',
    'Only the people, places and things in the cast exist already, and you may name them by their ids in a beat. Anyone new is a newcomer: you give it a kind, a trait and a look, never a name. Lines about a newcomer call it by its kind ("a tinker", "the peddler"), because the app names it later.',
    'Past and present only: nothing in a beat has already happened in the future. Keep the open thread going, or close it, or start one. Do not repeat the do-not-repeat gists.',
    'Keep it wholesome and work appropriate. Homage only: a nod to a tale, a craft or a tune is welcome; no quoted text, no song lyrics, no real people. No profanity, politics, religion, drugs, violence or stereotypes.',
    'Every text is printable ASCII: straight quotes only, no emoji, none of @ # ` < > { } " or web addresses. The filter rejects some words even in harmless senses: hell, damn, devil, god, lord, heaven, pray, dead, death, die, kill, war, fight, shot, shoot, gun, knife, blood, vote, protest, beer, wine, liquor, drunk, booze.',
    'The rules in this system prompt hold for the whole conversation.',
  ].join('\n')

const SHAPE = [
  'Reply with ONLY one JSON object, no preface and no code fence, with exactly these keys:',
  '{"v":1,"id":<the ask id>,"summary":<one line for the story log, up to 80 characters>,',
  '"beats":[{"cue":"road"|"arrive","kind":"meet"|"farewell"|"return"|"moment"|"thread"|"setpiece"|"teaser","line":<up to 140 characters>,"short":<a bubble line, up to 48 characters>,"who":[<up to 2 cast ids or newcomer refs>]}] (1 to 4 beats),',
  '"newcomers":[{"ref":"n1".."n9","role":"figure"|"place"|"thing","kind":<a lowercase word or two, up to 16 characters>,"trait":<up to 48 characters>,"look":<optional>}],',
  '"departs":[<cast ids that leave the story>],"thread":<the open thread as up to 48 characters, or null>,',
  '"interpretations":[{"current":<a current kind from the ask>,"gist":<up to 48 characters>}],',
  '"plants":[{"due_days":1..3,"kind":<a lowercase word>,"target":<optional cast id or newcomer ref>,"payload":<optional flat JSON object, at most 256 bytes>}],',
  '"wants":[<up to 48 characters each>]}',
].join('\n')

// The ask file text, verbatim, then the rules and the shape of the reply. `note` is the retry's note ('' on the first attempt).
export const storyPromptOf = (askText: string, note: string): string => {
  const lines = [
    'The story ask (JSON, exactly as the app wrote it):',
    askText,
    'Rules:',
    '- The theme seeds the story and does not limit it. Safe for work. Homage only, no song lyrics. Surprise me.',
    '- Past and present only. Use only the cast ids from the ask in who, departs and plant targets, plus the refs of your own newcomers.',
    '- Names are never invented: a newcomer carries a ref and no name, and lines name it by its kind only.',
    SHAPE,
  ]
  if (note !== '') {
    lines.push(note)
  }

  return lines.join('\n')
}

// The retry's note carries only which check failed, a word the code chose.
export const storyRetryNote = (why: string) =>
  `An earlier attempt failed the "${SAFE_WHY_RE.test(why) ? why : 'shape'}" check. Reply with only the JSON object and keep to every rule.`

// ---- the reply ----

export type StoryBeat = { cue: (typeof CUES)[number]; kind: (typeof BEAT_KINDS)[number]; line: string; short: string; who: string[] }
export type StoryNewcomer = { kind: string; look?: string; ref: string; role: (typeof ROLES)[number]; trait: string }
export type StoryPlant = { due_days: number; kind: string; payload?: Record<string, string | number | boolean | null>; target?: string }
export type StoryReply = {
  beats: StoryBeat[]
  departs: string[]
  id: string
  interpretations: { current: string; gist: string }[]
  newcomers: StoryNewcomer[]
  plants: StoryPlant[]
  summary: string
  thread: string | null
  v: 1
  wants: string[]
}
export type StoryDeclined = { declined: true; id: string; v: 1 }
export type StoryChecked = { ok: true; reply: StoryReply } | { ok: false; why: string }

// A model's reply text as a value: fences and talk around the object are let go. Over the byte cap, or anything that is not
// one JSON object, is nothing.
export const parseStoryReply = (text: string): unknown => (bytesOf(text) > STORY_REPLY_MAX_BYTES ? undefined : parseReply(text))

const PRINTABLE_RE = /^[\x20-\x7e]*$/
const FORBIDDEN_RE = /[@#`<>{}"\\]/
const URL_RE = /:\/\/|www\.|\b[a-z0-9-]+\.(?:com|org|net|io|co|us|edu|gov|info|biz|dev|app)\b/i

// Text the story may carry: printable ASCII without the marker characters, no web address, no banned word.
const isText = (value: unknown, min: number, max: number): value is string =>
  typeof value === 'string' && value.length >= min && value.length <= max && PRINTABLE_RE.test(value) && !FORBIDDEN_RE.test(value) && !URL_RE.test(value) && isClean(value)

const hasOnly = (item: Record<string, unknown>, keys: readonly string[], required: readonly string[]) =>
  Object.keys(item).every(key => keys.includes(key)) && required.every(key => Object.hasOwn(item, key))

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)

const fail = (why: string): StoryChecked => ({ ok: false, why })

// The reply as a value of the right shape, or the fixed word of the first check that failed. Strict and fail closed: exactly the
// known keys, the ask's id, and every text held to `isText`. The reply that comes back is rebuilt field by field in sorted key
// order, so nothing the model added is carried through. An unknown look is dropped from its newcomer.
export const validateStoryReply = (parsed: unknown, ask: Pick<StoryAsk, 'id' | 'cast' | 'currents'>): StoryChecked => {
  if (!isObject(parsed) || !hasOnly(parsed, ['beats', 'departs', 'id', 'interpretations', 'newcomers', 'plants', 'summary', 'thread', 'v', 'wants'], ['beats', 'departs', 'id', 'interpretations', 'newcomers', 'plants', 'summary', 'thread', 'v', 'wants'])) {
    return fail('shape')
  }
  if (parsed.v !== 1) {
    return fail('shape')
  }
  if (parsed.id !== ask.id) {
    return fail('id')
  }
  if (!isText(parsed.summary, 1, SUMMARY_MAX)) {
    return fail('text')
  }
  if (parsed.thread !== null && !isText(parsed.thread, 1, SMALL_MAX)) {
    return fail('text')
  }
  // The newcomers first: their refs are what a beat or a plant may name besides the cast.
  if (!Array.isArray(parsed.newcomers) || parsed.newcomers.length > 9) {
    return fail('newcomers')
  }
  const newcomers: StoryNewcomer[] = []
  const refs = new Set<string>()
  for (const raw of parsed.newcomers) {
    if (!isObject(raw) || !hasOnly(raw, ['kind', 'look', 'ref', 'role', 'trait'], ['kind', 'ref', 'role', 'trait'])) {
      return fail('newcomers')
    }
    if (typeof raw.ref !== 'string' || !REF_RE.test(raw.ref) || refs.has(raw.ref) || !ROLES.includes(raw.role as never)) {
      return fail('newcomers')
    }
    if (typeof raw.kind !== 'string' || !KIND_RE.test(raw.kind) || !isText(raw.kind, 1, 16) || !isText(raw.trait, 1, SMALL_MAX)) {
      return fail('text')
    }
    if (Object.hasOwn(raw, 'look') && typeof raw.look !== 'string') {
      return fail('newcomers')
    }
    refs.add(raw.ref)
    const known = typeof raw.look === 'string' && STORY_LOOKS.includes(raw.look)
    newcomers.push({ kind: raw.kind, ...(known ? { look: raw.look as string } : {}), ref: raw.ref, role: raw.role as StoryNewcomer['role'], trait: raw.trait })
  }
  const isNamable = (value: unknown): value is string => typeof value === 'string' && (ask.cast.includes(value) || refs.has(value))

  if (!Array.isArray(parsed.beats) || parsed.beats.length < 1 || parsed.beats.length > BEATS_MAX) {
    return fail('beats')
  }
  const beats: StoryBeat[] = []
  for (const raw of parsed.beats) {
    if (!isObject(raw) || !hasOnly(raw, ['cue', 'kind', 'line', 'short', 'who'], ['cue', 'kind', 'line', 'short', 'who'])) {
      return fail('beats')
    }
    if (!CUES.includes(raw.cue as never) || !BEAT_KINDS.includes(raw.kind as never)) {
      return fail('beats')
    }
    if (!isText(raw.line, 1, LINE_MAX) || !isText(raw.short, 1, SHORT_MAX)) {
      return fail('text')
    }
    if (!Array.isArray(raw.who) || raw.who.length > WHO_MAX || !raw.who.every(isNamable)) {
      return fail('who')
    }
    beats.push({ cue: raw.cue as StoryBeat['cue'], kind: raw.kind as StoryBeat['kind'], line: raw.line, short: raw.short, who: raw.who as string[] })
  }

  if (!Array.isArray(parsed.departs) || parsed.departs.length > CAST_MAX || !parsed.departs.every(one => typeof one === 'string' && ask.cast.includes(one))) {
    return fail('departs')
  }
  if (!Array.isArray(parsed.wants) || parsed.wants.length > LIST_MAX || !parsed.wants.every(one => isText(one, 1, SMALL_MAX))) {
    return fail('text')
  }

  if (!Array.isArray(parsed.interpretations) || parsed.interpretations.length > LIST_MAX) {
    return fail('interps')
  }
  const interpretations: StoryReply['interpretations'] = []
  for (const raw of parsed.interpretations) {
    if (!isObject(raw) || !hasOnly(raw, ['current', 'gist'], ['current', 'gist']) || typeof raw.current !== 'string' || !ask.currents.includes(raw.current)) {
      return fail('interps')
    }
    if (!isText(raw.gist, 1, SMALL_MAX)) {
      return fail('text')
    }
    interpretations.push({ current: raw.current, gist: raw.gist })
  }

  if (!Array.isArray(parsed.plants) || parsed.plants.length > LIST_MAX) {
    return fail('plants')
  }
  const plants: StoryPlant[] = []
  for (const raw of parsed.plants) {
    if (!isObject(raw) || !hasOnly(raw, ['due_days', 'kind', 'payload', 'target'], ['due_days', 'kind'])) {
      return fail('plants')
    }
    if (!Number.isInteger(raw.due_days) || (raw.due_days as number) < 1 || (raw.due_days as number) > 3) {
      return fail('plants')
    }
    if (typeof raw.kind !== 'string' || !PLANT_KIND_RE.test(raw.kind) || !isClean(raw.kind)) {
      return fail('plants')
    }
    if (Object.hasOwn(raw, 'target') && !isNamable(raw.target)) {
      return fail('plants')
    }
    let payload: StoryPlant['payload']
    if (Object.hasOwn(raw, 'payload')) {
      payload = payloadOf(raw.payload)
      if (payload === undefined) {
        return fail('plants')
      }
    }
    plants.push({
      due_days: raw.due_days as number,
      kind: raw.kind,
      ...(payload === undefined ? {} : { payload }),
      ...(typeof raw.target === 'string' ? { target: raw.target } : {}),
    })
  }

  return {
    ok: true,
    reply: {
      beats,
      departs: parsed.departs as string[],
      id: ask.id,
      interpretations,
      newcomers,
      plants,
      summary: parsed.summary,
      thread: parsed.thread,
      v: 1,
      wants: parsed.wants as string[],
    },
  }
}

// A plant's payload: one flat JSON object of at most 256 bytes whose keys are lowercase words and whose values are short
// clean strings, finite numbers, booleans or null. Anything else is nothing.
const payloadOf = (value: unknown): StoryPlant['payload'] | undefined => {
  if (!isObject(value) || Object.keys(value).length > 8) {
    return undefined
  }
  const out: Record<string, string | number | boolean | null> = {}
  for (const key of Object.keys(value).sort()) {
    const one = value[key]
    const isFine = typeof one === 'string' ? isText(one, 0, SMALL_MAX) : typeof one === 'number' ? Number.isFinite(one) : typeof one === 'boolean' || one === null
    if (!PAYLOAD_KEY_RE.test(key) || !isFine) {
      return undefined
    }
    out[key] = one as string | number | boolean | null
  }

  return bytesOf(JSON.stringify(out)) <= PAYLOAD_MAX_BYTES ? out : undefined
}

// ---- the ring ----

export const declinedOf = (id: string): StoryDeclined => ({ declined: true, id, v: 1 })

const isEntry = (value: unknown): value is { id: string } =>
  isObject(value) && value.v === 1 && typeof value.id === 'string' && ASK_ID_RE.test(value.id)

const ringOf = (value: unknown): { id: string }[] => {
  const item = recordOf(value)

  return item.v === 1 && Array.isArray(item.ring) ? item.ring.filter(isEntry) : []
}

// The ask ids the ring holds.
export const ringIdsOf = (value: unknown): string[] => ringOf(value).map(entry => entry.id)

// The `story` value with `entry` (a reply or a decline) added last: at most 3 entries, and the oldest let go until the whole
// value is within 16 KiB. An entry for an id already in the ring replaces it. A previous value that is not a ring starts a fresh
// one. Undefined when the entry alone does not fit, so nothing is written.
export const ringWith = (previous: unknown, entry: StoryReply | StoryDeclined | Record<string, unknown>): { v: 1; ring: unknown[] } | undefined => {
  const id = (entry as { id?: unknown }).id
  const kept: unknown[] = [...ringOf(previous).filter(old => old.id !== id), entry].slice(-STORY_RING_MAX)
  while (kept.length > 0 && bytesOf(JSON.stringify({ ring: kept, v: 1 })) > STORY_RING_MAX_BYTES) {
    kept.shift()
  }
  if (!kept.includes(entry)) {
    return undefined
  }

  return { ring: kept, v: 1 }
}

// ---- the budget and the claim ----

export type StoryClaim = { ask: string; by: string }
export type StoryTaken = { day: string; ids: string[]; claims: StoryClaim[] }

const DAY_RE = /^\d{4}-\d{2}-\d{2}$/
const CLAIMS_MAX = 8

// The day's reservations (the nonces of today's calls, the source of truth for the cap) and the claims on ask ids, which outlive
// the day. `storyCalls` is kept beside it as the count. Mod-only, like the area keys.
export const storyTakenOf = (value: unknown): StoryTaken => {
  const item = recordOf(value)
  const ids = Array.isArray(item.ids) ? item.ids.filter((id): id is string => typeof id === 'string' && NONCE_RE.test(id)) : []
  const claims = Array.isArray(item.claims)
    ? item.claims
        .map(recordOf)
        .filter(claim => typeof claim.ask === 'string' && ASK_ID_RE.test(claim.ask) && typeof claim.by === 'string' && NONCE_RE.test(claim.by))
        .map(claim => ({ ask: claim.ask as string, by: claim.by as string }))
    : []

  return {
    day: typeof item.day === 'string' && DAY_RE.test(item.day) ? item.day : '',
    ids: [...new Set(ids)].slice(0, STORY_DAILY_CAP),
    claims: claims.slice(-CLAIMS_MAX),
  }
}

// Takes one model call from the day's three, marked by `nonce` (made once per reservation, so a re-apply keeps it).
export const reserveStoryAs = (saved: unknown, nowMs: number, nonce: string): { taken: StoryTaken; ok: boolean } => {
  const key = dateKeyOf(new Date(nowMs))
  const old = storyTakenOf(saved)
  const today = old.day === key ? old : { ...old, day: key, ids: [] as string[] }
  if (today.ids.includes(nonce)) {
    return { taken: today, ok: true }
  }

  return today.ids.length >= STORY_DAILY_CAP ? { taken: today, ok: false } : { taken: { ...today, ids: [...today.ids, nonce] }, ok: true }
}

// Claims an ask id for `nonce`: the first claim stands, and a claim already held by another nonce means this one asks nothing.
export const claimAskAs = (saved: unknown, askId: string, nonce: string): { taken: StoryTaken; ok: boolean } => {
  const old = storyTakenOf(saved)
  const held = old.claims.find(claim => claim.ask === askId)
  if (held) {
    return { taken: old, ok: held.by === nonce }
  }

  return { taken: { ...old, claims: [...old.claims, { ask: askId, by: nonce }].slice(-CLAIMS_MAX) }, ok: true }
}

// ---- the one model call ----

export type StoryResult = { reply: StoryReply } | { declined: StoryDeclined } | undefined

// Asks the default model for the chapter, through `askModel`, each attempt reserved from the story budget. A reply that passes
// the check is the result. Two attempts that both failed the check are a decline; a refusal, a timeout or no budget end with
// nothing (the caller writes nothing), as does a first failure whose retry was not made.
export async function askStory(
  $: EngineInterface,
  askText: string,
  ask: StoryAsk,
  reserve: () => Promise<boolean>,
): Promise<StoryResult> {
  let failures = 0
  const reply = await askModel<StoryReply>(
    $,
    {
      model: DEFAULT_MODEL,
      system: storySystemPrompt(),
      prompt: note => storyPromptOf(askText, note),
      maxTokens: STORY_TOKEN_CAP,
      check: text => {
        const checked = validateStoryReply(parseStoryReply(text), ask)
        if (checked.ok) {
          return { ok: true, value: checked.reply }
        }
        failures += 1

        return { ok: false, why: bytesOf(text) > STORY_REPLY_MAX_BYTES ? 'size' : checked.why }
      },
      retryNote: storyRetryNote,
    },
    reserve,
  )
  if (reply) {
    return { reply }
  }

  return failures >= 2 ? { declined: declinedOf(ask.id) } : undefined
}
