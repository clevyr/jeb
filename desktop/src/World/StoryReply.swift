// The reply intake (docs/design/story-engine.md 2.9 and 2.10, chunk 3.9): reads the `story` store key the mod writes, a ring of at most 3
// entries (newest last, 16 KiB), and hands each acceptable reply to the director. The parse is strict and fails closed:
//   - the value is `{"v":1,"ring":[...]}` and nothing else, at most 16384 bytes; anything else gives no entries;
//   - an entry is a full reply (exactly the contract's keys) or `{"declined":true,"id":"a...","v":1}`; an entry with an unknown key, a
//     wrong type, a count out of range or more than 8192 bytes is ignored by itself, the others stay.
// An entry counts only for an ask row that is still `written` and not past its 15-minute deadline. A reply marks the row `answered`
// (before anything is applied, so it is applied once), runs the director, writes its summary to the story log and opens or closes the
// thread. A decline marks the row `declined`. Anything else (an unknown id, a row already answered, local, declined or expired, a late
// reply) is ignored. A duplicate of an applied reply therefore does nothing.
//
// This is the one place that reads stored Slack names (through `StoryStore.slackNames`): a reply text that holds one is dropped by the
// director, which only ever sees the yes or no answer of the predicate built here. All SQL is in StoryStore.swift.

import Foundation
import JebSim

enum StoryEntry: Equatable {
    case reply(DirectorReply)
    case declined(String)
}

enum StoryReply {
    /// The value cap for the `story` key. Equal to STORY_RING_MAX_BYTES in the contract fixture and in Store.swift.
    static let ringMaxBytes = 16_384
    static let entryMaxBytes = 8_192
    static let ringMax = 3
    /// The list caps of mod/hooks/story.ts (LIST_MAX and CAST_MAX): a reply the mod passed is never dropped here for its counts.
    static let listMax = 8
    static let castMax = 12
    /// The most a beat's `crowd` may be, as in mod/hooks/story.ts (CROWD_MAX), a sanity cap only: no per-beat count is limited beyond it.
    static let crowdMax = 99

    // MARK: Strict parse

    private static func isBool(_ v: Any) -> Bool { CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID() }

    private static func int(_ v: Any?) -> Int? {
        guard let v, !isBool(v), let n = v as? NSNumber, let i = Int(exactly: n.doubleValue), Double(i) == n.doubleValue else { return nil }
        return i
    }

    private static func keys(_ o: [String: Any], are k: Set<String>) -> Bool { Set(o.keys) == k }

    private static func strings(_ v: Any?, max: Int) -> [String]? {
        guard let a = v as? [Any], a.count <= max else { return nil }
        var out: [String] = []
        for x in a { guard let s = x as? String else { return nil }; out.append(s) }
        return out
    }

    private static func objects(_ v: Any?, max: Int, min: Int = 0) -> [[String: Any]]? {
        guard let a = v as? [Any], a.count >= min, a.count <= max else { return nil }
        var out: [[String: Any]] = []
        for x in a { guard let o = x as? [String: Any] else { return nil }; out.append(o) }
        return out
    }

    private static func isRef(_ s: String) -> Bool { s.count == 2 && s.first == "n" && ("1"..."9").contains(s.last!) }

