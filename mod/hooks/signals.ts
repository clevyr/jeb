import type { EngineInterface, ModelEffort } from 'claude-code'

import type { Farm } from '../types'
import type { Area, AreaInput } from './areas'
import { AREA_TOKEN_CAP, areaPromptOf, areaRetryNote, areaSystemPrompt, parseAreaReply, validateAreaReply } from './areas'
import { RIPE } from './crops'
import { seasonOfMonth } from './offline'
import type { Drop, DropCtx, PromptInput } from './surprise'
import { parseReply, promptOf, retryNote, systemPrompt, tokenCap, validateDrop } from './surprise'

// What the creative drops ask of the host, and nothing else: one Haiku
// completion, built from Jeb's own farm and his past summaries. Nothing from the
// user's setup (servers, tools, commands) is read. The call is wrapped (try/catch,
// a timeout, a result check) and a failure sends the drop to the offline generator.
// `askModel` (below) is the only function that touches `$.model`; `askHaiku`
// (the drops) and `askHaikuArea` (the areas) call it, so it is the whole surface
// the guardrails apply to.

export const MODEL_TIMEOUT_MS = 20_000

// ---- the model ----

// What the model is sent, from the farm: numbers, the model's own past
// summaries, and the level. Never session content.
export const promptInputOf = (
  farm: Pick<Farm, 'crops' | 'shelf' | 'upgrades' | 'unlocks' | 'creative'>,
  now: Date,
  slot: number,
  level: number,
  recent: readonly string[],
  isArcOpen: boolean,
): PromptInput => {
  const arc = farm.creative.arc
  const ripe: Record<string, number> = {}
  for (const crop of ['tobacco', 'corn', 'apples'] as const) {
    ripe[crop] = farm.crops[crop].filter(stage => stage >= RIPE).length
  }

  return {
    now,
    slot,
    level,
    season: seasonOfMonth(now.getMonth()),
    farm: { jars: farm.shelf.appleCinnamon, ripe, upgrades: farm.upgrades.length, unlocks: farm.unlocks.length },
    recent,
    arc: arc && !isArcOpen ? { name: arc.name, step: arc.at, of: arc.steps.length } : null,
    isArcOpen,
    artIds: farm.creative.art.map(art => art.id),
    total: farm.creative.total,
  }
}

// ---- the one model call ----

// The model every call uses unless told otherwise. A user setting may choose
// another model and effort later; until then this is the only default.
export const DEFAULT_MODEL = 'haiku'

// One model request, of any model and effort, with its own checks. `model` is an
// alias (`haiku`) or a full model id, resolved and allowlist-checked by the host;
// `effort` left out means the model's own default. `prompt` gets the retry note
// ('' on the first attempt); `check` turns the reply text into a value or names
// the failed check with a fixed word, and `retryNote` turns that word into the
// note for the retry.
export type ModelAsk<T> = {
  model: string
  effort?: ModelEffort
  system: string
  prompt: (note: string) => string
  maxTokens: number
  timeoutMs?: number
  check: (text: string) => { ok: true; value: T } | { ok: false; why: string }
  retryNote: (why: string) => string
}

// Asks a model: one call, and one retry if the reply fails its check (the retry
// says which check, a fixed word, and never repeats the rejected text). `reserve`
// takes a call from the caller's own budget and says whether there was one; a
// refusal, an error, a denial or no budget ends it with nothing, and the caller
// falls back to its offline writer. This is the only function in the mod that
// calls the model.
export async function askModel<T>(
  $: EngineInterface,
  ask: ModelAsk<T>,
  reserve: () => Promise<boolean>,
): Promise<T | undefined> {
  let note = ''
  for (let attempt = 0; attempt < 2; attempt += 1) {
    let isReserved = false
    try {
      isReserved = await reserve()
    } catch {
      isReserved = false
    }
    if (!isReserved) {
      return undefined
    }
    try {
      const reply = await $.model.complete({
        model: ask.model,
        ...(ask.effort ? { effort: ask.effort } : {}),
        system: ask.system,
        prompt: ask.prompt(note),
        maxTokens: ask.maxTokens,
        timeoutMs: ask.timeoutMs ?? MODEL_TIMEOUT_MS,
      })
      if (!reply || reply.isAnswered !== true) {
        return undefined
      }
      const checked = ask.check(String(reply.text ?? ''))
      if (checked.ok) {
        return checked.value
      }
      note = ask.retryNote(checked.why)
    } catch {
      return undefined
    }
  }

  return undefined
}

// Asks the default model for a surprise, through `askModel`.
export async function askHaiku(
  $: EngineInterface,
  input: PromptInput,
  ctx: DropCtx,
  reserve: () => Promise<boolean>,
): Promise<Drop | undefined> {
  return askModel<Drop>(
    $,
    {
      model: DEFAULT_MODEL,
      system: systemPrompt(input.level),
      prompt: note => promptOf(input, note),
      maxTokens: tokenCap(input.level),
      check: text => {
        const checked = validateDrop(parseReply(text), ctx)
        return checked.ok ? { ok: true, value: checked.drop } : { ok: false, why: checked.why }
      },
      retryNote,
    },
    reserve,
  )
}

// Asks the default model to write an area (its lore and beats) around the
// choices the code made, and nothing else: the prompt is the choices, the
// profile's enums and the bible (see `areaPromptOf`). Through `askModel`, with
// each attempt reserved from the areas' own budget, so a failure means the
// caller writes the offline area.
export async function askHaikuArea(
  $: EngineInterface,
  input: AreaInput,
  reserve: () => Promise<boolean>,
): Promise<Area | undefined> {
  return askModel<Area>(
    $,
    {
      model: DEFAULT_MODEL,
      system: areaSystemPrompt(),
      prompt: note => areaPromptOf(input, note),
      maxTokens: AREA_TOKEN_CAP,
      check: text => {
        const checked = validateAreaReply(parseAreaReply(text), input)
        return checked.ok ? { ok: true, value: checked.area } : { ok: false, why: checked.why }
      },
      retryNote: areaRetryNote,
    },
    reserve,
  )
}
