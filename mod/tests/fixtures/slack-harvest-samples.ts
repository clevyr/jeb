// Hand-written samples of what the three Slack lookups give, for mod/tests/slack-harvest.test.tsx. They follow the output grammar
// the connector was seen to give (docs/design/connectors.md, section 3.18), with made-up IDs, names and an example workspace only:
// never a real name, ID, address or domain. The text is built line by line so the shapes are easy to read.

const lines = (...rows: string[]) => rows.join('\n')

// slack_list_user_channels, format full: one public, one private, one direct message, one group direct message.
export const LIST_FULL = lines(
  '## My Channels (showing 4, more results available)',
  '',
  '### #announcements-example',
  '- **ID:** C0EXAMPLE01',
  '- **Type:** Public Channel',
  '- **Topic:** Welcome to the example workspace C0EXAMPLE99',
  '- **Purpose:** Example news',
  '- **Archived:** No',
  '',
  '### #client-example-private',
  '- **ID:** C0EXAMPLE02',
  '- **Type:** Private Channel',
  '- **Archived:** No',
  '',
  '### @example-direct',
  '- **ID:** D0EXAMPLE03',
  '- **Type:** Direct Message',
  '- **Archived:** No',
  '',
  '### #mpdm-example--other-example--third-example-1',
  '- **ID:** G0EXAMPLE04',
  '- **Type:** Group Direct Message',
  '- **Archived:** No',
  '',
  '---',
  'Pagination: More results available. Use cursor: "exampleCursor"',
)

export const LIST_PAIRS: [string, string][] = [
  ['C0EXAMPLE01', 'announcements-example'],
  ['C0EXAMPLE02', 'client-example-private'],
]

// slack_search_users, detailed: two people.
export const USERS_DETAILED = lines(
  '# Search Results for: ',
  '',
  '## Users (2 results)',
  '### Result 1 of 2',
  'Name: Example Person',
  'User ID: U0EXAMPLE01',
  'Title: Example Title WORKSPACEADMIN',
  'Email: person.one@example.invalid',
  'Timezone: America/Example',
  'Profile Pic: [Photo](https://example.slack.com/photo-one.png)',
  'Permalink: [link](https://example.slack.com/team/U0EXAMPLE01)',
  '',
  '---',
  '### Result 2 of 2',
  'Name: Sample Second',
  'User ID: W0EXAMPLE02',
  'Title: Sample',
  'Email: person.two@example.invalid',
  'Timezone: America/Sample',
  'Permalink: [link](https://example.slack.com/team/W0EXAMPLE02)',
  '',
  '---',
)

export const USERS_PAIRS: [string, string][] = [
  ['U0EXAMPLE01', 'Example Person'],
  ['W0EXAMPLE02', 'Sample Second'],
]

// slack_search_users, detailed, with Slackbot and an app's block among the people (an ID that is not a U or W one, and
// USLACKBOT), as made-up EXAMPLE blocks: the connector leaves these out of its own answers, and the reader would too.
export const USERS_WITH_BOTS = lines(
  '# Search Results for: ',
  '',
  '## Users (4 results)',
  '### Result 1 of 4',
  'Name: Example Person',
  'User ID: U0EXAMPLE01',
  'Title: Example Title',
  'Permalink: [link](https://example.slack.com/team/U0EXAMPLE01)',
  '',
  '---',
  '### Result 2 of 4',
  'Name: Slackbot',
  'User ID: USLACKBOT',
  'Permalink: [link](https://example.slack.com/team/USLACKBOT)',
  '',
  '---',
  '### Result 3 of 4',
  'Name: Example App',
  'User ID: B0EXAMPLE05',
  'Permalink: [link](https://example.slack.com/team/B0EXAMPLE05)',
  '',
  '---',
  '### Result 4 of 4',
  'Name: Sample Second',
  'User ID: W0EXAMPLE02',
  'Permalink: [link](https://example.slack.com/team/W0EXAMPLE02)',
  '',
  '---',
)

// The same, with no Email line anywhere (a workspace that hides emails): people are still people.
export const USERS_NO_EMAIL = lines(
  '# Search Results for: ',
  '',
  '## Users (2 results)',
  '### Result 1 of 2',
  'Name: Example Person',
  'User ID: U0EXAMPLE01',
  'Timezone: America/Example',
  '',
  '---',
  '### Result 2 of 2',
  'Name: Sample Second',
  'User ID: W0EXAMPLE02',
  'Timezone: America/Sample',
  '',
  '---',
)

// What a search that finds nothing gives: a normal, empty answer (not an error).
export const NO_RESULTS = '# Search Results for: \n\nNo results found.\n'

// slack_search_channels, detailed: a public channel, a private one and a direct message type.
export const CHANNELS_DETAILED = lines(
  '## Channels (3 results)',
  '### Result 1 of 3',
  'Name: #ai-example',
  'Creator: Some Creator (<@U0EXAMPLE05)',
  'Created: 2015-08-19 11:28:13 EDT',
  'Purpose: Example purpose',
  'Permalink: [link](https://example.slack.com/archives/C0EXAMPLE06)',
  'Is Archived: false',
  'Channel Type: public_channel',
  '',
  '### Result 2 of 3',
  'Name: #secret-example',
  'Creator: Other Creator (<@U0EXAMPLE07)',
  'Created: 2016-01-02 10:00:00 EST',
  'Purpose: Example private purpose',
  'Permalink: [link](https://example.slack.com/archives/G0EXAMPLE08)',
  'Is Archived: false',
  'Channel Type: private_channel',
  '',
  '### Result 3 of 3',
  'Name: #example-dm',
  'Permalink: [link](https://example.slack.com/archives/D0EXAMPLE09)',
  'Is Archived: false',
  'Channel Type: im',
)

export const CHANNELS_PAIRS: [string, string][] = [
  ['C0EXAMPLE06', 'ai-example'],
  ['G0EXAMPLE08', 'secret-example'],
]

// The JSON envelope a host may give instead of the bare text.
export const envelope = (key: 'result' | 'results', markdown: string, extra: Record<string, unknown> = {}) => JSON.stringify({ [key]: markdown, ...extra })
