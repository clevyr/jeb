// The text sanitizer every story line passes (docs/design/story-engine.md 2.10): charset, length, URLs, the safe-for-work list.
// Pure; the TypeScript side (mod/hooks/surprise.ts, mod/hooks/story.ts) keeps the same banned list, checked against the shared
// contract fixture (mod/tests/fixtures/story-contract.ts, test G-T2).

import Foundation

/// Why a line failed the sanitizer. The first failing check wins, in the order empty, tooLong, charset, url, banned.
public enum TextFault: Equatable {
    case empty
    case tooLong
    case charset
    case url
    /// The banned list entry that matched.
    case banned(String)
}

public enum StoryText {
    /// Byte-for-byte, in order, the list in mod/hooks/surprise.ts (BANNED) and the contract fixture (STORY_BANNED).
    public static let banned: [String] = [
        "fuck", "shit", "damn", "hell", "crap", "ass", "asshole", "bitch", "bastard", "piss", "dick", "cock", "slut", "whore",
        "politics", "political", "politician", "election", "trump", "biden", "obama", "democrat", "republican", "liberal",
        "conservative", "vote", "senator", "congress", "maga", "protest",
        "god", "jesus", "christ", "lord", "bible", "pray", "prayer", "heaven", "satan", "devil", "allah", "muslim", "jew",
        "jewish", "christian", "catholic", "atheist", "sermon",
        "drug", "marijuana", "cannabis", "cocaine", "meth", "heroin", "opium", "overdose", "stoned",
        "kill", "murder", "gun", "shoot", "shot", "stab", "blood", "bloody", "dead", "death", "die", "dies", "bomb", "war", "weapon",
        "rifle", "shotgun", "knife", "suicide", "corpse", "violence", "fight",
        "hillbilly", "redneck", "inbred", "hick", "yokel", "nigger", "faggot", "retard", "tranny", "chink", "spic",
        "sex", "sexy", "naked", "nude", "porn",
        "beer", "wine", "vodka", "drunk", "tipsy", "wasted", "hangover", "booze", "liquor", "bourbon",
    ]

    /// Words that point at a moment in time. A teaser may not use them (it would give the surprise a date). Whole words, any case.
    public static let timeWords: [String] = [
        "today", "tonight", "tomorrow", "yesterday", "soon", "later", "next", "someday", "morning", "afternoon", "evening", "night",
        "week", "weekend", "month", "year", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]

    /// Words and phrases that put a line in the future. User surfaces show only past and present. Whole words or phrases, any
    /// case; a contraction "'ll" counts too (see `futureWord(in:)`).
    public static let futureWords: [String] = [
        "will", "gonna", "shall", "going to", "about to", "tomorrow", "tonight", "soon", "later", "next", "someday",
    ]

    /// Nil when the text is fine, else the first fault. `max` is the length cap in characters.
    ///
    /// - Charset: printable ASCII (0x20 to 0x7E) except @ # ` < > { } " and backslash.
    /// - URL: contains "://" or "www." (any case), or a dotted name: a letter, digit or hyphen, a period, then two letters in a
    ///   row ("foo.com", "my-shop.org"). A sentence period followed by a space, an ellipsis, or "v1.5" do not match.
    /// - Banned: whole word, any case, with the same endings the mod allows (s, es, ed, ing, er, ers): "fighting" matches "fight",
    ///   "shell" does not match "hell".
    public static func check(_ s: String, max: Int) -> TextFault? {
        if s.trimmingCharacters(in: .whitespaces).isEmpty { return .empty }
        if s.count > max { return .tooLong }
        let scalars = Array(s.unicodeScalars)
        if scalars.contains(where: { !(0x20...0x7E).contains($0.value) || excluded.contains($0) }) { return .charset }
        if hasURL(s) { return .url }
        if let w = bannedWord(in: s) { return .banned(w) }
        return nil
    }

    /// The time word that appears first in the text, lowercase, or nil.
    public static func timeWord(in s: String) -> String? { firstMatch(of: timeWords, in: s) }

    /// The future word or phrase that appears first in the text, lowercase, or nil. A contraction "'ll" (I'll, he'll) counts too,
    /// but only when no listed word matched.
    public static func futureWord(in s: String) -> String? {
        firstMatch(of: futureWords, in: s) ?? (s.lowercased().contains("'ll") ? "'ll" : nil)
    }

    /// Whether `name` (one word or a phrase) appears in the text as whole words, any case.
    public static func contains(name: String, in s: String) -> Bool { !phraseStarts(tokens(name), in: tokens(s)).isEmpty }

    // MARK: internals

    private static let excluded: Set<Unicode.Scalar> = ["@", "#", "`", "<", ">", "{", "}", "\"", "\\"]
    private static let endings = ["", "s", "es", "ed", "ing", "er", "ers"]

    /// Lowercase runs of letters, digits and underscore, as the TypeScript \b sees them.
    private static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for c in s.lowercased() {
            if c.isASCII && (c.isLetter || c.isNumber || c == "_") { cur.append(c) } else if !cur.isEmpty { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func phraseStarts(_ phrase: [String], in tokens: [String]) -> [Int] {
        guard !phrase.isEmpty, tokens.count >= phrase.count else { return [] }
        return (0...(tokens.count - phrase.count)).filter { Array(tokens[$0..<($0 + phrase.count)]) == phrase }
    }

    /// The entry of `list` that appears first in the text; ties go to the earlier list entry.
    private static func firstMatch(of list: [String], in s: String) -> String? {
        let t = tokens(s)
        var best: (at: Int, word: String)?
        for w in list {
            guard let at = phraseStarts(tokens(w), in: t).first else { continue }
            if best == nil || at < best!.at { best = (at, w) }
        }
        return best?.word
    }

    private static func bannedWord(in s: String) -> String? {
        for token in tokens(s) {
            for w in banned where endings.contains(where: { token == w + $0 }) { return w }
        }
        return nil
    }

    private static func hasURL(_ s: String) -> Bool {
        let lower = s.lowercased()
        if lower.contains("://") || lower.contains("www.") { return true }
        let c = Array(lower.unicodeScalars)
        func word(_ x: Unicode.Scalar) -> Bool { (x >= "a" && x <= "z") || (x >= "0" && x <= "9") || x == "-" }
        func letter(_ x: Unicode.Scalar) -> Bool { x >= "a" && x <= "z" }
        for i in 1..<max(c.count, 1) where i + 2 < c.count && c[i] == "." {
            if word(c[i - 1]) && letter(c[i + 1]) && letter(c[i + 2]) { return true }
        }
        return false
    }
}
