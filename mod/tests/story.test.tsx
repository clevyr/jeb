import { expect, mock, test } from 'claude-code/testing'
import type { MockClock } from 'claude-code/testing'

import { APP_FILES } from '../hooks/app-file'
import { isClean } from '../hooks/surprise'
import {
  askOf,
  askReasonOf,
  FUTURE_WORDS,
  parseStoryReply,
  ringWith,
  STORY_ASK_AHEAD_S,
  STORY_DAILY_CAP,
  STORY_KIT_VOCAB,
  storyKitJson,
  STORY_PROMPT_V,
  STORY_TOKEN_CAP,
  STORY_TRACE_MAX,
  STORY_TRACE_MAX_BYTES,
  storyPromptOf,
  storyRetryNote,
  storySystemPrompt,
  TIME_WORDS,
  traceWith,
  validateStoryReply,
} from '../hooks/story'
import {
  STORY_ASK_CONTRACT,
  STORY_BANNED,
  STORY_CONTRACT_AT,
  STORY_DECLINED_CONTRACT,
  STORY_FUTURE_WORDS,
  STORY_KIT_VECTORS,
  STORY_KIT_VOCAB as CONTRACT_KIT_VOCAB,
  STORY_REPLY_CONTRACT,
  STORY_REPLY_NEWCOMER,
  STORY_RING_CONTRACT,
  STORY_RING_MAX_BYTES,
  STORY_SPRITE_VECTORS,
  STORY_TIME_WORDS,
  STORY_URL_VECTORS,
} from './fixtures/story-contract'

// The mod's side of the story engine (chunk 3.8): the ask file in, one model call through askModel, the strict reply check,
// and the `story` ring out. The contract fixture holds the bytes the app and the mod must agree on.

const ASK = askOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT + 10)!
const ASK_ID = 'a0123456789ab'
const reply = () => JSON.parse(STORY_REPLY_CONTRACT) as Record<string, any>
const newcomerReply = () => JSON.parse(STORY_REPLY_NEWCOMER) as Record<string, any>
const check = (value: unknown) => validateStoryReply(value, ASK)
const why = (value: unknown) => {
  const checked = check(value)

  return checked.ok ? 'ok' : checked.why
}

// ---- the ask ----

test('ST0 askOf reads the contract ask, and only a fresh, well-formed one', () => {
  expect(ASK.id).toBe(ASK_ID)
  expect(ASK.slot).toBe('am')
  expect(askOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT + 719)).toBeDefined()
  expect(askOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT + 720)).toBeUndefined()
  expect(askOf(undefined, STORY_CONTRACT_AT)).toBeUndefined()
  expect(askOf(42, STORY_CONTRACT_AT)).toBeUndefined()
  expect(askOf('not json', STORY_CONTRACT_AT)).toBeUndefined()
  expect(askOf('[]', STORY_CONTRACT_AT)).toBeUndefined()
  const base = JSON.parse(STORY_ASK_CONTRACT)
  for (const bad of [{ v: 2 }, { id: 'A0123456789ab' }, { id: 'a0123' }, { slot: 'noon' }, { at: 'x' }, { ttl: 0 }]) {
    expect(askOf(JSON.stringify({ ...base, ...bad }), STORY_CONTRACT_AT), JSON.stringify(bad)).toBeUndefined()
  }
  const big = JSON.stringify({ ...base, recent: ['x'.repeat(7000)] })
  expect(askOf(big, STORY_CONTRACT_AT)).toBeUndefined()
})

test('ST0b an ask stamped ahead of now is taken only within the clock allowance', () => {
  expect(askOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT - STORY_ASK_AHEAD_S)).toBeDefined()
  expect(askOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT - STORY_ASK_AHEAD_S - 1)).toBeUndefined()
  expect(askOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT - 3 * 86_400)).toBeUndefined()
})

test('ST0c an ask that lives 12 minutes is taken just before at+720 and refused at it', () => {
  const short = JSON.stringify({ ...JSON.parse(STORY_ASK_CONTRACT), ttl: 720 })
  expect(askOf(short, STORY_CONTRACT_AT + 719)).toBeDefined()
  expect(askOf(short, STORY_CONTRACT_AT + 720)).toBeUndefined()
})

// ---- the reply ----

test('ST1 the contract reply validates, and parses out of fences and talk', () => {
  const checked = check(reply())
  expect(checked.ok).toBe(true)
  expect(checked.ok && JSON.stringify(checked.reply)).toBe(STORY_REPLY_CONTRACT)
  expect(check(parseStoryReply(`Here you go:\n\`\`\`json\n${STORY_REPLY_CONTRACT}\n\`\`\``)).ok).toBe(true)
  expect(parseStoryReply('no object here')).toBeUndefined()
})

test('ST2 the newcomer reply validates: refs resolve in a beat, a plant target and the newcomer list', () => {
  const checked = check(newcomerReply())
  expect(checked.ok).toBe(true)
  expect(checked.ok && JSON.stringify(checked.reply)).toBe(STORY_REPLY_NEWCOMER)
})

