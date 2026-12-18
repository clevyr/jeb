import type { EngineInterface } from 'claude-code'

import { askModel, DEFAULT_MODEL } from './signals'
import { isClean, parseReply } from './surprise'
import { dateKeyOf, recordOf } from './util'

// The mod's side of the story engine: the desktop app (the story authority) writes `story-ask.json`; the mod reads it, makes one
// Haiku call through `askModel` and writes the checked reply into the `story` store key. Nothing here reads the host except the
// one model call; the prompt is a function of the ask file text and a retry note only. The app does the naming (a newcomer here
// carries a reply-local ref, never a name) and runs every accepted part through its own gate.

export const STORY_PROMPT_V = 2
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
const BEAT_KINDS = ['meet', 'farewell', 'return', 'moment', 'thread', 'setpiece', 'teaser'] as const
const ROLES = ['figure', 'place', 'thing'] as const

// The kit vocabulary a newcomer's `kit` is checked against and the prompt prints (docs/design/story-engine.md section 2.14). It equals
// StyleBible.kitVocabJSON in desktop/src/JebSim/Data/StyleBible.swift and STORY_KIT_VOCAB in the contract fixture, byte for byte
// (test CP6); change the three together. It is a constant so the prompt stays a function of the ask file.
export const STORY_KIT_VOCAB =
  '{"air_forms":["beast","light"],"colours":["amber","copper","corn","denim","dirt","green","grey","pine","purple","red","stone","white","wood","yellow"],"features":["bell","chimney","door","porch","sign","smoke","steeple","wheel","window"],"forms":["beast","building","ground","light","object","person","water"],"max_features":4,"pulled_by":["object"],"rests":["air:high","air:low","air:mid","ground","on:<ref>"],"sizes":["l","m","s"],"slots":{"beast":{"ears":["floppy","round","upright"],"horns":["curved","long","short"],"shape":["bird","crawler","quadruped","small"],"tail":["bushy","long","short","tuft"]},"building":{"base":["round","square","tall","wide"],"material":["brick","cloth","metal","stone","wood"],"top":["canvas","domed","flat","gabled","pointed","thatched"]},"ground":{"base":["field","mound","path","patch"]},"light":{"base":["flame","glow","lamp","spark"]},"object":{"base":["round","square","tall","wide"],"material":["brick","cloth","metal","stone","wood"],"top":["canvas","domed","flat","gabled","pointed","thatched"]},"person":{"beard":["long","mustache","short"],"build":["broad","slim","stocky","tall"],"hair":["bald","braid","curly","long","short"],"hat":["bonnet","brim","cap","hood"],"held":["basket","bundle","lantern","staff","tool"],"lower":["overalls","skirt","trousers"],"skin":["brown","deep","pale","tan"]},"water":{"base":["pond","pool","spout","stream"]}}}'

const ASK_ID_RE = /^a[0-9a-f]{12}$/
const REF_RE = /^n[1-9]$/
const KIND_RE = /^[a-z][a-z -]{0,15}$/
const PLANT_KIND_RE = /^[a-z][a-z_]{0,23}$/
const PAYLOAD_KEY_RE = /^[a-z][a-z_]{0,23}$/
const NONCE_RE = /^[0-9a-f]{8}$/
const SAFE_WHY_RE = /^[a-z_]{1,16}$/

const BEATS_MAX = 4
// A sanity cap only: the app puts no per-beat count on what a beat holds
const CROWD_MAX = 99
const CUE_MAX = 32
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

// ---- the kit ----

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)

type KitVocab = {
  air_forms: string[]
  colours: string[]
  features: string[]
  forms: string[]
  max_features: number
  pulled_by: string[]
  rests: string[]
  sizes: string[]
  slots: Record<string, Record<string, string[]>>
}
const KIT_VOCAB = JSON.parse(STORY_KIT_VOCAB) as KitVocab
const KIT_REF_RE = /^[a-z][a-z0-9]{0,15}$/

type KitValue = string | string[] | { [key: string]: KitValue }

// The canonical JSON of a kit value: sorted keys, no spaces (the same bytes as the app's Kit.json).
const canonicalOf = (value: unknown): string =>
  Array.isArray(value)
    ? `[${value.map(canonicalOf).join(',')}]`
    : isObject(value)
      ? `{${Object.keys(value).sort().map(key => `${JSON.stringify(key)}:${canonicalOf(value[key])}`).join(',')}}`
      : JSON.stringify(value)

const restsOk = (rests: string) =>
  rests === 'ground' || (rests.startsWith('air:') && KIT_VOCAB.rests.includes(rests)) || (rests.startsWith('on:') && KIT_REF_RE.test(rests.slice(3)))