    /// One entry, or nil when it is malformed.
    static func entry(_ o: [String: Any]) -> StoryEntry? {
        guard int(o["v"]) == 1, let id = o["id"] as? String, StoryText.isID(id, prefix: "a") else { return nil }
        if keys(o, are: ["declined", "id", "v"]) {
            guard let d = o["declined"], isBool(d), (d as? Bool) == true else { return nil }
            return .declined(id)
        }
        guard keys(o, are: ["beats", "departs", "id", "interpretations", "newcomers", "plants", "summary", "thread", "v", "wants"]),
              let summary = o["summary"] as? String,
              let beatObjects = objects(o["beats"], max: 4, min: 1), let departs = strings(o["departs"], max: castMax),
              let gistObjects = objects(o["interpretations"], max: listMax), let newObjects = objects(o["newcomers"], max: 9),
              let plantObjects = objects(o["plants"], max: listMax), let wants = strings(o["wants"], max: listMax) else { return nil }

        let thread: ThreadChange
        if o["thread"] is NSNull { thread = .close } else if let t = o["thread"] as? String { thread = .open(t) } else { return nil }

        var beats: [DirectorBeat] = []
        for b in beatObjects {
            // `place` (a cast id or a newcomer ref) and `crowd` (0 to 99) are optional; a bad one rejects the entry, as any wrong field does.
            var allowedKeys: Set<String> = ["cue", "kind", "line", "short", "who"]
            if b["place"] != nil { allowedKeys.insert("place") }
            if b["crowd"] != nil { allowedKeys.insert("crowd") }
            guard keys(b, are: allowedKeys), let cue = (b["cue"] as? String).map(Cue.init),
                  let kind = (b["kind"] as? String).flatMap(BeatKind.init(rawValue:)), let line = b["line"] as? String, let short = b["short"] as? String,
                  let who = strings(b["who"], max: Int.max), Set(who).count == who.count else { return nil }
            var place: String?
            if let p = b["place"] { guard let t = p as? String, isRef(t) || StoryText.isID(t, prefix: "e") else { return nil }; place = t }
            var crowd: Int?
            if let c = b["crowd"] { guard let n = int(c), (0...crowdMax).contains(n) else { return nil }; crowd = n }
            beats.append(DirectorBeat(kind: kind, cue: cue, line: line, short: short, who: who, place: place, crowd: crowd))
        }
        var gists: [DirectorInterpretation] = []
        for g in gistObjects {
            guard keys(g, are: ["current", "gist"]), let c = g["current"] as? String, let text = g["gist"] as? String else { return nil }
            gists.append(DirectorInterpretation(current: c, gist: text))
        }
        var newcomers: [DirectorNewcomer] = []
        for n in newObjects {
            // `kit` is optional and never a reason to reject the reply: one the strict kit parser refuses leaves the newcomer without a kit,
            // and the director derives one from its id, kind and trait.
            guard keys(n, are: n["kit"] == nil ? ["kind", "ref", "role", "trait"] : ["kind", "kit", "ref", "role", "trait"]), let ref = n["ref"] as? String, isRef(ref),
                  let role = (n["role"] as? String).flatMap(EntityRole.init(rawValue:)), let kind = n["kind"] as? String, let trait = n["trait"] as? String else { return nil }
            var kit: Kit?
            if let raw = n["kit"], JSONSerialization.isValidJSONObject(raw), let bytes = try? JSONSerialization.data(withJSONObject: raw), let text = String(data: bytes, encoding: .utf8) {
                kit = Kit.parse(text)
            }
            newcomers.append(DirectorNewcomer(ref: ref, role: role, kind: kind, trait: trait, kit: kit))
        }
        var plants: [DirectorPlant] = []
        for p in plantObjects {
            // `target` and `payload` are optional, as the mod's check has them; no payload is an empty object.
            var allowed: Set<String> = ["due_days", "kind"]
            if p["target"] != nil { allowed.insert("target") }
            if p["payload"] != nil { allowed.insert("payload") }
            guard keys(p, are: allowed), let days = int(p["due_days"]), let kind = p["kind"] as? String, let payload = p["payload"] == nil ? [:] : p["payload"] as? [String: Any],
                  let bytes = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), let text = String(data: bytes, encoding: .utf8) else { return nil }
            var target: String?
            if let t = p["target"] { guard let s = t as? String else { return nil }; target = s }
            plants.append(DirectorPlant(dueDays: days, kind: kind, payload: text, target: target))
        }
        return .reply(DirectorReply(id: id, summary: summary, thread: thread, newcomers: newcomers, beats: beats, departs: departs, interpretations: gists, plants: plants, wants: wants))
    }

    /// The acceptable entries of the ring, oldest first. Nothing when the value is oversize or the ring is malformed.
    static func parse(_ data: Data) -> [StoryEntry] {
        guard data.count <= ringMaxBytes, let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], keys(top, are: ["ring", "v"]),
              int(top["v"]) == 1, let ring = top["ring"] as? [Any], ring.count <= ringMax else { return [] }
        var out: [StoryEntry] = []
        for raw in ring {
            guard let o = raw as? [String: Any], let bytes = try? JSONSerialization.data(withJSONObject: o), bytes.count <= entryMaxBytes, let e = entry(o) else { continue }
            out.append(e)
        }
        return out
    }

    // MARK: The Slack-name check

    /// Whether a text holds one of the stored Slack names, as whole words in any case.
    static func slackHit(names: [String]) -> (String) -> Bool {
        let list = names.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return { text in list.contains { JebSim.StoryText.contains(name: $0, in: text) } }
    }
}

extension World {
    /// Takes the ring in. `apply` runs a reply through the director (the app passes the sim's `applyReply`) and gets the Slack-name check.
    /// Returns how many entries it acted on (replies applied and declines marked).
    @discardableResult
    func takeStoryReplies(_ data: Data, now: Date, calendar: Calendar, apply: (DirectorReply, (String) -> Bool) -> ApplyResult) -> Int {
        var acted = 0
        for e in StoryReply.parse(data) {
            switch e {
            case .declined(let id):
                let marked: Bool = withStory { s in
                    guard s.ask(id)?.state == "written" else { return false }
                    return (try? s.setAskState(id, "declined")) != nil
                }
                if marked { acted += 1 }
            case .reply(let reply):
                // Claim the row first: written and inside its deadline, then answered, in one hop on the world queue.
                let claimed: Bool = withStory { s in
                    guard let row = s.ask(reply.id), row.state == "written",
                          now < Date(timeIntervalSince1970: Double(row.madeAt)).addingTimeInterval(Limits.replyDeadline) else { return false }
                    return (try? s.setAskState(reply.id, "answered")) != nil
                }
                guard claimed else { continue }
                let hit = StoryReply.slackHit(names: withStory { $0.slackNames() })
                let result = apply(reply, hit)
                let day = dateKey(of: now, calendar: calendar)
                withStory { s in
                    if let summary = result.summary { try? s.insertLog(day: day, at: now, summary: summary) }
                    switch result.thread {
                    case .keep: break
                    case .close: if let open = s.openThread() { try? s.closeThread(open.id, now: now) }
                    case .open(let title):
                        if s.openThread()?.title != title {
                            if let open = s.openThread() { try? s.closeThread(open.id, now: now) }
                            _ = try? s.openThread(title: title, now: now)
                        }
                    }
                }
                acted += 1
            }
        }
        return acted
    }
}
