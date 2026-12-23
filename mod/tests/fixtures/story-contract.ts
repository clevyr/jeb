// The story contract for PR 3 (story engine). Read by the Swift tests (JT, world-test) and mod/tests/story.test.tsx.
// It holds the things the Swift app and the mod must agree on, byte for byte (docs/design/story-engine.md sections 2.10 and 7):
//   STORY_ASK_CONTRACT    canonical bytes of a minimal story-ask.json: sorted keys, compact, ends in a newline. Chunk 3.7 test A1
//                         asserts the app's ask writer produces exactly these bytes. It has no name, key or source id fields.
//   STORY_REPLY_CONTRACT  a minimal valid reply, in the shape the mod writes to the `story` store key. Chunk 3.8 tests ST1 to ST5 parse it
//                         and the malformed variants built from it; chunk 3.9 test R1 has the app accept it.
//   STORY_BANNED          the banned-word list, copied from BANNED in mod/hooks/surprise.ts so that both sides share one list.
//                         Test G-T2 (chunk 3.5) asserts the Swift StoryText list equals it; test CP5 (chunk 3.8) asserts the TypeScript list does.
//   STORY_FUTURE_WORDS, STORY_TIME_WORDS  the words a beat (future) and a teaser (time) may not use: StoryText.futureWords and
//                         StoryText.timeWords, and FUTURE_WORDS and TIME_WORDS in mod/hooks/story.ts. Tests G-T3 and SH8 hold both sides to them.
//   STORY_URL_VECTORS     [text, whether it holds a web address]: the app's rule, which the mod keeps too (tests G-T4 and SH9).
// Keep each contract string literal on one line: the Swift tests extract it the way world-test.swift extracts WORLD_VIEW_CONTRACT.
//   STORY_REPLY_NEWCOMER, STORY_DECLINED_CONTRACT, STORY_RING_CONTRACT  chunk 3.8 and 3.9 shapes (newcomer refs, the decline, the ring).
// Change a value only together with the writer, the reader and the spec. The ask id in the ask and reply samples must stay the same.
export const STORY_CONTRACT_AT = 1_780_000_000
export const STORY_ASK_CONTRACT =
  '{"at":1780000000,"cast":[{"id":"e0123456789ab","kind":"peddler","name":"Orrin","role":"figure"}],"currents":[{"kind":"busy","strength":700},{"kind":"quiet","strength":200}],"day":"2026-12-15","do_not_repeat":["a stranger asked about the weather"],"id":"a0123456789ab","recent":["Orrin sold a jar of honey on the road"],"slot":"am","theme":"appalachian","thread":"the honey run","ttl":720,"v":1}\n'
export const STORY_REPLY_CONTRACT =
  '{"beats":[{"cue":"road","kind":"meet","line":"Orrin waves Jeb down to talk about the honey run.","short":"Honey run, Jeb?","who":["e0123456789ab"]}],"departs":[],"id":"a0123456789ab","interpretations":[{"current":"busy","gist":"a busy stretch, so honey for the road"}],"newcomers":[],"plants":[],"summary":"Orrin asks about the honey run.","thread":"the honey run","v":1,"wants":[]}'

// Chunk 3.8 and 3.9 (owner rulings 2026-12-17). A newcomer has no name: it carries a reply-local `ref` (n1 to n9) that a beat's `who`
// may use, and lines name it by its kind only. The app draws its name with the generator and maps the ref to the new entity id.
// A plant is due 1 to 3 days after the reply (`due_days`); its `target` is a cast id, a newcomer ref or absent; its `payload`
// is a JSON object of at most 256 bytes when serialized.
export const STORY_REPLY_NEWCOMER =
  '{"beats":[{"cue":"arrive","kind":"meet","line":"A tinker with a squeaky cart rolls up behind Jeb.","short":"Squeaky cart here.","who":["n1"]}],"departs":[],"id":"a0123456789ab","interpretations":[],"newcomers":[{"kind":"tinker","kit":{"build":"stocky","form":"person","hat":"brim","main":"denim","rests":"ground","size":"m","trim":"wood"},"ref":"n1","role":"figure","trait":"mends anything but his own cart"}],"plants":[{"due_days":2,"kind":"mood","payload":{"mood":"curious"},"target":"n1"}],"summary":"A tinker turns up on the road.","thread":null,"v":1,"wants":[]}'

// The `story` store key the mod writes: a ring of at most 3 entries, newest last, at most 16 KiB for the whole value. An entry is a full
// reply, or a decline after two failed attempts. The app accepts an entry only for an ask row that is still `written`.
export const STORY_DECLINED_CONTRACT = '{"declined":true,"id":"a00000000000c","v":1}'
export const STORY_RING_CONTRACT =
  '{"ring":[{"declined":true,"id":"a00000000000c","v":1},{"beats":[{"cue":"road","kind":"meet","line":"Orrin waves Jeb down to talk about the honey run.","short":"Honey run, Jeb?","who":["e0123456789ab"]}],"departs":[],"id":"a0123456789ab","interpretations":[{"current":"busy","gist":"a busy stretch, so honey for the road"}],"newcomers":[],"plants":[],"summary":"Orrin asks about the honey run.","thread":"the honey run","v":1,"wants":[]}],"v":1}'
