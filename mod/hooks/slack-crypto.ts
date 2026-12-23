// The primitives behind the Slack directory's seal (see slack-dir.ts and
// docs/design/connectors.md, section 3.18): ECDH on P-256, HKDF-SHA256 and AES-256-GCM,
// written out because a hooks module's crypto.subtle has only `digest` (no ECDH, HKDF or
// AES). They produce exactly what CryptoKit's P256.KeyAgreement, HKDF and AES.GCM do, so
// the desktop opens the result with the system framework; mod/tests/slack-dir.test.tsx
// pins them to a vector made with a standard implementation.
//
// Not constant-time. That is acceptable here: every key is made for one request and used
// once, nothing is ever answered to a party that could time it, and the output is a copy
// the app opens within ten minutes. This module is pure: no `$`, no file or store access.

const P = 0xffffffff00000001000000000000000000000000ffffffffffffffffffffffffn
const A = P - 3n
const B = 0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604bn
const N = 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551n
const GX = 0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296n
const GY = 0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5n

type Point = readonly [bigint, bigint] | null

const mod = (x: bigint) => ((x % P) + P) % P

const toBig = (bytes: Uint8Array) => bytes.reduce((acc, byte) => (acc << 8n) | BigInt(byte), 0n)
const toBytes = (value: bigint, length: number) => {
  const out = new Uint8Array(length)
  let rest = value
  for (let i = length - 1; i >= 0; i -= 1) {
    out[i] = Number(rest & 0xffn)
    rest >>= 8n
  }

  return out
}

// x^-1 mod P by the extended Euclid algorithm.
const invert = (x: bigint) => {
  let r0 = mod(x)
  let r1 = P
  let s0 = 1n
  let s1 = 0n
  while (r1 !== 0n) {
    const q = r0 / r1
    ;[r0, r1] = [r1, r0 - q * r1]
    ;[s0, s1] = [s1, s0 - q * s1]
  }

  return mod(s0)
}

const double = (pt: Point): Point => {
  if (pt === null || pt[1] === 0n) {
    return null
  }
  const lambda = mod((3n * pt[0] * pt[0] + A) * invert(2n * pt[1]))
  const x = mod(lambda * lambda - 2n * pt[0])

  return [x, mod(lambda * (pt[0] - x) - pt[1])]
}

const add = (p: Point, q: Point): Point => {
  if (p === null) {
    return q
  }
  if (q === null) {
    return p
  }
  if (p[0] === q[0]) {
    return p[1] === q[1] ? double(p) : null
  }
  const lambda = mod((q[1] - p[1]) * invert(q[0] - p[0]))
  const x = mod(lambda * lambda - p[0] - q[0])

  return [x, mod(lambda * (p[0] - x) - p[1])]
}

const multiply = (k: bigint, pt: Point): Point => {
  let out: Point = null
  for (let i = k.toString(2).length - 1; i >= 0; i -= 1) {
    out = double(out)
    if (((k >> BigInt(i)) & 1n) === 1n) {
      out = add(out, pt)
    }
  }

  return out
}

const isOnCurve = (x: bigint, y: bigint) => x < P && y < P && mod(y * y) === mod(x * x * x + A * x + B)

// A random private scalar, 32 bytes, in [1, n-1].
export const randomScalar = (): Uint8Array => {
  for (;;) {
    const bytes = globalThis.crypto.getRandomValues(new Uint8Array(32))
    const value = toBig(bytes)
    if (value >= 1n && value < N) {
      return bytes
    }
  }
}

// The public point of a private scalar as an uncompressed x963 point (0x04 || X || Y).
export const p256Public = (priv: Uint8Array): Uint8Array => {
  const point = multiply(toBig(priv), [GX, GY])
  if (point === null) {
    throw new Error('bad scalar')
  }

  return Uint8Array.from([4, ...toBytes(point[0], 32), ...toBytes(point[1], 32)])
}