test('ST3 malformed replies built from the contract fail with a fixed word', () => {
  const mutate = (change: (r: Record<string, any>) => void, base = reply) => {
    const r = base()
    change(r)

    return why(r)
  }
  const bad: Record<string, string> = {
    id: mutate(r => (r.id = 'a999999999999')),
    noBeats: mutate(r => (r.beats = [])),
    fiveBeats: mutate(r => (r.beats = Array.from({ length: 5 }, () => r.beats[0]))),
    unknownKey: mutate(r => (r.name = 'Orrin')),
    missingKey: mutate(r => delete r.wants),
    version: mutate(r => (r.v = 2)),
    charset: mutate(r => (r.beats[0].line = 'Orrin waves é at Jeb.')),
    banned: mutate(r => (r.beats[0].line = 'Orrin waves Jeb down about the damn honey.')),
    bannedEnding: mutate(r => (r.summary = 'Orrin is drinking wines.')),
    url: mutate(r => (r.beats[0].line = 'Orrin points Jeb to www.honey.example now.')),
    url2: mutate(r => (r.beats[0].line = 'Orrin says see https://x.y for honey.')),
    brace: mutate(r => (r.summary = 'Orrin {waves}.')),
    quote: mutate(r => (r.summary = 'Orrin "waves".')),
    at: mutate(r => (r.summary = 'Orrin @ the road.')),
    whoUnknown: mutate(r => (r.beats[0].who = ['e9999999999zz'])),
    whoRefUnknown: mutate(r => (r.beats[0].who = ['n1'])),
    whoDup: mutate(r => (r.beats[0].who = ['e0123456789ab', 'e0123456789ab'])),
    cue: mutate(r => (r.beats[0].cue = 'sky"')),
    cueUrl: mutate(r => (r.beats[0].cue = 'see http://x.com')),
    cueLong: mutate(r => (r.beats[0].cue = 'a'.repeat(33))),
    cueEmpty: mutate(r => (r.beats[0].cue = '')),
    cueNotText: mutate(r => (r.beats[0].cue = 4)),
    beatKind: mutate(r => (r.beats[0].kind = 'brawl')),
    longLine: mutate(r => (r.beats[0].line = 'a'.repeat(141))),
    longShort: mutate(r => (r.beats[0].short = 'a'.repeat(49))),
    emptyShort: mutate(r => (r.beats[0].short = '')),
    longSummary: mutate(r => (r.summary = 'a'.repeat(81))),
    thread: mutate(r => (r.thread = 5)),
    interp: mutate(r => (r.interpretations = [{ current: 'stormy', gist: 'a gist' }])),
    interpGist: mutate(r => (r.interpretations = [{ current: 'busy', gist: 'a damn gist' }])),
    interpGistEmpty: mutate(r => (r.interpretations = [{ current: 'busy', gist: '' }])),
    departs: mutate(r => (r.departs = ['nobody'])),
    dueZero: mutate(r => (r.plants = [{ due_days: 0, kind: 'mood' }]), newcomerReply),
    dueFour: mutate(r => (r.plants[0].due_days = 4), newcomerReply),
    dueFloat: mutate(r => (r.plants[0].due_days = 1.5), newcomerReply),
    plantKind: mutate(r => (r.plants[0].kind = 'Mood!'), newcomerReply),
    plantTarget: mutate(r => (r.plants[0].target = 'n2'), newcomerReply),
    payloadBig: mutate(r => (r.plants[0].payload = { a: 'x'.repeat(300) }), newcomerReply),
    payloadArray: mutate(r => (r.plants[0].payload = ['x']), newcomerReply),
    refDup: mutate(r => (r.newcomers = [r.newcomers[0], r.newcomers[0]]), newcomerReply),
    refForm: mutate(r => (r.newcomers[0].ref = 'n10'), newcomerReply),
    role: mutate(r => (r.newcomers[0].role = 'ghost'), newcomerReply),
    nKind: mutate(r => (r.newcomers[0].kind = 'Tinker!'), newcomerReply),
    nName: mutate(r => (r.newcomers[0].name = 'Bob'), newcomerReply),
    nTrait: mutate(r => (r.newcomers[0].trait = 'a'.repeat(49)), newcomerReply),
    want: mutate(r => (r.wants = ['a'.repeat(49)])),
  }
  for (const [name, word] of Object.entries(bad)) {
    expect(word, name).not.toBe('ok')
    expect(word, name).toMatch(/^[a-z_]{1,16}$/)
  }
  expect(check('a string').ok).toBe(false)
  expect(check(null).ok).toBe(false)
  expect(check([]).ok).toBe(false)
  expect(check(undefined).ok).toBe(false)
})

test('ST3c a failure names its field and the offending value, shortened', () => {
  const bad = check({ ...reply(), summary: 'a damn xylophonist' })
  expect(bad).toEqual({ ok: false, why: 'summary', field: 'summary', value: 'a damn xylophonist' })
  const beats = reply()
  beats.beats[0].line = 'x@y'
  expect(check(beats)).toMatchObject({ ok: false, why: 'line', field: 'beats[0].line', value: 'x@y' })
  const long = check({ ...reply(), summary: 'a'.repeat(400) + '@' })
  expect(long.ok === false && long.value?.length).toBe(123)
})

test('ST3b a beat may name any number of people, once each', () => {
  const ids = ['e0123456789ab', 'e0123456789ac', 'e0123456789ad', 'e0123456789ae', 'e0123456789af']
  const base = JSON.parse(STORY_ASK_CONTRACT)
  const wide = askOf(JSON.stringify({ ...base, cast: ids.map((id, i) => ({ id, kind: 'peddler', name: `Orrin${'abcde'[i]}`, role: 'figure' })) }), STORY_CONTRACT_AT + 10)!
  const r = reply()
  r.beats[0].who = ids
  const checked = validateStoryReply(r, wide)
  expect(checked.ok).toBe(true)
  expect(checked.ok && checked.reply.beats[0].who).toEqual(ids)
  r.beats[0].who = [...ids, ids[0]]
  const dup = validateStoryReply(r, wide)
  expect(dup.ok).toBe(false)
  expect(!dup.ok && dup.why).toBe('who')
})

test('ST6 a clean gist over 48 characters drops its interpretation and keeps the reply; a gist that fails its words fails the reply', () => {
  const r = reply()
  r.interpretations = [
    { current: 'busy', gist: 'Hands and neighbors gone off; a letter fills the quiet' },
    { current: 'busy', gist: 'a busy stretch' },
  ]
  const checked = check(r)
  expect(checked.ok && checked.reply.interpretations).toEqual([{ current: 'busy', gist: 'a busy stretch' }])
  expect(checked.ok && checked.reply.beats).toEqual(reply().beats)
  const dirty = reply()
  dirty.interpretations = [{ current: 'busy', gist: `a damn ${'x'.repeat(60)}` }]
  expect(check(dirty)).toMatchObject({ ok: false, why: 'gist', field: 'interpretations[0].gist' })
  const odd = reply()
  odd.interpretations = [{ current: 'busy', gist: 7 }]
  expect(why(odd)).toBe('gist')
})