export const STORY_RING_MAX_BYTES = 16384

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

// Byte for byte and in order, StoryText.futureWords and StoryText.timeWords in the app and FUTURE_WORDS and TIME_WORDS in the mod.
export const STORY_FUTURE_WORDS = [
  'will', 'gonna', 'shall', 'going to', 'about to', 'tomorrow', 'tonight', 'soon', 'later', 'next', 'someday',
]
export const STORY_TIME_WORDS = [
  'today', 'tonight', 'tomorrow', 'yesterday', 'soon', 'later', 'next', 'someday', 'morning', 'afternoon', 'evening', 'night',
  'week', 'weekend', 'month', 'year', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday',
]

// What counts as a web address: "://", "www.", or a letter, digit or hyphen, a period and two letters, any case. One vector a line,
// single-quoted text with no quote or backslash in it (the Swift test reads each line as it stands).
export const STORY_URL_VECTORS: [string, boolean][] = [
  ['see https://example', true],
  ['a ftp://old link', true],
  ['go to WWW.jeb now', true],
  ['the sign read foo.com', true],
  ['my-shop.org sells jars', true],
  ['he typed Hello.World', true],
  ['past the creek.Then he rested', true],
  ['the sign said 3.am', true],
  ['the jar marked a.bc', true],
  ['e.g. the jar', false],
  ['He sold it. Then he left.', false],
  ['well... maybe so', false],
  ['v1.5 of the still', false],
  ['a file.x on the porch', false],
  ['the end .com of it', false],
  ['the odd_.com mark', false],
]

// The drawn-sprite contract for chunk 3.17 (docs/design/story-engine.md). Read by mod/tests/story.test.tsx (SP1) and by
// jebsim-sprite-test.swift. [name, sprite JSON as a director may send it, 'kept' or 'dropped']. One vector a line.
export const STORY_SPRITE_VECTORS: [string, string, string][] = [
  ['a plain picture', '{"frames":1,"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo."],"w":8}', 'kept'],
  ['two frames', '{"frames":2,"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo.","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oooooo.","oo....oo","........"],"w":8}', 'kept'],
  ['no frames key is one frame', '{"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo."],"w":8}', 'kept'],
  ['a wide picture', '{"frames":1,"h":6,"rows":["................",".cccccccccccccc.","cccccccccccccccc","cccccccccccccccc",".cccccccccccccc.","..cc........cc.."],"w":16}', 'kept'],
  ['an extra key is ignored', '{"frames":1,"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo."],"w":8,"id":"tinker"}', 'kept'],
  ['one letter shape', '{"frames":1,"h":8,"rows":["........",".ooo....",".o.o....",".o.o....",".o.o....",".ooo....","........","....oooo"],"w":8}', 'kept'],
  ['a letter shape in each of two frames', '{"frames":2,"h":8,"rows":["........",".ooo....",".o.o....",".o.o....",".o.o....",".ooo....","........","....oooo","........",".ooo....",".o.o....",".o.o....",".o.o....",".ooo....","........","....oooo"],"w":8}', 'kept'],
  ['not an object', '[1,2]', 'dropped'],
  ['a side of 5', '{"frames":1,"h":8,"rows":["ooooo","ooooo","ooooo","ooooo","ooooo","ooooo","ooooo","ooooo"],"w":5}', 'dropped'],
  ['a side of 17', '{"frames":1,"h":17,"rows":["oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo","oooooooo"],"w":8}', 'dropped'],
  ['a side as text', '{"frames":1,"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo."],"w":"8"}', 'dropped'],
  ['three frames', '{"frames":3,"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo.","........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo.","........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo."],"w":8}', 'dropped'],
  ['a row missing', '{"frames":1,"h":8,"rows":["..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo."],"w":8}', 'dropped'],
  ['a short row', '{"frames":1,"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo"],"w":8}', 'dropped'],
  ['a character outside the legend', '{"frames":1,"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".zz..zz."],"w":8}', 'dropped'],
  ['a second frame under a fifth opaque', '{"frames":2,"h":8,"rows":["........","..oooo..",".oooooo.",".orrrro.",".orrrro.",".oooooo.",".oo..oo.",".oo..oo.","oooo....","........","........","........","........","........","........","........"],"w":8}', 'dropped'],
  ['a stock sprite frame', '{"frames":1,"h":9,"rows":["....y....","...yyy...","..yyyyy..",".yyyyyyy.","yyyyyyyyy",".yyyyyyy.","..yyyyy..","...yyy...","....y...."],"w":9}', 'dropped'],
  ['a stock sprite frame padded with clear', '{"frames":1,"h":11,"rows":["...........",".....y.....","....yyy....","...yyyyy...","..yyyyyyy..",".yyyyyyyyy.","..yyyyyyy..","...yyyyy...","....yyy....",".....y.....","..........."],"w":11}', 'dropped'],
  ['a stock sprite as the second frame', '{"frames":2,"h":9,"rows":["ooooooooo","ooooooooo","ooooooooo","ooooooooo","ooooooooo","ooooooooo","ooooooooo","ooooooooo","ooooooooo","....y....","...yyy...","..yyyyy..",".yyyyyyy.","yyyyyyyyy",".yyyyyyy.","..yyyyy..","...yyy...","....y...."],"w":9}', 'dropped'],
  ['two letter shapes in the opaque cells', '{"frames":1,"h":7,"rows":[".........",".ooo.ooo.",".o.o.o.o.",".o.o.o.o.",".o.o.o.o.",".ooo.ooo.","........."],"w":9}', 'dropped'],
  ['two letter shapes in one colour on a ground', '{"frames":1,"h":7,"rows":["wwwwwwwww","wooowooow","wowowowow","wowowowow","wowowowow","wooowooow","wwwwwwwww"],"w":9}', 'dropped'],
]