// The ECDH shared secret (the X coordinate, 32 bytes) of a private scalar and a peer's
// uncompressed point. Throws when the point is not a point of the curve.
export const p256Shared = (priv: Uint8Array, peer: Uint8Array): Uint8Array => {
  if (peer.length !== 65 || peer[0] !== 4) {
    throw new Error('bad point')
  }
  const x = toBig(peer.subarray(1, 33))
  const y = toBig(peer.subarray(33, 65))
  const k = toBig(priv)
  const shared = isOnCurve(x, y) && k >= 1n && k < N ? multiply(k, [x, y]) : null
  if (shared === null) {
    throw new Error('bad point')
  }

  return toBytes(shared[0], 32)
}

const sha256 = async (data: Uint8Array) => new Uint8Array(await globalThis.crypto.subtle.digest('SHA-256', data))

const hmac = async (key: Uint8Array, data: Uint8Array) => {
  const block = key.length > 64 ? await sha256(key) : key
  const inner = new Uint8Array(64 + data.length)
  const outer = new Uint8Array(64 + 32)
  for (let i = 0; i < 64; i += 1) {
    const byte = block[i] ?? 0
    inner[i] = byte ^ 0x36
    outer[i] = byte ^ 0x5c
  }
  inner.set(data, 64)
  outer.set(await sha256(inner), 64)

  return sha256(outer)
}

// HKDF-SHA256 (RFC 5869), one output block: 32 bytes.
export const hkdfSha256 = async (ikm: Uint8Array, salt: Uint8Array, info: Uint8Array): Promise<Uint8Array> => {
  const prk = await hmac(salt, ikm)
  const message = new Uint8Array(info.length + 1)
  message.set(info)
  message[info.length] = 1

  return hmac(prk, message)
}

// ---- AES-256 (encrypt only) and GCM ----

const SBOX = (() => {
  const box = new Uint8Array(256)
  let p = 1
  let q = 1
  do {
    p = (p ^ (p << 1) ^ (p & 0x80 ? 0x1b : 0)) & 0xff
    q ^= q << 1
    q ^= q << 2
    q ^= q << 4
    q &= 0xff
    if (q & 0x80) {
      q ^= 0x09
    }
    const rot = (n: number) => ((q << n) | (q >> (8 - n))) & 0xff
    box[p] = q ^ rot(1) ^ rot(2) ^ rot(3) ^ rot(4) ^ 0x63
  } while (p !== 1)
  box[0] = 0x63

  return box
})()

const xtime = (x: number) => ((x << 1) ^ (x & 0x80 ? 0x1b : 0)) & 0xff

// The 15 round keys of a 32-byte key, 16 bytes each, flat.
const expandKey = (key: Uint8Array) => {
  const words = new Uint8Array(240)
  words.set(key)
  let rcon = 1
  for (let i = 8; i < 60; i += 1) {
    const t = words.slice((i - 1) * 4, i * 4)
    if (i % 8 === 0) {
      t.set([(SBOX[t[1] as number] as number) ^ rcon, SBOX[t[2] as number] as number, SBOX[t[3] as number] as number, SBOX[t[0] as number] as number])
      rcon = xtime(rcon)
    } else if (i % 8 === 4) {
      for (let j = 0; j < 4; j += 1) {
        t[j] = SBOX[t[j] as number] as number
      }
    }
    for (let j = 0; j < 4; j += 1) {
      words[i * 4 + j] = (words[(i - 8) * 4 + j] as number) ^ (t[j] as number)
    }
  }

  return words
}

const encryptBlock = (round: Uint8Array, input: Uint8Array) => {
  const s = Uint8Array.from(input)
  const addKey = (r: number) => {
    for (let i = 0; i < 16; i += 1) {
      s[i] = (s[i] as number) ^ (round[r * 16 + i] as number)
    }
  }
  addKey(0)
  for (let r = 1; r <= 14; r += 1) {
    for (let i = 0; i < 16; i += 1) {
      s[i] = SBOX[s[i] as number] as number
    }
    // ShiftRows: row j of the column-major state rotates left by j.
    const t = Uint8Array.from(s)
    for (let c = 0; c < 4; c += 1) {
      for (let j = 0; j < 4; j += 1) {
        s[c * 4 + j] = t[((c + j) % 4) * 4 + j] as number
      }
    }
    if (r < 14) {
      for (let c = 0; c < 4; c += 1) {
        const [a, b, d, e] = [s[c * 4], s[c * 4 + 1], s[c * 4 + 2], s[c * 4 + 3]] as [number, number, number, number]
        s[c * 4] = xtime(a) ^ (xtime(b) ^ b) ^ d ^ e
        s[c * 4 + 1] = a ^ xtime(b) ^ (xtime(d) ^ d) ^ e
        s[c * 4 + 2] = a ^ b ^ xtime(d) ^ (xtime(e) ^ e)
        s[c * 4 + 3] = (xtime(a) ^ a) ^ b ^ d ^ xtime(e)
      }
    }
    addKey(r)
  }

  return s
}

