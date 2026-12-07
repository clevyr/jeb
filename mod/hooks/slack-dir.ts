import { aesGcmSeal, hkdfSha256, p256Public, p256Shared, randomScalar } from './slack-crypto'

// The seal for the Slack names (see docs/design/connectors.md, section 3.18): the
// channel and people names the desktop's Slack Whitelist picker shows are sealed for the
// app's one-off public key. Only the sealing half is kept here; the desktop opens the result
// with the system framework (see slack-crypto.ts).
// This module is pure and nothing here uses `$`.

export const NAME_MAX = 80
export const HKDF_INFO = 'jeb slackdir v1'

export type Directory = { channels: [string, string][]; people: [string, string][]; more: boolean }
export type Sealed = { epk: string; iv: string; ct: string }

const toBase64 = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes))

// Seals a text for the app: a one-off ECDH P-256 key pair, the shared secret
// with the app's public key (raw x963, 65 bytes), HKDF-SHA256 (salt: the request id as
// UTF-8, info HKDF_INFO) to a 256-bit AES-GCM key, and AES-GCM over the text (UTF-8) with a
// random 12-byte IV (primitives in slack-crypto.ts). `ct` is the ciphertext followed by
// the 16-byte tag; `epk` is the one-off public point. `seam` fixes the private scalar
// (32 bytes) and the IV for a test. Throws when appPub is not a point of the curve.
export const sealText = async (plain: string, appPub: Uint8Array, reqId: string, seam?: { priv?: Uint8Array; iv?: Uint8Array }): Promise<Sealed> => {
  const text = new TextEncoder()
  const priv = seam?.priv ?? randomScalar()
  const iv = seam?.iv ?? globalThis.crypto.getRandomValues(new Uint8Array(12))
  const key = await hkdfSha256(p256Shared(priv, appPub), text.encode(reqId), text.encode(HKDF_INFO))

  return { epk: toBase64(p256Public(priv)), iv: toBase64(iv), ct: toBase64(aesGcmSeal(key, iv, text.encode(plain))) }
}

// Seals the v1 directory (channels, people, more) the same way.
export const sealDirectory = (dir: Directory, appPub: Uint8Array, reqId: string, seam?: { priv?: Uint8Array; iv?: Uint8Array }): Promise<Sealed> =>
  sealText(JSON.stringify({ v: 1, channels: dir.channels, people: dir.people, more: dir.more }), appPub, reqId, seam)