// The kit contract for chunk 3.10a (docs/design/story-engine.md section 2.14). Read by the Swift tests (K1, K2 in jebsim-kit-test.swift)
// and by mod/tests/story.test.tsx (CP6, ST4). Keep each literal on one line: the Swift tests extract them the way they extract the
// other story contract strings.
//   STORY_KIT_VOCAB    the canonical vocabulary as JSON text (sorted keys, no spaces): forms, sizes, colours, features, the part slots of each
//                      form and the values each slot takes, which forms may rest in the air or pull, and the rest shapes. It names no specific thing.
//                      The Swift StyleBible.kitVocabJSON must equal it byte for byte; the mod prints it into the story prompt.
//   STORY_KIT_VECTORS  [name, kit JSON as a director may send it, outcome]. The outcome is the admitted kit as canonical JSON (the same
//                      kit with `rests` written out, and a rest in the air grounded for a form that may not), or 'derived' when the kit is
//                      invalid and the app derives one instead (and the mod drops the kit and keeps the newcomer). One vector a line,
//                      three single-quoted strings, no single quote inside one.
export const STORY_KIT_VOCAB =
  '{"air_forms":["beast","light"],"colours":["amber","copper","corn","denim","dirt","green","grey","pine","purple","red","stone","white","wood","yellow"],"features":["bell","chimney","door","porch","sign","smoke","steeple","wheel","window"],"forms":["beast","building","ground","light","object","person","water"],"max_features":4,"pulled_by":["object"],"rests":["air:high","air:low","air:mid","ground","on:<ref>"],"sizes":["l","m","s"],"slots":{"beast":{"ears":["floppy","round","upright"],"horns":["curved","long","short"],"shape":["bird","crawler","quadruped","small"],"tail":["bushy","long","short","tuft"]},"building":{"base":["round","square","tall","wide"],"material":["brick","cloth","metal","stone","wood"],"top":["canvas","domed","flat","gabled","pointed","thatched"]},"ground":{"base":["field","mound","path","patch"]},"light":{"base":["flame","glow","lamp","spark"]},"object":{"base":["round","square","tall","wide"],"material":["brick","cloth","metal","stone","wood"],"top":["canvas","domed","flat","gabled","pointed","thatched"]},"person":{"beard":["long","mustache","short"],"build":["broad","slim","stocky","tall"],"hair":["bald","braid","curly","long","short"],"hat":["bonnet","brim","cap","hood"],"held":["basket","bundle","lantern","staff","tool"],"lower":["overalls","skirt","trousers"],"skin":["brown","deep","pale","tan"]},"water":{"base":["pond","pool","spout","stream"]}}}'