const GCM_R = 0xe1n << 120n

// Multiplication in GF(2^128) as GCM defines it, on 128-bit big-endian integers.
const gfMultiply = (x: bigint, y: bigint) => {
  let z = 0n
  let v = y
  for (let i = 127n; i >= 0n; i -= 1n) {
    if ((x >> i) & 1n) {
      z ^= v
    }
    v = v & 1n ? (v >> 1n) ^ GCM_R : v >> 1n
  }

  return z
}

const ghash = (h: bigint, data: Uint8Array) => {
  let y = 0n
  for (let at = 0; at < data.length; at += 16) {
    const block = new Uint8Array(16)
    block.set(data.subarray(at, at + 16))
    y = gfMultiply(y ^ toBig(block), h)
  }

  return y
}

// The keystream XOR of AES-CTR from counter 2 (GCM's first data block) over `data`.
const ctr = (round: Uint8Array, iv: Uint8Array, data: Uint8Array) => {
  const out = new Uint8Array(data.length)
  const counter = new Uint8Array(16)
  counter.set(iv)
  for (let at = 0, n = 2; at < data.length; at += 16, n += 1) {
    counter.set([(n >>> 24) & 0xff, (n >>> 16) & 0xff, (n >>> 8) & 0xff, n & 0xff], 12)
    const stream = encryptBlock(round, counter)
    for (let i = 0; i < 16 && at + i < data.length; i += 1) {
      out[at + i] = (data[at + i] as number) ^ (stream[i] as number)
    }
  }

  return out
}

const tagOf = (round: Uint8Array, iv: Uint8Array, cipher: Uint8Array) => {
  const h = toBig(encryptBlock(round, new Uint8Array(16)))
  const padded = new Uint8Array(Math.ceil(cipher.length / 16) * 16 + 16)
  padded.set(cipher)
  padded.set(toBytes(BigInt(cipher.length) * 8n, 8), padded.length - 8)
  const j0 = new Uint8Array(16)
  j0.set(iv)
  j0[15] = 1

  return toBytes(ghash(h, padded) ^ toBig(encryptBlock(round, j0)), 16)
}

// AES-256-GCM with no additional data: the ciphertext followed by the 16-byte tag.
export const aesGcmSeal = (key: Uint8Array, iv: Uint8Array, plain: Uint8Array): Uint8Array => {
  if (key.length !== 32 || iv.length !== 12) {
    throw new Error('bad key or iv')
  }
  const round = expandKey(key)
  const cipher = ctr(round, iv, plain)
  const out = new Uint8Array(cipher.length + 16)
  out.set(cipher)
  out.set(tagOf(round, iv, cipher), cipher.length)

  return out
}

// The plaintext of `aesGcmSeal`'s output, or undefined when the tag does not match.
export const aesGcmOpen = (key: Uint8Array, iv: Uint8Array, sealed: Uint8Array): Uint8Array | undefined => {
  if (key.length !== 32 || iv.length !== 12 || sealed.length < 16) {
    return undefined
  }
  const round = expandKey(key)
  const cipher = sealed.subarray(0, sealed.length - 16)
  const tag = tagOf(round, iv, cipher)
  let diff = 0
  for (let i = 0; i < 16; i += 1) {
    diff |= (tag[i] as number) ^ (sealed[sealed.length - 16 + i] as number)
  }

  return diff === 0 ? ctr(round, iv, cipher) : undefined
}