// The two replies Haiku gave for ask a7ed6df59c4ba (a dev run, 2026-12-21). Each failed only on a gist over 48 characters; both
// kits are off the vocabulary's shape (flat slots without main and trim; slots nested under "slots").
const HAIKU_ASK = { id: 'a7ed6df59c4ba', cast: ['e7827b4b25dde', 'e124063a778fe', 'e082ac4d12366', 'e3cc8f13e9d3f'], currents: ['away'] }
const HAIKU_REPLIES = [
  '{"v":1,"id":"a7ed6df59c4ba","summary":"A tinker brings a letter down the road for Elmer while the farm sits quiet","beats":[{"cue":"road","kind":"meet","line":"At Buck Flat, Alma Kessler stops short when a tinker steps out of the laurel with a pack of mended pans.","short":"Pans clanking at the crossroads.","who":["e082ac4d12366","n1"],"place":"e124063a778fe"},{"cue":"arrive","kind":"thread","line":"The tinker pulls a sealed letter from his coat and asks Alma to carry it up to Hog Knob for the hired hand.","short":"This one\'s for Elmer, come Christmas.","who":["e082ac4d12366","n1","e3cc8f13e9d3f"],"place":"e7827b4b25dde"}],"newcomers":[{"ref":"n1","role":"figure","kind":"tinker","trait":"mends pots, long-traveled, quiet smile","kit":{"form":"person","size":"m","build":"slim","hair":"long","beard":"short","hat":"brim","lower":"trousers","skin":"tan","held":"bundle"}}],"departs":[],"thread":"letter for Elmer at Hog Knob","interpretations":[{"current":"away","gist":"Hands and neighbors gone off; a letter fills the quiet"}],"plants":[{"due_days":2,"kind":"letter","target":"e3cc8f13e9d3f","payload":{"from":"tinker"}}],"wants":["a name for the tinker\'s road"]}',
  '{"v":1,"id":"a7ed6df59c4ba","summary":"Alma meets a mail rider at Buck Flat; Elmer\'s letter is still on the road.","beats":[{"cue":"road","kind":"meet","line":"At Buck Flat, Alma Kessler waves down a mail rider on foot, one hand on a sealed envelope that bears Elmer Hensley\'s careful handwriting.","short":"Is that Elmer\'s hand on the envelope?","who":["e082ac4d12366","n1"],"place":"e124063a778fe"},{"cue":"arrive","kind":"moment","line":"Alma reaches Hog Knob, sets a jar of apple cinnamon on the porch rail, and leaves the letter unopened for Elmer to read when he is home.","short":"Keep the porch light on, he\'ll be back.","who":["e082ac4d12366","e3cc8f13e9d3f"],"place":"e7827b4b25dde"}],"newcomers":[{"ref":"n1","role":"figure","kind":"mail rider","trait":"carries news on foot down the hill road","kit":{"form":"person","size":"m","main":"denim","trim":"wood","rests":"ground","slots":{"build":"slim","hat":"brim","held":"bundle","lower":"trousers","skin":"tan"}}}],"departs":[],"thread":"Elmer\'s letter waits unopened at Hog Knob.","interpretations":[{"current":"away","gist":"The road keeps Elmer off the farm; a letter carries him back."}],"plants":[{"due_days":2,"kind":"letter","target":"e3cc8f13e9d3f","payload":{"note":"Elmer reads the letter at the spring"}}],"wants":["a moment at the spring with the letter"]}',
]

test('ST6b both real Haiku replies of a declined ask now validate, without their gist and their kit', () => {
  // The second reply's last bubble says "he'll be back", which the app's gate drops as future tense; here it is put in the past.
  expect(validateStoryReply(parseStoryReply(HAIKU_REPLIES[1]!), HAIKU_ASK)).toMatchObject({ ok: false, why: 'future', field: 'beats[1]' })
  const past = [HAIKU_REPLIES[0]!, HAIKU_REPLIES[1]!.replace("he'll be back", 'he came back')]
  for (const [at, text] of past.entries()) {
    const checked = validateStoryReply(parseStoryReply(text), HAIKU_ASK)
    expect(checked.ok, `reply ${at + 1}`).toBe(true)
    expect(checked.ok && checked.reply.interpretations, `reply ${at + 1}`).toEqual([])
    expect(checked.ok && checked.reply.newcomers[0]?.kit, `reply ${at + 1}`).toBeUndefined()
    expect(checked.ok && checked.reply.beats.length, `reply ${at + 1}`).toBe(2)
  }
})

test('ST4 an invalid kit is dropped and the rest of the reply is kept', () => {
  const r = newcomerReply()
  r.newcomers[0].kit = { form: 'dragon', main: 'denim', size: 'm', trim: 'wood' }
  const checked = check(r)
  expect(checked.ok).toBe(true)
  const n = checked.ok ? checked.reply.newcomers[0] : undefined
  expect(n).toEqual({ kind: 'tinker', ref: 'n1', role: 'figure', trait: 'mends anything but his own cart' })
  expect(checked.ok && checked.reply.beats.length).toBe(1)
  const gone = newcomerReply()
  delete gone.newcomers[0].kit
  expect(check(gone).ok).toBe(true)
  for (const notKit of [7, 'revenuer', null, [1, 2]]) {
    const odd = newcomerReply()
    odd.newcomers[0].kit = notKit
    const c = check(odd)
    expect(c.ok && c.reply.newcomers[0]?.kit, String(notKit)).toBeUndefined()
  }
  const oldLook = newcomerReply()
  oldLook.newcomers[0].look = 'revenuer'
  expect(check(oldLook).ok).toBe(false)
  // every shared vector: admitted ones come back as the app's canonical kit, replaced ones are dropped
  for (const [name, input, outcome] of STORY_KIT_VECTORS) {
    let parsed: unknown
    try {
      parsed = JSON.parse(input)
    } catch {
      parsed = undefined
    }
    expect(storyKitJson(parsed), name).toBe(outcome === 'derived' ? undefined : outcome)
  }
})

test('ST4c a free cue and a crowd of 40 validate; on: may name a cast id', () => {
  const r = newcomerReply()
  r.beats[0].cue = 'by the creek'
  r.beats[0].crowd = 40
  const c = check(r)
  expect(c.ok && c.reply.beats[0]).toMatchObject({ cue: 'by the creek', crowd: 40 })
  const kit = newcomerReply()
  kit.newcomers[0].kit.rests = 'on:e0123456789ab'
  expect(check(kit).ok).toBe(true)
})

test('ST4b a beat may carry a place and a crowd; bad ones reject the reply', () => {
  const ok = newcomerReply()
  ok.beats[0].place = 'e0123456789ab'
  ok.beats[0].crowd = 3
  const c = check(ok)
  expect(c.ok && c.reply.beats[0]).toMatchObject({ place: 'e0123456789ab', crowd: 3 })
  const named = newcomerReply()
  named.beats[0].place = 'n1'
  expect(check(named).ok).toBe(true)
  for (const [name, mutate] of [
    ['unknown place', (r: Record<string, any>) => (r.beats[0].place = 'e999999999999')],
    ['place not text', (r: Record<string, any>) => (r.beats[0].place = 4)],
    ['negative crowd', (r: Record<string, any>) => (r.beats[0].crowd = -1)],
    ['crowd past 99', (r: Record<string, any>) => (r.beats[0].crowd = 100)],
    ['float crowd', (r: Record<string, any>) => (r.beats[0].crowd = 1.5)],
  ] as const) {
    const r = newcomerReply()
    mutate(r)
    expect(check(r).ok, name).toBe(false)
  }
})

test('CP6 the kit vocabulary the prompt prints equals the contract, byte for byte', () => {
  expect(STORY_KIT_VOCAB).toBe(CONTRACT_KIT_VOCAB)
  expect(storyPromptOf(STORY_ASK_CONTRACT, '')).toContain(CONTRACT_KIT_VOCAB)
  expect(JSON.stringify(JSON.parse(STORY_KIT_VOCAB))).toBe(STORY_KIT_VOCAB)
})

