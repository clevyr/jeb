// The desktop app's view of its connectors, as the plugin reads it: one small
// JSON file in the app's state folder, written only by the app's World from its
// world store (see docs/design/connectors.md, section 3.8). This module is the
// pure, strict reader of its text. It fails closed: a stale, oversized,
// malformed, unknown-shaped or non-canonical file is no view at all. Nothing
// reads the file yet; the read call is added where Jeb's builder first uses it.

export const WORLD_VIEW_FILE = 'world-view.json'
// A file larger than this is not read as a view.
export const WORLD_VIEW_MAX_BYTES = 4096
// The only ttl the app writes, in seconds; any other value is not a view.
export const WORLD_VIEW_TTL = 600

const MAX_CONNECTORS = 8
// How far ahead of the clock the app's stamp may be, in seconds.
const MAX_FUTURE_S = 300
const NAME = /^[a-z0-9._-]{1,64}$/

export type WorldViewKind = { e?: string; n?: number; at: number }
export type WorldViewConnector = { via: 'host' | 'observe'; seen: number; kinds: Record<string, WorldViewKind> }
export type WorldView = { v: 1; at: number; ttl: number; connectors: Record<string, WorldViewConnector> }

const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)
const isCount = (value: unknown): value is number => typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
const hasOnly = (value: Record<string, unknown>, keys: string[]) => Object.keys(value).every(key => keys.includes(key))
// Printable ASCII, without the two characters JSON would escape.
const isEvent = (value: unknown): value is string => typeof value === 'string' && /^[\x20\x21\x23-\x5B\x5D-\x7E]{1,64}$/.test(value)

const kindOf = (value: unknown): WorldViewKind | undefined => {
  if (!isRecord(value) || !hasOnly(value, ['e', 'n', 'at']) || !isCount(value.at)) {
    return undefined
  }
  if (value.e !== undefined && !isEvent(value.e)) {
    return undefined
  }
  if (value.n !== undefined && !isCount(value.n)) {
    return undefined
  }

  return { ...(value.e === undefined ? {} : { e: value.e }), ...(value.n === undefined ? {} : { n: value.n }), at: value.at }
}

const connectorOf = (value: unknown): WorldViewConnector | undefined => {
  if (!isRecord(value) || !hasOnly(value, ['via', 'seen', 'kinds']) || !isCount(value.seen) || !isRecord(value.kinds)) {
    return undefined
  }
  if (value.via !== 'host' && value.via !== 'observe') {
    return undefined
  }
  // No prototype, so a name like "constructor" is only ever an own key.
  const kinds: Record<string, WorldViewKind> = Object.create(null)
  for (const [name, raw] of Object.entries(value.kinds)) {
    const kind = kindOf(raw)
    if (!NAME.test(name) || kind === undefined) {
      return undefined
    }
    kinds[name] = kind
  }

  return { via: value.via, seen: value.seen, kinds }
}

const sorted = <T>(entries: [string, T][]) => [...entries].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))

// The app's exact text for a view: fixed key order, sorted names, no spaces, one trailing newline.
const encodeView = (view: WorldView) => {
  const kind = (k: WorldViewKind) => `{${[k.e === undefined ? '' : `"e":${JSON.stringify(k.e)}`, k.n === undefined ? '' : `"n":${k.n}`, `"at":${k.at}`].filter(part => part !== '').join(',')}}`
  const connector = (c: WorldViewConnector) =>
    `{"via":"${c.via}","seen":${c.seen},"kinds":{${sorted(Object.entries(c.kinds))
      .map(([name, k]) => `${JSON.stringify(name)}:${kind(k)}`)
      .join(',')}}}`

  return `{"v":1,"at":${view.at},"ttl":${view.ttl},"connectors":{${sorted(Object.entries(view.connectors))
    .map(([id, c]) => `${JSON.stringify(id)}:${connector(c)}`)
    .join(',')}}}\n`
}

// The connector view in `text`, or undefined when there is none to trust. `nowS` is the clock in whole seconds.
export const worldViewOf = (text: unknown, nowS: number): WorldView | undefined => {
  // The app's limit is in bytes, so the text is measured as UTF-8.
  if (typeof text !== 'string' || new TextEncoder().encode(text).length > WORLD_VIEW_MAX_BYTES) {
    return undefined
  }
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    return undefined
  }
  if (!isRecord(parsed) || !hasOnly(parsed, ['v', 'at', 'ttl', 'connectors']) || parsed.v !== 1 || !isCount(parsed.at) || parsed.ttl !== WORLD_VIEW_TTL || !isRecord(parsed.connectors)) {
    return undefined
  }
  if (nowS - parsed.at > parsed.ttl || parsed.at - nowS > MAX_FUTURE_S) {
    return undefined
  }
  const entries = Object.entries(parsed.connectors)
  if (entries.length > MAX_CONNECTORS) {
    return undefined
  }
  const connectors: Record<string, WorldViewConnector> = Object.create(null)
  for (const [id, raw] of entries) {
    const connector = connectorOf(raw)
    if (!NAME.test(id) || connector === undefined) {
      return undefined
    }
    connectors[id] = connector
  }
  const view: WorldView = { v: 1, at: parsed.at, ttl: parsed.ttl, connectors }

  return encodeView(view) === text ? view : undefined
}
