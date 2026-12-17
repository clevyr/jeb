import type { EngineInterface } from 'claude-code'

// The only file reads Jeb makes: three small files the desktop app writes in its state
// folder. The names are fixed here, so no other file can be read through this module.
// The creative builder may not change this file, and the plugin's one file read is here.

export const APP_FILES = Object.freeze(['flags.json', 'scope.json', 'story-ask.json'] as const)
export type AppFile = (typeof APP_FILES)[number]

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

// What reading one of the app's files gives: undefined when the name is not one of
// APP_FILES, the folder is not known or the file is not there, else whatever the host
// returned (text, for a file that is there). Only a failure that says the file is not
// there (ENOENT, or a host with no file reads at all) counts as missing; any other
// failure throws, so a file that is there but cannot be read is never taken as absent.
export async function readAppFile($: EngineInterface, name: AppFile): Promise<unknown> {
  if (!(APP_FILES as readonly string[]).includes(name)) {
    return undefined
  }
  const path = appFilePathOf(await $.env.get('JEB_HOME'), await $.env.get('HOME'), name)
  if (path === undefined) {
    return undefined
  }
  try {
    const text: unknown = await $.fs.read(path)

    return text === null ? undefined : text
  } catch (error) {
    const code = (error as { code?: unknown } | undefined)?.code
    const message = String((error as { message?: unknown } | undefined)?.message ?? error)
    if (code === 'ENOENT' || /ENOENT|no such file|no implementation for fs\.read/i.test(message)) {
      return undefined
    }

    throw error
  }
}