test('ST5 a reply over the byte cap is rejected before it is parsed', () => {
  const huge = `${STORY_REPLY_CONTRACT}${' '.repeat(9000)}`
  expect(parseStoryReply(huge)).toBeUndefined()
  expect(parseStoryReply(STORY_REPLY_CONTRACT)).toBeDefined()
})

test('CP5 the banned words of surprise.ts match the contract list', () => {
  // surprise.ts keeps its list private; what it rejects is what story text is held to (story.ts uses isClean).
  for (const word of STORY_BANNED) {
    expect(isClean(word), word).toBe(false)
    const r = reply()
    r.summary = `Orrin says ${word} twice.`
    expect(why(r), word).toBe('summary')
  }
  expect(isClean('moonshine and cider')).toBe(true)
})

test('SH8 the future and time words match the contract lists', () => {
  expect([...FUTURE_WORDS]).toEqual(STORY_FUTURE_WORDS)
  expect([...TIME_WORDS]).toEqual(STORY_TIME_WORDS)
})

test('SH9 the web address rule is the app\'s: each contract vector', () => {
  for (const [text, isUrl] of STORY_URL_VECTORS) {
    const r = reply()
    r.summary = text
    expect(why(r), text).toBe(isUrl ? 'summary' : 'ok')
  }
})

test('SH10 a beat with a future word fails as future, and a teaser with a time word as teaser_time', () => {
  const said = (line: string, short = 'Honey run, Jeb?', kind = 'meet') => {
    const r = reply()
    Object.assign(r.beats[0], { kind, line, short })

    return why(r)
  }
  for (const word of STORY_FUTURE_WORDS) {
    expect(said(`Orrin says ${word.toUpperCase()} to Jeb.`), word).toBe('future')
    expect(said('Orrin waves.', `Jeb, ${word}.`), word).toBe('future')
  }
  expect(said("I'll be back, says Orrin.")).toBe('future')
  // A phrase is its words in a row, whatever parts them, the line's end and the short's start included.
  expect(said('Orrin was going, to town.')).toBe('future')
  expect(said('Orrin was going', 'To town.')).toBe('future')
  // Whole words only, an underscore part of a word.
  expect(said('Willa sat nextdoor by the goodwill_next jar, going home.')).toBe('ok')
  for (const word of STORY_TIME_WORDS) {
    expect(said(`A lamp burned, ${word}.`, 'Who is it?', 'teaser'), word).toBe('teaser_time')
    expect(said('A lamp burned.', `Since ${word}.`, 'teaser'), word).toBe('teaser_time')
  }
  // Any other kind may name a time that is not the future.
  expect(said('Orrin came by this morning.')).toBe('ok')
  // A teaser is checked for time words first, as the app's gate does.
  expect(said('Something will stir tomorrow.', 'Listen.', 'teaser')).toBe('teaser_time')
  expect(said('Something will stir.', 'Listen.', 'teaser')).toBe('future')
  const r = reply()
  r.beats = [r.beats[0], { ...r.beats[0], line: 'Orrin will be by.' }]
  const checked = check(r)
  expect(checked.ok ? '' : checked.field).toBe('beats[1]')
})

test('SH11 the retry note for those words names them and repeats no rejected text', () => {
  const r = reply()
  r.beats[0].line = 'Zebulon will be by.'
  const checked = check(r)
  const future = storyRetryNote(checked.ok ? '' : checked.why)
  const teaser = storyRetryNote('teaser_time')
  expect(future).toContain('"future"')
  expect(teaser).toContain('"teaser_time"')
  expect(future).not.toContain('Zebulon')
  for (const word of STORY_FUTURE_WORDS) {
    expect(future, word).toContain(word)
  }
  expect(future).toContain("'ll")
  for (const word of STORY_TIME_WORDS) {
    expect(teaser, word).toContain(word)
  }
  expect(teaser.toLowerCase()).toContain('teaser')
})

test('SH12 the prompt names both word lists and keeps time words out of teasers', () => {
  const prompt = storyPromptOf(STORY_ASK_CONTRACT, '')
  expect(prompt).toContain(STORY_FUTURE_WORDS.join(', '))
  expect(prompt).toContain(STORY_TIME_WORDS.join(', '))
  expect(prompt).toMatch(/teaser[^\n]*time words/)
})

// ---- prompts ----

test('SH2 the retry prompt is the first prompt plus a note that carries only the reason word', () => {
  const first = storyPromptOf(STORY_ASK_CONTRACT, '')
  const note = storyRetryNote('beats')
  expect(storyPromptOf(STORY_ASK_CONTRACT, note)).toBe(`${first}\n${note}`)
  expect(note).toContain('"beats"')
  expect(storyRetryNote('some rejected text with spaces')).not.toContain('rejected')
  expect(first).toContain(STORY_ASK_CONTRACT)
})

test('SH6 the prompt is a function of the ask file only', () => {
  expect(storyPromptOf(STORY_ASK_CONTRACT, '')).toBe(storyPromptOf(STORY_ASK_CONTRACT, ''))
  expect(storyPromptOf(STORY_ASK_CONTRACT, '')).not.toBe(storyPromptOf(`${STORY_ASK_CONTRACT} `, ''))
  expect(storyPromptOf.length).toBe(2)
  const source = String(storyPromptOf) + String(storySystemPrompt)
  expect(/\$\.|Date|random|process\./.test(source)).toBe(false)
  expect(storySystemPrompt()).toContain('Showrunner')
  expect(storySystemPrompt()).toContain('Continuity')
  expect(STORY_PROMPT_V).toBe(5)
  expect(STORY_TOKEN_CAP).toBe(1400)
  const prompt = storyPromptOf(STORY_ASK_CONTRACT, '')
  for (const rule of ['seeds', 'work', 'homage', 'lyrics', 'surprise', 'past', 'kind']) {
    expect(prompt.toLowerCase(), rule).toContain(rule)
  }
})

test('SH2b each text field fails with its own reason word, and the retry note states that field\'s rule', () => {
  const cases: [string, (r: Record<string, any>) => void, string][] = [
    ['summary', r => (r.summary = 'a'.repeat(81)), '80'],
    ['thread', r => (r.thread = 'a'.repeat(49)), '48'],
    ['line', r => (r.beats[0].line = 'a'.repeat(141)), '140'],
    ['short', r => (r.beats[0].short = 'a'.repeat(49)), '48'],
    ['newcomer_kind', r => (r.newcomers[0].kind = 'Tinker!'), '16'],
    ['trait', r => (r.newcomers[0].trait = 'a'.repeat(49)), '48'],
    ['gist', r => (r.interpretations = [{ current: 'busy', gist: 'a damn gist' }]), '48'],
    ['want', r => (r.wants = ['a'.repeat(49)]), '48'],
  ]
  for (const [word, change, limit] of cases) {
    const r = word === 'newcomer_kind' || word === 'trait' ? newcomerReply() : reply()
    change(r)
    expect(why(r), word).toBe(word)
    const note = storyRetryNote(word)
    expect(note, word).toContain(`"${word}"`)
    expect(note, word).toContain(limit)
    expect(note, word).toMatch(/^[\x20-\x7e]+$/)
  }
  expect(new Set(cases.map(([word]) => storyRetryNote(word))).size).toBe(cases.length)
  expect(storyRetryNote('beats')).toBe('An earlier attempt failed the "beats" check. Reply with only the JSON object and keep to every rule.')
  expect(storyRetryNote('Not A Word')).toContain('"shape"')
})

