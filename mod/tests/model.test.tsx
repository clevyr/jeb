import { expect, test } from 'claude-code/testing'
import type { EngineInterface } from 'claude-code'

import { askModel, DEFAULT_MODEL, MODEL_TIMEOUT_MS } from '../hooks/signals'
import type { ModelAsk } from '../hooks/signals'

// askModel is the mod's one model call, for any model and effort. Tested by what a fake
// host is asked (the request) and what the call returns.

type Reply = { isAnswered: true; text: string } | { isAnswered: false; reason: string } | Error

const host = (replies: Reply[]) => {
  const requests: Record<string, unknown>[] = []
  const $ = {
    model: {
      complete: async (request: Record<string, unknown>) => {
        requests.push(request)
        const reply = replies.shift() ?? { isAnswered: false, reason: 'api-error' }
        if (reply instanceof Error) {
          throw reply
        }

        return reply
      },
    },
  } as unknown as EngineInterface

  return { $, requests }
}

const ask = (over: Partial<ModelAsk<string>> = {}): ModelAsk<string> => ({
  model: 'sonnet',
  system: 'sys',
  prompt: note => `ask${note}`,
  maxTokens: 300,
  check: text => (text === 'good' ? { ok: true, value: text } : { ok: false, why: 'format' }),
  retryNote: why => ` (retry: ${why})`,
  ...over,
})

const always = async () => true

test('MC1 the model and effort reach the request as given, with the default timeout', async () => {
  const h = host([{ isAnswered: true, text: 'good' }])
  expect(await askModel(h.$, ask({ model: 'claude-opus-5-5', effort: 'high' }), always)).toBe('good')
  expect(h.requests).toEqual([{ model: 'claude-opus-5-5', effort: 'high', system: 'sys', prompt: 'ask', maxTokens: 300, timeoutMs: MODEL_TIMEOUT_MS }])
})

test('MC2 no effort means no effort field, so the model uses its own; the default model is haiku', async () => {
  const h = host([{ isAnswered: true, text: 'good' }])
  await askModel(h.$, ask({ model: DEFAULT_MODEL, timeoutMs: 5000 }), always)
  expect(DEFAULT_MODEL).toBe('haiku')
  expect(h.requests[0]).toEqual({ model: 'haiku', system: 'sys', prompt: 'ask', maxTokens: 300, timeoutMs: 5000 })
})

test('MC3 a failed check retries once with only the fixed reason word, then gives up', async () => {
  const h = host([
    { isAnswered: true, text: 'bad secret text' },
    { isAnswered: true, text: 'still bad' },
  ])
  expect(await askModel(h.$, ask(), always)).toBeUndefined()
  expect(h.requests.map(request => request.prompt)).toEqual(['ask', 'ask (retry: format)'])
})

test('MC4 a refusal, a thrown error or no budget ends with nothing and no further call', async () => {
  const refused = host([{ isAnswered: false, reason: 'api-error' }, { isAnswered: true, text: 'good' }])
  expect(await askModel(refused.$, ask(), always)).toBeUndefined()
  expect(refused.requests.length).toBe(1)

  const thrown = host([new Error('model not allowed'), { isAnswered: true, text: 'good' }])
  expect(await askModel(thrown.$, ask({ model: 'not-a-model' }), always)).toBeUndefined()
  expect(thrown.requests.length).toBe(1)

  const broke = host([{ isAnswered: true, text: 'good' }])
  expect(await askModel(broke.$, ask(), async () => false)).toBeUndefined()
  expect(broke.requests).toEqual([])
})

test('MC5 each attempt reserves its own call from the budget', async () => {
  const h = host([{ isAnswered: true, text: 'bad' }, { isAnswered: true, text: 'good' }])
  let reserved = 0
  expect(await askModel(h.$, ask(), async () => ((reserved += 1), true))).toBe('good')
  expect(reserved).toBe(2)
})