export const STORY_KIT_VECTORS: [string, string, string][] = [
  ['a person with parts', '{"build":"stocky","form":"person","hat":"brim","held":"tool","main":"denim","size":"m","trim":"wood"}', '{"build":"stocky","form":"person","hat":"brim","held":"tool","main":"denim","rests":"ground","size":"m","trim":"wood"}'],
  ['a bare beast', '{"form":"beast","main":"amber","size":"s","trim":"red"}', '{"form":"beast","main":"amber","rests":"ground","size":"s","trim":"red"}'],
  ['a cart pulled by a beast', '{"base":"square","features":["wheel"],"form":"object","main":"wood","material":"wood","pulled_by":{"ears":"upright","form":"beast","main":"dirt","shape":"quadruped","size":"m","tail":"long","trim":"wood"},"size":"m","top":"flat","trim":"grey"}', '{"base":"square","features":["wheel"],"form":"object","main":"wood","material":"wood","pulled_by":{"ears":"upright","form":"beast","main":"dirt","rests":"ground","shape":"quadruped","size":"m","tail":"long","trim":"wood"},"rests":"ground","size":"m","top":"flat","trim":"grey"}'],
  ['a building with four features', '{"base":"tall","features":["steeple","door","window","bell"],"form":"building","main":"white","material":"wood","size":"l","top":"pointed","trim":"wood"}', '{"base":"tall","features":["steeple","door","window","bell"],"form":"building","main":"white","material":"wood","rests":"ground","size":"l","top":"pointed","trim":"wood"}'],
  ['a beast in the air', '{"form":"beast","main":"grey","rests":"air:high","shape":"bird","size":"s","trim":"white"}', '{"form":"beast","main":"grey","rests":"air:high","shape":"bird","size":"s","trim":"white"}'],
  ['a person in the air is grounded', '{"form":"person","main":"green","rests":"air:low","size":"m","trim":"wood"}', '{"form":"person","main":"green","rests":"ground","size":"m","trim":"wood"}'],
  ['a thing resting on a ref', '{"form":"object","main":"copper","rests":"on:n1","size":"s","trim":"grey"}', '{"form":"object","main":"copper","rests":"on:n1","size":"s","trim":"grey"}'],
  ['a light', '{"base":"flame","form":"light","main":"amber","size":"m","trim":"red"}', '{"base":"flame","form":"light","main":"amber","rests":"ground","size":"m","trim":"red"}'],
  ['ground', '{"base":"path","form":"ground","main":"dirt","size":"l","trim":"stone"}', '{"base":"path","form":"ground","main":"dirt","rests":"ground","size":"l","trim":"stone"}'],
  ['water', '{"base":"spout","form":"water","main":"denim","size":"s","trim":"white"}', '{"base":"spout","form":"water","main":"denim","rests":"ground","size":"s","trim":"white"}'],
  ['an unknown key', '{"form":"person","main":"denim","mood":"sad","size":"m","trim":"wood"}', 'derived'],
  ['an unknown value', '{"form":"person","hat":"tophat","main":"denim","size":"m","trim":"wood"}', 'derived'],
  ['an unknown form', '{"form":"dragon","main":"denim","size":"m","trim":"wood"}', 'derived'],
  ['a colour outside the palette', '{"form":"person","main":"magenta","size":"m","trim":"wood"}', 'derived'],
  ['five features', '{"features":["bell","chimney","door","porch","sign"],"form":"building","main":"wood","size":"m","trim":"grey"}', 'derived'],
  ['a repeated feature', '{"features":["door","door"],"form":"building","main":"wood","size":"m","trim":"grey"}', 'derived'],
  ['a part the form does not take', '{"form":"person","horns":"long","main":"denim","size":"m","trim":"wood"}', 'derived'],
  ['pulled_by on a person', '{"form":"person","main":"denim","pulled_by":{"ears":"upright","form":"beast","main":"dirt","shape":"quadruped","size":"m","tail":"long","trim":"wood"},"size":"m","trim":"wood"}', 'derived'],
  ['pulled_by that is not a beast', '{"form":"object","main":"wood","pulled_by":{"form":"object","main":"wood","size":"s","trim":"grey"},"size":"m","trim":"grey"}', 'derived'],
  ['pulled_by nested twice', '{"form":"object","main":"wood","pulled_by":{"ears":"upright","form":"beast","main":"dirt","pulled_by":{"ears":"upright","form":"beast","main":"dirt","shape":"quadruped","size":"m","tail":"long","trim":"wood"},"shape":"quadruped","size":"m","tail":"long","trim":"wood"},"size":"m","trim":"grey"}', 'derived'],
  ['a puller in the air', '{"form":"object","main":"wood","pulled_by":{"ears":"upright","form":"beast","main":"dirt","rests":"air:low","shape":"quadruped","size":"m","tail":"long","trim":"wood"},"size":"m","trim":"grey"}', 'derived'],
  ['an air band outside the bible', '{"form":"beast","main":"grey","rests":"air:top","size":"s","trim":"white"}', 'derived'],
  ['a ref in capitals', '{"form":"object","main":"grey","rests":"on:N1","size":"s","trim":"white"}', 'derived'],
  ['a missing colour', '{"form":"person","size":"m","trim":"wood"}', 'derived'],
  ['a size that is not a word', '{"form":"person","main":"denim","size":3,"trim":"wood"}', 'derived'],
  ['not an object', '[1,2]', 'derived'],
  ['not JSON', 'a hand-work look', 'derived'],
]