test('SH6b the prompt shows a kit the check admits and asks for a short gist', () => {
  const prompt = storyPromptOf(STORY_ASK_CONTRACT, '')
  const example = /A kit looks like (\{[^}]*\})/.exec(prompt)?.[1]
  expect(example).toBeDefined()
  expect(storyKitJson(JSON.parse(example!))).toBeDefined()
  expect(prompt).toContain('never under a "slots" key')
  expect(prompt).toContain('"gist":<a short phrase of about 6 words, up to 48 characters>')
})

// ---- the drawn sprite (chunk 3.17) ----

// The newcomer reply with `sprites` added to its newcomers, one each (undefined for none), and the newcomers as validated.
const newcomersWith = (...sprites: unknown[]) => {
  const r = newcomerReply()
  const base = r.newcomers[0]
  r.newcomers = sprites.map((sprite, i) => ({ ...base, ref: `n${i + 1}`, ...(sprite === undefined ? {} : { sprite }) }))
  const checked = check(r)

  return checked.ok ? checked.reply.newcomers : []
}
const spriteVector = (name: string) => JSON.parse(STORY_SPRITE_VECTORS.find(one => one[0] === name)![1])

test('SP1 the validator keeps each valid sprite of the contract and drops each broken one', () => {
  for (const [name, json, outcome] of STORY_SPRITE_VECTORS) {
    const raw = JSON.parse(json)
    const kept = newcomersWith(raw)[0]?.sprite
    const want = outcome === 'kept' ? { frames: raw.frames ?? 1, h: raw.h, rows: raw.rows, w: raw.w } : undefined
    expect(kept, name).toEqual(want)
  }
})

test('SP2 a dropped sprite keeps the newcomer and its kit, and only the first carrying one may keep it', () => {
  const good = spriteVector('a plain picture')
  const bad = spriteVector('a stock sprite frame')
  const plain = newcomersWith(undefined)[0]!
  expect(plain.kit).toBeDefined()
  expect(newcomersWith(bad)).toEqual([plain])
  expect(newcomersWith(undefined, good, good).map(n => n.sprite !== undefined)).toEqual([false, true, false])
  expect(newcomersWith(bad, good).map(n => n.sprite !== undefined)).toEqual([false, false])
  expect(newcomersWith(bad, good).map(n => n.kit)).toEqual([plain.kit, plain.kit])
})

test('SP1b the prompt describes the sprite and its limits', () => {
  const prompt = storyPromptOf(STORY_ASK_CONTRACT, '')
  for (const part of ['"sprite"', '6 to 16', 'k=ink', 'fifth', 'letters']) {
    expect(prompt, part).toContain(part)
  }
})

// ---- the ring ----

const ring = (value: unknown) => (value as { ring: { id: string }[] }).ring
const entryOf = (id: string, text = 'x') => ({ ...reply(), id, summary: text })

test('SH7 the ring keeps 3, newest last, and the whole value stays within 16 KiB; the contract round-trips', () => {
  const prev = { v: 1, ring: [JSON.parse(STORY_DECLINED_CONTRACT)] }
  expect(JSON.stringify(ringWith(prev, reply()))).toBe(STORY_RING_CONTRACT)
  let value: unknown
  for (const id of ['a00000000000a', 'a00000000000b', 'a00000000000c', 'a00000000000d']) {
    value = ringWith(value, entryOf(id))
  }
  expect(ring(value).map(e => e.id)).toEqual(['a00000000000b', 'a00000000000c', 'a00000000000d'])
  // Big entries push the oldest out until the value fits.
  const fat = (id: string) => ({ ...reply(), id, wants: Array.from({ length: 8 }, () => 'w'.repeat(48)), summary: 's'.repeat(80) })
  let big: unknown
  for (const id of ['a0000000000a1', 'a0000000000a2', 'a0000000000a3']) {
    big = ringWith(big, { ...fat(id), interpretations: Array.from({ length: 8 }, () => ({ current: 'busy', gist: 'g'.repeat(48) })), beats: Array.from({ length: 4 }, () => ({ ...reply().beats[0], line: 'l'.repeat(140) })) })
  }
  expect(new TextEncoder().encode(JSON.stringify(big)).length).toBeLessThanOrEqual(STORY_RING_MAX_BYTES)
  expect(ring(big).at(-1)?.id).toBe('a0000000000a3')
  // One entry that alone does not fit is not written.
  expect(ringWith(value, { ...reply(), id: 'a00000000000e', summary: 'z'.repeat(20000) })).toBeUndefined()
  // A malformed previous value starts fresh; the same id is not kept twice.
  expect(ring(ringWith('junk', reply()))).toHaveLength(1)
  expect(ring(ringWith({ v: 9, ring: [reply()] }, entryOf('a00000000000f')))).toHaveLength(1)
  expect(ring(ringWith(ringWith(undefined, entryOf('a00000000000f')), entryOf('a00000000000f', 'again')))).toHaveLength(1)
})

// ---- the pinned files ----

test('SH0 the app files the mod may read and the daily cap', () => {
  expect([...APP_FILES]).toEqual(['flags.json', 'scope.json', 'story-ask.json'])
  expect(STORY_DAILY_CAP).toBe(3)
})

// ---- an engine to run it in ----

const MINUTE = 60_000
const db = new Map<string, unknown>()
const modelCalls: { system: string; prompt: string; maxTokens?: number }[] = []
const reads: string[] = []
let clk: MockClock
let flagsFile: string | undefined
const devLines: string[] = []
let devOn = false
let onSet: ((key: string) => void) | undefined
let usageUsd: number[] | 'throws' | undefined
let answer: (n: number, prompt: string) => { isAnswered: boolean; text?: string } = () => ({ isAnswered: true, text: STORY_REPLY_CONTRACT })
const ASK_PATH = '/home/jeb/Library/Application Support/Jeb/story-ask.json'
const copy = (value: unknown) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)))
const NONCE = /^[0-9a-f]{8}$/
const RIVAL = 'bbbbbbbb'
const DAY = '2026-05-28'

