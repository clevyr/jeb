import { SCOPE_FILE } from './scope'

// The desktop app's feature flags, as the plugin reads them: one small JSON file
// in the app's state folder, written only by the app (see NotifyPrefs in the
// desktop's sources for how the folder is found). `creativeDrops` is off only when the
// file says `false`. While the app's "Load Slack names" setting is on, the file also holds
// `slackLoad` (key id, public key, deadline, the list load and the search waiting; see slack-fetch.ts),
// which is how the plugin learns to look names up (`slackNames`, the setting itself, is never
// read here). A missing, unreadable, oversized or malformed file leaves everything on and starts no lookup.

export const FLAGS_FILE = 'flags.json'
// A file larger than this is not read as flags.
export const FLAGS_MAX_BYTES = 4096

// Where one of the app's files is: JEB_HOME when it is set, else the app's usual
// folder under the home. Undefined when neither is known.
export const appFilePathOf = (jebHome: string | undefined, home: string | undefined, name: string) => {
  if (jebHome !== undefined && jebHome !== '') {
    return `${jebHome.replace(/\/+$/, '')}/${name}`
  }
  if (home !== undefined && home !== '') {
    return `${home.replace(/\/+$/, '')}/Library/Application Support/Jeb/${name}`
  }

  return undefined
}

// Where the flags file is.
export const flagsPathOf = (jebHome: string | undefined, home: string | undefined) => appFilePathOf(jebHome, home, FLAGS_FILE)

// Where the Slack scope file is (see scope.ts).
export const scopePathOf = (jebHome: string | undefined, home: string | undefined) => appFilePathOf(jebHome, home, SCOPE_FILE)

// Whether the app has the creative drops off: only a JSON object whose
// `creativeDrops` is `false` says so.
export const isDropsOffByApp = (text: unknown) => {
  // The app's limit is in bytes, so the text is measured as UTF-8 too.
  if (typeof text !== 'string' || new TextEncoder().encode(text).length > FLAGS_MAX_BYTES) {
    return false
  }
  try {
    const parsed: unknown = JSON.parse(text)

    return typeof parsed === 'object' && parsed !== null && !Array.isArray(parsed) && (parsed as Record<string, unknown>).creativeDrops === false
  } catch {
    return false
  }
}
