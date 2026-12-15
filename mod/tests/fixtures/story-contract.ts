// SKELETON for PR 3 (story engine, chunk 3.0). Nothing reads this file yet. Chunks 3.5, 3.7 and 3.8 fill it in and add readers.
// It holds the three things the Swift app and the mod must agree on, byte for byte (docs/design/story-engine.md sections 2.10 and 7):
//   STORY_ASK_CONTRACT    canonical bytes of a minimal story-ask.json: sorted keys, compact, ends in a newline. Chunk 3.7 test A1
//                         asserts the app's ask writer produces exactly these bytes. It has no name, key or source id fields.
//   STORY_REPLY_CONTRACT  a minimal valid reply, in the shape the mod writes to the `story` store key. Chunk 3.8 tests ST1 to ST5 parse it
//                         and the malformed variants built from it; chunk 3.9 test R1 has the app accept it.
//   STORY_BANNED          the banned-word list, copied from BANNED in mod/hooks/surprise.ts so that both sides share one list.
//                         Test G-T2 (chunk 3.5) asserts the Swift StoryText list equals it; test CP5 (chunk 3.8) asserts the TypeScript list does.
// Keep each contract string literal on one line: the Swift tests extract it the way world-test.swift extracts WORLD_VIEW_CONTRACT.
// Change a value only together with the writer, the reader and the spec. The ask id in both samples must stay the same.
export const STORY_CONTRACT_AT = 1_780_000_000
export const STORY_ASK_CONTRACT =
  '{"at":1780000000,"cast":[{"id":"e0123456789ab","kind":"peddler","name":"Orrin","role":"figure"}],"currents":[{"kind":"busy","strength":700},{"kind":"quiet","strength":200}],"day":"2026-12-15","do_not_repeat":["a stranger asked about the weather"],"id":"a0123456789ab","recent":["Orrin sold a jar of honey on the road"],"slot":"am","theme":"appalachian","thread":"the honey run","ttl":1800,"v":1}\n'
export const STORY_REPLY_CONTRACT =
  '{"beats":[{"cue":"road","kind":"meet","line":"Orrin waves Jeb down to talk about the honey run.","short":"Honey run, Jeb?","who":["e0123456789ab"]}],"departs":[],"id":"a0123456789ab","interpretations":[{"current":"busy","gist":"a busy stretch, so honey for the road"}],"newcomers":[],"plants":[],"summary":"Orrin asks about the honey run.","thread":"the honey run","v":1,"wants":[]}'

// Copied verbatim from BANNED in mod/hooks/surprise.ts. Keep the two in step until chunk 3.8 makes this the shared source.
export const STORY_BANNED = [
  'fuck', 'shit', 'damn', 'hell', 'crap', 'ass', 'asshole', 'bitch', 'bastard', 'piss', 'dick', 'cock', 'slut', 'whore',
  'politics', 'political', 'politician', 'election', 'trump', 'biden', 'obama', 'democrat', 'republican', 'liberal',
  'conservative', 'vote', 'senator', 'congress', 'maga', 'protest',
  'god', 'jesus', 'christ', 'lord', 'bible', 'pray', 'prayer', 'heaven', 'satan', 'devil', 'allah', 'muslim', 'jew',
  'jewish', 'christian', 'catholic', 'atheist', 'sermon',
  'drug', 'marijuana', 'cannabis', 'cocaine', 'meth', 'heroin', 'opium', 'overdose', 'stoned',
  'kill', 'murder', 'gun', 'shoot', 'shot', 'stab', 'blood', 'bloody', 'dead', 'death', 'die', 'dies', 'bomb', 'war', 'weapon',
  'rifle', 'shotgun', 'knife', 'suicide', 'corpse', 'violence', 'fight',
  'hillbilly', 'redneck', 'inbred', 'hick', 'yokel', 'nigger', 'faggot', 'retard', 'tranny', 'chink', 'spic',
  'sex', 'sexy', 'naked', 'nude', 'porn',
  'beer', 'wine', 'vodka', 'drunk', 'tipsy', 'wasted', 'hangover', 'booze', 'liquor', 'bourbon',
]