const rig = (on: any, entries: Record<string, unknown>, askFile: string | undefined, nowS = STORY_CONTRACT_AT + 10) => {
  db.clear()
  for (const [key, value] of Object.entries(entries)) {
    if (key === '__dev' || key === '__headless') {
      continue
    }
    db.set(key, copy(value))
  }
  modelCalls.length = 0
  reads.length = 0
  answer = () => ({ isAnswered: true, text: STORY_REPLY_CONTRACT })
  flagsFile = undefined
  onSet = undefined
  devLines.length = 0
  devOn = false
  usageUsd = undefined
  const clock = mock.clock(on, { now: nowS * 1000 })
  clk = clock
  mock.env(on, {
    HOME: '/home/jeb',
    JEB_VISITS: 'off',
    JEB_UNLOCKS: 'off',
    JEB_NEWS: 'null',
    ...(entries.__dev ? { JEB_DEV: '1' } : {}),
    ...(entries.__headless ? { JEB_STORY_HEADLESS: '1' } : {}),
  })
  on('ui.log', (_: any, e: any) => {
    devLines.push(String(e.text))

    return { value: undefined }
  })
  on('fs.read', (_: any, e: any) => {
    const path = (e as { path: string }).path
    reads.push(path)
    if (path === ASK_PATH && askFile !== undefined) {
      return { value: askFile }
    }
    if (path.endsWith('/flags.json') && flagsFile !== undefined) {
      return { value: flagsFile }
    }
    throw new Error(`ENOENT ${path}`)
  })
  on('store.get', (_: any, e: any) => ({ value: copy(db.get(e.key)) }))
  on('store.set', (_: any, e: any) => {
    db.set(e.key, copy(e.value))
    onSet?.(e.key)

    return { value: undefined }
  })
  on('state.set', (_: any, e: any, next: any) => next(e))
  on('tool.list', () => ({ value: [] }))
  on('command.list', () => ({ value: [] }))
  on('model.complete', (_: any, e: any) => {
    if (String(e.system ?? '') !== storySystemPrompt()) {
      return { value: { isAnswered: false, text: '' } }
    }
    modelCalls.push({ system: String(e.system), prompt: String(e.prompt), maxTokens: e.maxTokens })
    const made = answer(modelCalls.length, String(e.prompt))
    if ((made as any).throws) {
      throw new Error('timed out')
    }

    return { value: { ...made, usage: { input_tokens: 1, output_tokens: 1, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 } } }
  })
  on('ui.toast', () => ({ value: undefined }))
  on('audio.play', () => ({ value: undefined }))
  on('audio.speak', () => ({ value: { synthesizer: 'test' } }))
  on('command.register', () => ({ value: { command: 'jeb' } }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.id', () => ({ value: 'me' }))
  on('session.usage', () => {
    if (usageUsd === 'throws') {
      throw new Error('no ledger')
    }
    const usd = usageUsd?.shift()

    return { value: { startedAt: 0, context: {}, rateLimits: [], ...(usd === undefined ? {} : { cost: { usd } }) } }
  })
  on('session.root', () => ({ value: '/w/api' }))
  on('session.repo', () => ({ value: { root: '/w/api', remote: null, internal: false, name: null } }))
  on('agent.list', () => ({ value: [] }))
  on('tool.call', () => ({ result: {} }))
  on('prompt.submit', (_: any, e: any) => e)
  on('turn.start', (_: any, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', () => ({ text: '' }))
  on('session.end', (_: any, e: any) => ({ sessionId: e.sessionId }))

  return clock
}

const start = ($: any) => $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
const startHeadless = ($: any) => $.session.start({ cwd: '/', surface: 'print', isInteractive: false })
const settle = async () => {
  for (let i = 0; i < 6; i += 1) {
    await clk.advance(MINUTE)
  }
}
const taken = () => db.get('storyTaken') as { day: string; ids: string[] } | undefined
const ringNow = () => (db.get('story') as { v: number; ring: any[] } | undefined)?.ring
const BAD = JSON.stringify({ ...reply(), summary: 'a damn xylophonist' })

test('SP6 the model request allows 1400 tokens', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(modelCalls[0]?.maxTokens).toBe(1400)
})

test('SH1 each attempt takes one call from the day: 1 on a first-try success, 2 with a retry, and the 3-a-day cap stops the next', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(1)
  expect(taken()?.day).toBe(DAY)
  expect(taken()?.ids.length).toBe(1)
  expect(taken()?.ids[0]).toMatch(NONCE)
  expect(db.get('storyCalls')).toEqual({ day: DAY, n: 1 })
  expect(ringNow()?.map(e => e.id)).toEqual([ASK_ID])
})

test('SH1 a failed first attempt is retried: two reservations, two calls, the reply is written', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  answer = n => ({ isAnswered: true, text: n === 1 ? BAD : STORY_REPLY_CONTRACT })
  await start($)
  await settle()
  expect(modelCalls.length).toBe(2)
  expect(taken()?.ids.length).toBe(2)
  expect(db.get('storyCalls')).toEqual({ day: DAY, n: 2 })
  expect(ringNow()?.[0]?.beats).toBeDefined()
})

test('SH1 with one call left the retry is refused and nothing is written', { timeoutMs: 120_000 }, async ($, on) => {
  const ids = ['a0000001', 'a0000002']
  rig(on, { storyTaken: { day: DAY, ids }, storyCalls: { day: DAY, n: 2 } }, STORY_ASK_CONTRACT)
  answer = () => ({ isAnswered: true, text: BAD })
  await start($)
  await settle()
  expect(modelCalls.length).toBe(1)
  expect(taken()?.ids.length).toBe(STORY_DAILY_CAP)
  expect(ringNow()).toBeUndefined()
})

test('SH1 with none left no call is made', { timeoutMs: 120_000 }, async ($, on) => {
  const ids = ['a0000001', 'a0000002', 'a0000003']
  rig(on, { storyTaken: { day: DAY, ids }, storyCalls: { day: DAY, n: 3 } }, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(ringNow()).toBeUndefined()
})

test('SH1 a new day starts the count over', { timeoutMs: 120_000 }, async ($, on) => {
  const ids = ['a0000001', 'a0000002', 'a0000003']
  rig(on, { storyTaken: { day: '2026-05-27', ids }, storyCalls: { day: '2026-05-27', n: 3 } }, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(1)
  expect(taken()?.day).toBe(DAY)
  expect(taken()?.ids.length).toBe(1)
})

test('SH2 the retry prompt adds only the reason word, never the rejected text', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  answer = n => ({ isAnswered: true, text: n === 1 ? BAD : STORY_REPLY_CONTRACT })
  await start($)
  await settle()
  expect(modelCalls.length).toBe(2)
  const [first, second] = [modelCalls[0]!.prompt, modelCalls[1]!.prompt]
  expect(first).toBe(storyPromptOf(STORY_ASK_CONTRACT, ''))
  expect(second).toBe(storyPromptOf(STORY_ASK_CONTRACT, storyRetryNote('summary')))
  expect(second.startsWith(first)).toBe(true)
  expect(second).not.toContain('xylophonist')
})

test('SH3 a timeout writes no `story`', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  answer = () => ({ isAnswered: false, throws: true } as any)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(1)
  expect(db.has('story')).toBe(false)
})

test('SH4 a refusal writes no `story`', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  answer = () => ({ isAnswered: false, text: '' })
  await start($)
  await settle()
  expect(modelCalls.length).toBe(1)
  expect(db.has('story')).toBe(false)
})

