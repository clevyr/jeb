// Chunk 3.7 tests for Cadence (K1 to K8), compiled with jebsim-test.swift by run-jebsim-test.sh. main.swift calls runCadenceTests.
import Foundation
import JebSim

func runCadenceTests(_ check: (String, Bool) -> Void) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    // Tuesday 2026-12-15 and Saturday 2026-12-19.
    func t(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func hm(_ d: Date?) -> String? { d.map { let c = cal.dateComponents([.hour, .minute], from: $0); return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0) } }
    func input(_ now: Date, first: Date? = nil, last: Date? = nil, asks: [AskRecord] = [], triggers: [Date] = [], creative: Bool = true) -> CadenceInput {
        CadenceInput(now: now, calendar: cal, hours: (8, 17), firstActivity: first, lastActivity: last, asks: asks, triggers: triggers, creative: creative)
    }
    func slotTimes(_ first: Date?, _ last: Date?) -> [String] {
        Cadence.slots(on: t(15, 12), calendar: cal, hours: (8, 17), first: first, last: last).map { "\($0.slot)=\(hm($0.at) ?? "")" }
    }

    check("K1 the default hours give slots at 11:00 and 14:00", slotTimes(nil, nil) == ["am=11:00", "pm=14:00"])
    check("K2 activity from 7:00 to 19:00 stretches the slots to 11:00 and 15:00", slotTimes(t(15, 7), t(15, 19)) == ["am=11:00", "pm=15:00"])
    check("K2 activity inside the hours changes nothing", slotTimes(t(15, 9), t(15, 16)) == ["am=11:00", "pm=14:00"])
    check("K6 a weekend has no slots", Cadence.slots(on: t(19, 12), calendar: cal, hours: (8, 17), first: nil, last: nil).isEmpty)

    // Before the first slot: wait for it. At it: ask. A slot with an ask on record is covered.
    check("K1 before the am slot the answer is to wait for it", Cadence.decide(input(t(15, 9))) == .wait(t(15, 11)))
    check("K1 at the am slot the answer is to ask", Cadence.decide(input(t(15, 11))) == .ask("am"))
    let amDone = AskRecord(slot: "am", at: t(15, 11), tries: 1, state: .answered)
    check("K1 with am answered, the next wake is the pm slot", Cadence.decide(input(t(15, 11, 30), asks: [amDone])) == .wait(t(15, 14)))
    check("K1 with both answered there is nothing more", Cadence.decide(input(t(15, 14, 30), asks: [amDone, AskRecord(slot: "pm", at: t(15, 14), tries: 1, state: .answered)])) == .none)
    check("K2 the pm slot moves with later activity while it is pending", Cadence.decide(input(t(15, 14), first: t(15, 7), last: t(15, 19), asks: [amDone])) == .wait(t(15, 15)))
    check("K1 the 15-minute deadline with no reply gives a local beat", Cadence.decide(input(t(15, 11, 15), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 1, state: .written)])) == .local("am"))
    check("K1 before the deadline the answer is to wait for it", Cadence.decide(input(t(15, 11, 10), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 1, state: .written)])) == .wait(t(15, 11, 15)))

    // K3: three triggers 4 minutes apart give one event ask, 10 minutes after the last.
    let burst = [t(15, 10, 0), t(15, 10, 4), t(15, 10, 8)]
    check("K3 each trigger resets the timer: wait until 10 minutes after the last", Cadence.decide(input(t(15, 10, 10), triggers: burst)) == .wait(t(15, 10, 18)))
    check("K3 one event ask 10 minutes after the last trigger", Cadence.decide(input(t(15, 10, 18), triggers: burst)) == .ask("event"))
    check("K3 a lone trigger is asked 10 minutes on", Cadence.decide(input(t(15, 10, 9), triggers: [t(15, 10, 0)])) == .wait(t(15, 10, 10)))

    // K4: three tries used, the next ask is refused.
    check("K4 with 3 tries used a due slot is local", Cadence.decide(input(t(15, 14, 5), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 3, state: .answered)])) == .local("pm"))
    check("K4 retries count: 2 asks with 2 and 1 tries", Cadence.decide(input(t(15, 14, 5), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 2, state: .answered), AskRecord(slot: "event", at: t(15, 12), tries: 1, state: .answered)])) == .local("pm"))
    check("K4 an ask that timed out to local keeps its tries", Cadence.decide(input(t(15, 14, 5), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 2, state: .local), AskRecord(slot: "event", at: t(15, 12), tries: 1, state: .answered)])) == .local("pm"))
    check("K4 a local row costs no try",Cadence.decide(input(t(15, 14, 5), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 0, state: .local)])) == .ask("pm"))
    check("K4 two event asks are the most", Cadence.decide(input(t(15, 16, 0), asks: [AskRecord(slot: "am", at: t(15, 11), tries: 0, state: .local), AskRecord(slot: "pm", at: t(15, 14), tries: 0, state: .local),
          AskRecord(slot: "event", at: t(15, 12), tries: 1, state: .answered), AskRecord(slot: "event", at: t(15, 13), tries: 1, state: .answered)], triggers: [t(15, 15, 0)])) == .local("event"))
    // K4b: the event cap counts asks sent, not local event rows. Creative off all morning: the am slot and two events went local
    // (tries 0); Creative back on, an afternoon event is still asked, and the cap is reached only by two sent event asks.
    let offMorning = [AskRecord(slot: "am", at: t(15, 11), tries: 0, state: .local), AskRecord(slot: "event", at: t(15, 9), tries: 0, state: .local),
                      AskRecord(slot: "event", at: t(15, 10), tries: 0, state: .local)]
    check("K4b two local event rows leave the event asks free", Cadence.decide(input(t(15, 12, 30), asks: offMorning, triggers: [t(15, 12, 15)])) == .ask("event"))
    check("K4b with one event ask sent, a second is still asked", Cadence.decide(input(t(15, 15, 30), asks: offMorning + [AskRecord(slot: "event", at: t(15, 12, 30), tries: 1, state: .answered),
          AskRecord(slot: "pm", at: t(15, 14), tries: 1, state: .answered)], triggers: [t(15, 15, 15)])) == .ask("event"))
    check("K4b two event asks sent reach the cap, local rows or not", Cadence.decide(input(t(15, 16, 30), asks: offMorning + [AskRecord(slot: "event", at: t(15, 12, 30), tries: 1, state: .answered),
          AskRecord(slot: "pm", at: t(15, 14), tries: 0, state: .local), AskRecord(slot: "event", at: t(15, 15, 30), tries: 1, state: .answered)], triggers: [t(15, 16, 15)])) == .local("event"))

    // K5: outside the hours, no ask; an event gets a local beat at once.
    let both = [AskRecord(slot: "am", at: t(15, 11), tries: 1, state: .answered), AskRecord(slot: "pm", at: t(15, 14), tries: 1, state: .answered)]
    check("K5 an event at 20:00 is local, not asked", Cadence.decide(input(t(15, 20), asks: both, triggers: [t(15, 20)])) == .local("event"))
    check("K5 an event before the hours is local at once", Cadence.decide(input(t(15, 6), triggers: [t(15, 6)])) == .local("event"))

    // K6: a weekend has no slot asks, only an event gets a (local) beat.
    check("K6 Saturday noon with nothing pending: nothing", Cadence.decide(input(t(19, 12))) == .none)
    check("K6 Saturday event: local at once", Cadence.decide(input(t(19, 12), triggers: [t(19, 12)])) == .local("event"))

    // K7: Creative off means local, never an ask.
    check("K7 Creative off: the slot is local at slot time", Cadence.decide(input(t(15, 11), creative: false)) == .local("am"))
    check("K7 Creative off: an event is local at once", Cadence.decide(input(t(15, 9), triggers: [t(15, 9)], creative: false)) == .local("event"))
    check("K7 a slot after the hours is local too", Cadence.decide(input(t(15, 17, 30))) == .local("am"))

    // K8: at the cap, slot asks win over event asks.
    let used2 = [AskRecord(slot: "event", at: t(15, 9), tries: 2, state: .answered)]
    check("K8 2 tries used and am pending: the event is refused", Cadence.decide(input(t(15, 10, 30), asks: used2, triggers: [t(15, 10, 0)])) == .local("event"))
    check("K8 then the am slot is asked", Cadence.decide(input(t(15, 11, 5), asks: used2, triggers: [t(15, 10, 0)])) == .ask("am"))
    check("K8 with room an event is asked", Cadence.decide(input(t(15, 10, 30), asks: [], triggers: [t(15, 10, 0)])) == .ask("event"))
    check("K8 a slot is due before an event is considered", Cadence.decide(input(t(15, 11, 5), triggers: [t(15, 10, 0)])) == .ask("am"))

    // K9: one ask file, so no new ask while a written one is still inside its deadline.
    func am(_ state: AskState) -> AskRecord { AskRecord(slot: "am", at: t(15, 13, 55), tries: 1, state: state) }
    check("K9 both slots due and the am ask unanswered: pm waits for its deadline", Cadence.decide(input(t(15, 14), asks: [am(.written)])) == .wait(t(15, 14, 10)))
    check("K9 once the am ask is answered, pm is asked", Cadence.decide(input(t(15, 14), asks: [am(.answered)])) == .ask("pm"))
    check("K9 past the deadline the unanswered ask is local", Cadence.decide(input(t(15, 14, 10), asks: [am(.written)])) == .local("am"))
    check("K9 a slot that cannot be asked stays local while an ask is out", Cadence.decide(input(t(15, 14), asks: [am(.written)], creative: false)) == .local("pm"))
    let out = [AskRecord(slot: "am", at: t(15, 10, 35), tries: 1, state: .written)]
    check("K9 an event waits for the unanswered ask's deadline", Cadence.decide(input(t(15, 10, 47), asks: out, triggers: [t(15, 10, 36)])) == .wait(t(15, 10, 50)))
    check("K9 once that ask is answered, the event is asked", Cadence.decide(input(t(15, 10, 47), asks: [AskRecord(slot: "am", at: t(15, 10, 35), tries: 1, state: .answered)], triggers: [t(15, 10, 36)])) == .ask("event"))
    check("K9 an ask lives 12 minutes, inside the 15-minute reply deadline", Limits.askTTL == 720 && TimeInterval(Limits.askTTL) < Limits.replyDeadline)
}
