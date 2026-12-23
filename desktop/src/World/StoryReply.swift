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

// The pure parse (StoryEntry, StoryReply.parse, StoryReply.slackHit) is in StoryReplyParse.swift.

import Foundation
import JebSim

extension World {
    /// Takes the ring in. `apply` runs a reply through the director (the app passes the sim's `applyReply`) and gets the Slack-name check.
    /// Returns how many entries it acted on (replies applied and declines marked). `note`, when given, gets one line per entry acted on (the dev build's log).
    @discardableResult
    func takeStoryReplies(_ data: Data, now: Date, calendar: Calendar, note: ((String) -> Void)? = nil, apply: (DirectorReply, (String) -> Bool) -> ApplyResult) -> Int {
        var acted = 0
        for e in StoryReply.parse(data) {
            switch e {
            case .declined(let id):
                let marked: Bool = withStory { s in
                    guard s.ask(id)?.state == "written" else { return false }
                    return (try? s.setAskState(id, "declined")) != nil
                }
                if marked { acted += 1; note?("story: ask \(id) declined") }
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
                note?("story: ask \(reply.id) answered: \(result.summary ?? "-")")
                switch result.thread {
                case .keep: break
                case .close: note?("story: thread closed")
                case .open(let title): note?("story: thread opened \"\(title)\"")
                }
                withStory { s in
                    if let summary = result.summary { try? s.insertLog(day: day, at: now, summary: summary) }
                    for want in result.wants { try? s.addWant(kind: "art", note: want, at: now) }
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