test('SH5 two failed checks write a declined entry for that ask', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  answer = () => ({ isAnswered: true, text: BAD })
  await start($)
  await settle()
  expect(modelCalls.length).toBe(2)
  expect(ringNow()).toEqual([{ declined: true, id: ASK_ID, v: 1 }])
  expect(JSON.stringify(ringNow()?.[0])).toBe(STORY_DECLINED_CONTRACT.replace('a00000000000c', ASK_ID))
})

test('SH10 with JEB_DEV a failed check logs its field and the outcome; the retry prompt never carries them', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true }, STORY_ASK_CONTRACT)
  answer = () => ({ isAnswered: true, text: BAD })
  await start($)
  await settle()
  const story = devLines.filter(line => line.startsWith('jeb story:'))
  expect(story[0]).toBe(`jeb story: ask ${ASK_ID} attempt 1: failed summary at summary: "a damn xylophonist"`)
  expect(story[1]).toContain('attempt 2: failed summary at summary')
  expect(story[2]).toBe(`jeb story: ask ${ASK_ID} declined after 2 failed checks`)
  expect(modelCalls[1]!.prompt).not.toContain('xylophonist')
  expect(modelCalls[1]!.prompt).not.toContain('at summary')
})

test('SH10 a reply that passes logs its outcome', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true }, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(devLines.some(line => line.startsWith(`jeb story: ask ${ASK_ID} replied (`))).toBe(true)
})

test('SH10 without JEB_DEV nothing is logged, and the ask still runs as before', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  answer = () => ({ isAnswered: true, text: BAD })
  await start($)
  await settle()
  expect(devLines.length).toBe(0)
  expect(ringNow()).toEqual([{ declined: true, id: ASK_ID, v: 1 }])
})

test('SH8 no ask file means no call', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, undefined)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(0)
})

test('SH8 an ask past its ttl means no call and no claim', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT, STORY_CONTRACT_AT + 720)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(db.has('story')).toBe(false)
  expect(db.has('storyTaken')).toBe(false)
})

test('SH8 an ask stamped days ahead (a dev time skip) means no call and no claim', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT, STORY_CONTRACT_AT - 3 * 86_400)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(db.has('story')).toBe(false)
  expect(db.has('storyTaken')).toBe(false)
})

test('SH11 with JEB_DEV and JEB_STORY_HEADLESS a non-interactive session runs the ask once at start', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true, __headless: true }, STORY_ASK_CONTRACT)
  await startHeadless($)
  expect(modelCalls.length).toBe(1)
  expect(ringNow()?.map(e => e.id)).toEqual([ASK_ID])
  expect(devLines.some(line => line.includes(`ask ${ASK_ID} replied`))).toBe(true)
})

test('SH11 without JEB_DEV the headless switch does nothing', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __headless: true }, STORY_ASK_CONTRACT)
  await startHeadless($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(db.has('storyTaken')).toBe(false)
})

test('SH11 JEB_DEV alone does not run the ask in a non-interactive session', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true }, STORY_ASK_CONTRACT)
  await startHeadless($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(db.has('storyTaken')).toBe(false)
})

test('SH11 a non-interactive session alone does not run the ask', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  await startHeadless($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(db.has('storyTaken')).toBe(false)
})

test('SH11 a headless run still honours the app having Creative drops off', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true, __headless: true }, STORY_ASK_CONTRACT)
  flagsFile = '{"creativeDrops":false}'
  await startHeadless($)
  expect(modelCalls.length).toBe(0)
  expect(reads).not.toContain(ASK_PATH)
})

test('SH8 the app having Creative drops off means the ask file is not even read', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  flagsFile = '{"creativeDrops":false}'
  await start($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(reads).not.toContain(ASK_PATH)
})

test('SH9 an ask already in the ring is not asked again', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { story: { v: 1, ring: [JSON.parse(STORY_DECLINED_CONTRACT.replace('a00000000000c', ASK_ID))] } }, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(0)
})

test('SH9 an ask already claimed by another session is not asked again', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { storyTaken: { day: DAY, ids: [], claims: [{ ask: ASK_ID, by: RIVAL }] } }, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(db.has('story')).toBe(false)
})

test('SH9 two sessions on one ask make one call: the second finds the first one\'s reply', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(modelCalls.length).toBe(1)
  // Another session starts on the same store.
  await start($)
  await settle()
  expect(modelCalls.length).toBe(1)
  expect(ringNow()).toHaveLength(1)
})

test('SH9 a claim that is not this session\'s after the write is read back makes no call', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  let isFirst = true
  onSet = key => {
    if (key === 'storyTaken' && isFirst) {
      isFirst = false
      db.set('storyTaken', { day: DAY, ids: [], claims: [{ ask: ASK_ID, by: RIVAL }] })
    }
  }
  await start($)
  await settle()
  expect(modelCalls.length).toBe(0)
  expect(db.has('story')).toBe(false)
})

test('GD1 only flags.json and story-ask.json are read, and the ask file only when Creative is on', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(reads).toContain(ASK_PATH)
  for (const path of reads) {
    expect(/\/(flags|scope|story-ask)\.json$/.test(path), path).toBe(true)
  }
})

// ---- the dev trace (3.14 step 8b) ----

const traceNow = () => (db.get('devStoryTrace') as { v: number; events: Record<string, unknown>[] } | undefined)?.events
const kinds = () => traceNow()?.map(e => e.ev)

test('TR1 traceWith keeps the newest 20 events within 8 KiB and cuts text values to 80 characters', () => {
  let saved: unknown
  for (let i = 0; i < 50; i += 1) {
    saved = traceWith(saved, { t: i, ev: 'attempt', ask: ASK_ID, value: 'x'.repeat(500) })
  }
  const events = (saved as { events: Record<string, unknown>[] }).events
  expect(STORY_TRACE_MAX).toBe(20)
  expect(STORY_TRACE_MAX_BYTES).toBe(8192)
  expect(events.length).toBeLessThanOrEqual(20)
  expect(new TextEncoder().encode(JSON.stringify(saved)).length).toBeLessThanOrEqual(8192)
  expect(events[events.length - 1]!.t).toBe(49)
  expect(String(events[0]!.value).length).toBe(80)
  expect(traceWith('junk', { t: 1, ev: 'seen' })).toEqual({ v: 1, events: [{ t: 1, ev: 'seen' }] })
})

