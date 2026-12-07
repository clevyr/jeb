import { expect, test } from 'claude-code/testing'

import { sealDirectory, sealText } from '../hooks/slack-dir'
import { aesGcmOpen, aesGcmSeal, hkdfSha256, p256Public, p256Shared } from '../hooks/slack-crypto'
import { SLACKDIR_VECTOR } from './fixtures/slackdir-vector'

// The seal behind the desktop's Slack Whitelist picker, tested by return value and
// against the vector the desktop's own test opens. Names and IDs here are placeholders.

const vector = JSON.parse(SLACKDIR_VECTOR) as {
  reqId: string
  app: { privateRaw: string; publicX963: string }
  mod: { privateRaw: string; publicX963: string }
  iv: string
  plaintext: string
  expected: { epk: string; iv: string; ct: string }
}
const REQ = '0123456789abcdef0123456789abcdef'

const unb64 = (text: string) => Uint8Array.from(atob(text), ch => ch.charCodeAt(0))
const b64 = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes))
const b64url = (bytes: Uint8Array) => b64(bytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')

// What the app does: derive the key from its private scalar and the stored epk, then open ct.
const openSealed = async (sealed: { epk: string; iv: string; ct: string }, reqId: string, appPriv: string = vector.app.privateRaw) => {
  const text = new TextEncoder()
  const key = await hkdfSha256(p256Shared(unb64(appPriv), unb64(sealed.epk)), text.encode(reqId), text.encode('jeb slackdir v1'))
  const plain = aesGcmOpen(key, unb64(sealed.iv), unb64(sealed.ct))

  return plain === undefined ? undefined : new TextDecoder().decode(plain)
}

const hex = (text: string) => Uint8Array.from(text.match(/../g) ?? [], pair => parseInt(pair, 16))
const toHex = (bytes: Uint8Array) => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('')

test('SD3a the primitives match published vectors', async () => {
  // RFC 5903, section 8.1: the 256-bit random ECP group
  const i = hex('c88f01f510d9ac3f70a292daa2316de544e9aab8afe84049c62a9c57862d1433')
  const r = hex('c6ef9c5d78ae012a011164acb397ce2088685d8f06bf9be0b283ab46476bee53')
  const gi = p256Public(i)
  const gr = p256Public(r)
  expect(toHex(gi.subarray(1, 33))).toBe('dad0b65394221cf9b051e1feca5787d098dfe637fc90b9ef945d0c3772581180')
  expect(toHex(gi.subarray(33))).toBe('5271a0461cdb8252d61f1c456fa3e59ab1f45b33accf5f58389e0577b8990bb3')
  expect(toHex(gr.subarray(1, 33))).toBe('d12dfb5289c8d4f81208b70270398c342296970a0bccb74c736fc7554494bf63')
  const shared = 'd6840f6b42f6edafd13116e0e12565202fef8e9ece7dce03812464d04b9442de'
  expect(toHex(p256Shared(i, gr))).toBe(shared)
  expect(toHex(p256Shared(r, gi))).toBe(shared)
  // a point that is not on the curve is refused
  const off = Uint8Array.from(gr)
  off[64] ^= 1
  expect(() => p256Shared(i, off)).toThrow()
  expect(() => p256Shared(i, gr.subarray(0, 64))).toThrow()
  // RFC 5869, test case 1, first block
  const okm = await hkdfSha256(hex('0b'.repeat(22)), hex('000102030405060708090a0b0c'), hex('f0f1f2f3f4f5f6f7f8f9'))
  expect(toHex(okm)).toBe('3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf')
  // AES-256-GCM, McGrew and Viega's test case 14
  const zeros = new Uint8Array(16)
  const sealed = aesGcmSeal(new Uint8Array(32), new Uint8Array(12), zeros)
  expect(toHex(sealed)).toBe('cea7403d4d606b6e074ec5d3baf39d18' + 'd0d1c8a799996bf0265b98b5d48ab919')
  expect(toHex(aesGcmOpen(new Uint8Array(32), new Uint8Array(12), sealed)!)).toBe(toHex(zeros))
  const flipped = Uint8Array.from(sealed)
  flipped[20] ^= 1
  expect(aesGcmOpen(new Uint8Array(32), new Uint8Array(12), flipped)).toBeUndefined()
  // a long, ragged message round-trips
  const key = hex('00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff')
  const plain = Uint8Array.from({ length: 1000 }, (_, n) => n % 251)
  expect(aesGcmOpen(key, hex('0102030405060708090a0b0c'), aesGcmSeal(key, hex('0102030405060708090a0b0c'), plain))).toEqual(plain)
})

test('SD3 sealDirectory gives the shared vector and the app can open it', async () => {
  const dir = JSON.parse(vector.plaintext) as { channels: [string, string][]; people: [string, string][]; more: boolean }
  const sealed = await sealDirectory(dir, unb64(vector.app.publicX963), vector.reqId, { priv: unb64(vector.mod.privateRaw), iv: unb64(vector.iv) })
  expect(sealed).toEqual(vector.expected)
  expect(await openSealed(sealed, vector.reqId)).toBe(vector.plaintext)
  // a fresh key pair and IV each time, and the wrong request id or key does not open it
  const a = await sealDirectory(dir, unb64(vector.app.publicX963), vector.reqId)
  const b = await sealDirectory(dir, unb64(vector.app.publicX963), vector.reqId)
  expect(a.epk).not.toBe(b.epk)
  expect(a.iv).not.toBe(b.iv)
  expect(await openSealed(a, vector.reqId)).toBe(vector.plaintext)
  expect(await openSealed(a, REQ)).toBeUndefined()
  expect(await openSealed(a, vector.reqId, vector.mod.privateRaw)).toBeUndefined()
  expect(unb64(a.epk).length).toBe(65)
  expect(unb64(a.iv).length).toBe(12)
  expect(unb64(a.ct).length).toBe(new TextEncoder().encode(vector.plaintext).length + 16)
  // a public key that is not a point of the curve is refused
  await expect(sealDirectory(dir, new Uint8Array(65).fill(4), REQ)).rejects.toBeDefined()
})

test('SD4 sealText seals the v2 plaintext, in the same envelope, and the app opens it with the same key; sealDirectory is sealText of the v1 text', async () => {
  const plain = JSON.stringify({ v: 2, lr: 3, lp: 'done', pg: 1, more: false, chan: [['C0EXAMPLE01', 'example-channel']], sq: 0 })
  const sealed = await sealText(plain, unb64(vector.app.publicX963), vector.reqId, { priv: unb64(vector.mod.privateRaw), iv: unb64(vector.iv) })
  expect(Object.keys(sealed).sort()).toEqual(['ct', 'epk', 'iv'])
  expect(await openSealed(sealed, vector.reqId)).toBe(plain)
  expect(await openSealed(sealed, REQ)).toBeUndefined()
  expect(unb64(sealed.ct).length).toBe(new TextEncoder().encode(plain).length + 16)
  // the same key, IV and text give the same bytes: sealDirectory of the vector's directory is sealText of its v1 plaintext
  const dir = JSON.parse(vector.plaintext) as { channels: [string, string][]; people: [string, string][]; more: boolean }
  const seam = { priv: unb64(vector.mod.privateRaw), iv: unb64(vector.iv) }
  expect(await sealText(vector.plaintext, unb64(vector.app.publicX963), vector.reqId, seam)).toEqual(await sealDirectory(dir, unb64(vector.app.publicX963), vector.reqId, seam))
  // a v2 text with a multi-byte name round-trips as UTF-8
  const wide = JSON.stringify({ v: 2, lr: 1, lp: 'done', pg: 1, more: false, chan: [['C0EXAMPLE02', 'exemple-café']], sq: 0 })
  expect(await openSealed(await sealText(wide, unb64(vector.app.publicX963), vector.reqId), vector.reqId)).toBe(wide)
  // a public key that is not a point of the curve is refused
  await expect(sealText(plain, new Uint8Array(65).fill(4), REQ)).rejects.toBeDefined()
})