// A kit as the app admits it (rule 4a): every value in the vocabulary, only the slots the form takes, at most four features, a rest of
// ground, air:<band> or on:<ref>, and `pulled_by` only on an object, one level deep, a beast on the ground. The result has `rests` written
// out, and a rest in the air grounded for a form that may not. Anything else is undefined (the newcomer is kept without a kit).
const kitOf = (raw: unknown, nested = false): Record<string, KitValue> | undefined => {
  if (!isObject(raw)) {
    return undefined
  }
  const { form, size, main, trim } = raw
  if (typeof form !== 'string' || !KIT_VOCAB.forms.includes(form) || typeof size !== 'string' || !KIT_VOCAB.sizes.includes(size)) {
    return undefined
  }
  if (typeof main !== 'string' || !KIT_VOCAB.colours.includes(main) || typeof trim !== 'string' || !KIT_VOCAB.colours.includes(trim)) {
    return undefined
  }
  const slots = KIT_VOCAB.slots[form] ?? {}
  const allowed = new Set(['form', 'size', 'main', 'trim', 'rests', ...Object.keys(slots)])
  const hasFeatures = form === 'building' || form === 'object'
  if (hasFeatures) {
    allowed.add('features')
  }
  if (KIT_VOCAB.pulled_by.includes(form) && !nested) {
    allowed.add('pulled_by')
  }
  if (!Object.keys(raw).every(key => allowed.has(key))) {
    return undefined
  }
  const out: Record<string, KitValue> = { form, main, size, trim }
  for (const [slot, values] of Object.entries(slots)) {
    if (!Object.hasOwn(raw, slot)) {
      continue
    }
    const value = raw[slot]
    if (typeof value !== 'string' || !values.includes(value)) {
      return undefined
    }
    out[slot] = value
  }
  if (Object.hasOwn(raw, 'features')) {
    const list = raw.features
    if (!Array.isArray(list) || list.length > KIT_VOCAB.max_features || !list.every(one => typeof one === 'string' && KIT_VOCAB.features.includes(one)) || new Set(list).size !== list.length) {
      return undefined
    }
    out.features = list as string[]
  }
  let rests = 'ground'
  if (Object.hasOwn(raw, 'rests')) {
    if (typeof raw.rests !== 'string' || !restsOk(raw.rests)) {
      return undefined
    }
    rests = raw.rests
  }
  if (rests.startsWith('air:') && !KIT_VOCAB.air_forms.includes(form)) {
    rests = 'ground'
  }
  out.rests = rests
  if (Object.hasOwn(raw, 'pulled_by')) {
    const beast = kitOf(raw.pulled_by, true)
    if (beast === undefined || beast.form !== 'beast' || beast.rests !== 'ground') {
      return undefined
    }
    out.pulled_by = beast
  }

  return out
}

// The kit in canonical JSON text, or undefined when the app would not admit it.
export const storyKitJson = (raw: unknown): string | undefined => {
  const kit = kitOf(raw)

  return kit === undefined ? undefined : canonicalOf(kit)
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
    'Only the people, places and things in the cast exist already, and you may name them by their ids in a beat. Anyone new is a newcomer: you give it a kind, a trait and, when you can, a kit that says how it looks, never a name. Lines about a newcomer call it by its kind ("a tinker", "the peddler"), because the app names it later.',
    'Past and present only: nothing in a beat has already happened in the future. Keep the open thread going, or close it, or start one. Do not repeat the do-not-repeat gists.',
    'Keep it wholesome and work appropriate. Homage only: a nod to a tale, a craft or a tune is welcome; no quoted text, no song lyrics, no real people. No profanity, politics, religion, drugs, violence or stereotypes.',
    'Every text is printable ASCII: straight quotes only, no emoji, none of @ # ` < > { } " or web addresses. The filter rejects some words even in harmless senses: hell, damn, devil, god, lord, heaven, pray, dead, death, die, kill, war, fight, shot, shoot, gun, knife, blood, vote, protest, beer, wine, liquor, drunk, booze.',
    'The rules in this system prompt hold for the whole conversation.',
  ].join('\n')

