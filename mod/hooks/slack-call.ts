import type { EngineInterface } from 'claude-code'

import { slackRead } from './slack-read'
import type { SlackRead } from './slack-read'

// The only MCP call Jeb makes: the allowlisted Slack read of slack-read.ts, and nothing
// else. The creative builder may not change this file, and the plugin's one MCP call is here.
export function readSlack($: EngineInterface, tool: string, args: Record<string, unknown>): Promise<SlackRead> {
  return slackRead((server, name, input) => $.mcp.call(server, name, input), tool, args)
}