test('TR1 a skip repeating the newest event for the same ask, or in-ring right after its outcome, is not added', () => {
  const once = traceWith(undefined, { t: 1, ev: 'skip', ask: ASK_ID, why: 'in-ring' })
  expect(traceWith(once, { t: 2, ev: 'skip', ask: ASK_ID, why: 'in-ring' })).toEqual(once)
  expect((traceWith(once, { t: 2, ev: 'skip', ask: ASK_ID, why: 'claimed' }) as any).events).toHaveLength(2)
  const replied = traceWith(undefined, { t: 1, ev: 'outcome', ask: ASK_ID, result: 'replied' })
  expect(traceWith(replied, { t: 2, ev: 'skip', ask: ASK_ID, why: 'in-ring' })).toEqual(replied)
  const seen = traceWith(undefined, { t: 1, ev: 'seen', ask: ASK_ID })
  expect((traceWith(seen, { t: 2, ev: 'seen', ask: ASK_ID }) as any).events).toHaveLength(2)
})

test('TR2 askReasonOf tells no ask, expired, ahead and bad apart, and is undefined for a usable ask', () => {
  expect(askReasonOf(undefined, STORY_CONTRACT_AT)).toBe('no-ask')
  expect(askReasonOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT + 10)).toBeUndefined()
  expect(askReasonOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT + 720)).toBe('expired')
  expect(askReasonOf(STORY_ASK_CONTRACT, STORY_CONTRACT_AT - 3 * 86_400)).toBe('ahead')
  expect(askReasonOf('not json', STORY_CONTRACT_AT)).toBe('bad')
  expect(askReasonOf(JSON.stringify({ ...JSON.parse(STORY_ASK_CONTRACT), slot: 'noon' }), STORY_CONTRACT_AT)).toBe('bad')
})

test('TR3 with JEB_DEV a run traces seen, claim, the attempt and the outcome, under the salted session key', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true }, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(kinds()).toEqual(['seen', 'claim', 'attempt', 'outcome'])
  const [seen, , attempt, outcome] = traceNow()!
  expect(seen).toMatchObject({ ask: ASK_ID, slot: 'am' })
  expect(attempt).toMatchObject({ ask: ASK_ID, n: 1, ok: true, bytes: new TextEncoder().encode(STORY_REPLY_CONTRACT).length })
  expect(typeof attempt!.ms).toBe('number')
  expect(outcome).toMatchObject({ ask: ASK_ID, result: 'replied' })
  for (const e of traceNow()!) {
    expect(typeof e.t).toBe('number')
    expect(e.s).not.toBe('me')
  }
  expect(JSON.stringify(db.get('devStoryTrace'))).not.toContain('"me"')
})

test('TR3 two failed checks trace each attempt with its reason, field and shortened value, then a decline', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true }, STORY_ASK_CONTRACT)
  answer = () => ({ isAnswered: true, text: BAD })
  await start($)
  await settle()
  expect(kinds()).toEqual(['seen', 'claim', 'attempt', 'attempt', 'outcome'])
  const events = traceNow()!
  expect(events[2]).toMatchObject({ n: 1, ok: false, why: 'summary', field: 'summary', value: 'a damn xylophonist' })
  expect(events[3]).toMatchObject({ n: 2, ok: false, why: 'summary' })
  expect(events[4]).toMatchObject({ result: 'declined' })
})

test('TR3 a timeout traces the outcome only, and the next check finds the ask still claimed', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true }, STORY_ASK_CONTRACT)
  answer = () => ({ throws: true }) as any
  await start($)
  await settle()
  expect(kinds()).toEqual(['seen', 'claim', 'outcome', 'skip'])
  expect(traceNow()![2]).toMatchObject({ result: 'none' })
  expect(traceNow()![3]).toMatchObject({ ask: ASK_ID, why: 'claimed' })
})

test('TR4 without JEB_DEV no trace is written', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, {}, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(ringNow()?.map(e => e.id)).toEqual([ASK_ID])
  expect(db.has('devStoryTrace')).toBe(false)
})

test('TR5 no ask file writes no trace', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true }, undefined)
  await start($)
  await settle()
  await settle()
  expect(db.has('devStoryTrace')).toBe(false)
})

test('TR5 an ask in the ring traces one skip however many checks see it', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true, story: { v: 1, ring: [JSON.parse(STORY_DECLINED_CONTRACT.replace('a00000000000c', ASK_ID))] } }, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  // Ten minutes of checks in all: still inside the ask's twelve.
  await clk.advance(4 * MINUTE)
  expect(traceNow()).toHaveLength(1)
  expect(traceNow()![0]).toMatchObject({ ev: 'skip', ask: ASK_ID, why: 'in-ring' })
})

test('TR5 an expired ask traces its reason once', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true }, STORY_ASK_CONTRACT, STORY_CONTRACT_AT + 720)
  await start($)
  await settle()
  expect(traceNow()?.map(e => e.why)).toEqual(['expired'])
})

test('TR5 an ask claimed elsewhere traces its reason once', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true, storyTaken: { day: DAY, ids: [], claims: [{ ask: ASK_ID, by: RIVAL }] } }, STORY_ASK_CONTRACT)
  await start($)
  await settle()
  expect(traceNow()?.map(e => e.why)).toEqual(['claimed'])
})

test('TR6 a headless run traces the session cost delta around the ask', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true, __headless: true }, STORY_ASK_CONTRACT)
  usageUsd = [0.01, 0.0125]
  await startHeadless($)
  expect(kinds()).toEqual(['seen', 'claim', 'attempt', 'outcome', 'cost'])
  expect(traceNow()![4]).toMatchObject({ ask: ASK_ID, usd: 0.0025 })
})

test('TR6 a headless run whose usage cannot be read still runs the ask and traces no cost', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true, __headless: true }, STORY_ASK_CONTRACT)
  usageUsd = 'throws'
  await startHeadless($)
  expect(ringNow()?.map(e => e.id)).toEqual([ASK_ID])
  expect(kinds()).toEqual(['seen', 'claim', 'attempt', 'outcome'])
})

test('TR6 a headless run with Creative drops off traces why nothing ran', { timeoutMs: 120_000 }, async ($, on) => {
  rig(on, { __dev: true, __headless: true }, STORY_ASK_CONTRACT)
  flagsFile = '{"creativeDrops":false}'
  await startHeadless($)
  expect(traceNow()?.map(e => [e.ev, e.why])).toEqual([['skip', 'drops-off']])
  expect(reads).not.toContain(ASK_PATH)
})