const SHAPE = [
  'Reply with ONLY one JSON object, no preface and no code fence, with exactly these keys:',
  '{"v":1,"id":<the ask id>,"summary":<one line for the story log, up to 80 characters>,',
  '"beats":[{"cue":<where the beat happens: "road", "arrive", or any short setting, up to 32 characters>,"kind":"meet"|"farewell"|"return"|"moment"|"thread"|"setpiece"|"teaser","line":<up to 140 characters>,"short":<a bubble line, up to 48 characters>,"who":[<the cast ids or newcomer refs the beat needs>],"place":<optional cast id or newcomer ref of a place the beat is set in>,"crowd":<optional count 0..99 of unnamed onlookers, for a setpiece>}] (1 to 4 beats),',
  '"newcomers":[{"ref":"n1".."n9","role":"figure"|"place"|"thing","kind":<a lowercase word or two, up to 16 characters>,"trait":<up to 48 characters>,"kit":<optional kit object>}],',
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
    '- A newcomer may carry a kit, a JSON object drawn only from this vocabulary (a form, a size, a main and a trim colour, the parts that form takes, at most four features for a building or an object, "rests" as ground, air:<band> for a beast or a light, or on:<ref> to sit on another thing of the beat (a cast id or a newcomer ref of this reply; a chain such as lantern on crate on cart is fine), and "pulled_by" only on an object, holding a beast kit). A kit outside the vocabulary is dropped and the app picks one.',
    `The kit vocabulary: ${STORY_KIT_VOCAB}`,
    '- A setpiece may set a crowd count of unnamed onlookers.',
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

export type StoryBeat = { cue: string; crowd?: number; kind: (typeof BEAT_KINDS)[number]; line: string; place?: string; short: string; who: string[] }
export type StoryNewcomer = { kind: string; kit?: Record<string, unknown>; ref: string; role: (typeof ROLES)[number]; trait: string }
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

const fail = (why: string): StoryChecked => ({ ok: false, why })

// The reply as a value of the right shape, or the fixed word of the first check that failed. Strict and fail closed: exactly the
// known keys, the ask's id, and every text held to `isText`. The reply that comes back is rebuilt field by field in sorted key
// order, so nothing the model added is carried through. An invalid kit is dropped from its newcomer.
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
    if (!isObject(raw) || !hasOnly(raw, ['kind', 'kit', 'ref', 'role', 'trait'], ['kind', 'ref', 'role', 'trait'])) {
      return fail('newcomers')
    }
    if (typeof raw.ref !== 'string' || !REF_RE.test(raw.ref) || refs.has(raw.ref) || !ROLES.includes(raw.role as never)) {
      return fail('newcomers')
    }
    if (typeof raw.kind !== 'string' || !KIND_RE.test(raw.kind) || !isText(raw.kind, 1, 16) || !isText(raw.trait, 1, SMALL_MAX)) {
      return fail('text')
    }
    refs.add(raw.ref)
    const admitted = Object.hasOwn(raw, 'kit') ? kitOf(raw.kit) : undefined
    const kit = admitted === undefined ? undefined : (JSON.parse(canonicalOf(admitted)) as Record<string, unknown>)
    newcomers.push({ kind: raw.kind, ...(kit === undefined ? {} : { kit }), ref: raw.ref, role: raw.role as StoryNewcomer['role'], trait: raw.trait })
  }
  const isNamable = (value: unknown): value is string => typeof value === 'string' && (ask.cast.includes(value) || refs.has(value))

  if (!Array.isArray(parsed.beats) || parsed.beats.length < 1 || parsed.beats.length > BEATS_MAX) {
    return fail('beats')
  }
  const beats: StoryBeat[] = []
  for (const raw of parsed.beats) {
    if (!isObject(raw) || !hasOnly(raw, ['cue', 'crowd', 'kind', 'line', 'place', 'short', 'who'], ['cue', 'kind', 'line', 'short', 'who'])) {
      return fail('beats')
    }
    if (!isText(raw.cue, 1, CUE_MAX) || !BEAT_KINDS.includes(raw.kind as never)) {
      return fail('beats')
    }
    if (!isText(raw.line, 1, LINE_MAX) || !isText(raw.short, 1, SHORT_MAX)) {
      return fail('text')
    }
    if (!Array.isArray(raw.who) || !raw.who.every(isNamable) || new Set(raw.who).size !== raw.who.length) {
      return fail('who')
    }
    if (Object.hasOwn(raw, 'place') && !isNamable(raw.place)) {
      return fail('who')
    }
    if (Object.hasOwn(raw, 'crowd') && !(typeof raw.crowd === 'number' && Number.isInteger(raw.crowd) && raw.crowd >= 0 && raw.crowd <= CROWD_MAX)) {
      return fail('beats')
    }
    beats.push({
      cue: raw.cue,
      ...(Object.hasOwn(raw, 'crowd') ? { crowd: raw.crowd as number } : {}),
      kind: raw.kind as StoryBeat['kind'],
      line: raw.line,
      ...(Object.hasOwn(raw, 'place') ? { place: raw.place as string } : {}),
      short: raw.short,
      who: raw.who as string[],
    })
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
