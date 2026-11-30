// Live mode's made-up stream: a believable mix of status, presence and inbox events. Every line is a valid
// inbound event, and the delay before it is at least two seconds, so a host at the default rate never drops one.

struct SimLiveGen {
    private var rng: SimRNG
    private var seq = 0
    private var letters = 0
    private var mentions = 0

    static let kinds = ["none", "meeting", "lunch", "focus", "away", "commuting", "other"]

    init(seed: UInt64) { rng = SimRNG(seed: seed) }

    /// The host acknowledged the inbox: the counts start again from zero.
    mutating func ack() {
        letters = 0
        mentions = 0
    }

    mutating func next() -> (delayMs: Int, line: [UInt8]) {
        seq += 1
        let delay = rng.range(2000, 9000)
        if seq == 1 { return (delay, status("connected", retry: 0)) }
        let roll = rng.range(0, 99)
        if roll < 55 {
            letters = min(99, letters + rng.range(1, 2))
            if rng.range(0, 3) == 0 { mentions = min(letters, mentions + 1) }
            return (delay, SimWire.event(type: "slack.inbox", seq: seq, data: "{\"letters\":\(letters),\"mentions\":\(mentions)}"))
        }
        if roll < 85 {
            let kind = Self.kinds[rng.range(0, Self.kinds.count - 1)]
            let until = kind == "none" ? 0 : 15 * rng.range(1, 8)
            return (delay, SimWire.event(type: "slack.presence", seq: seq, data: "{\"kind\":\"\(kind)\",\"untilMin\":\(until)}"))
        }
        if roll < 93 { return (delay, status("offline", retry: 30)) }
        return (delay, status("connected", retry: 0))
    }

    private func status(_ state: String, retry: Int) -> [UInt8] {
        SimWire.event(type: "connector.status", seq: seq, data: "{\"retryAfterS\":\(retry),\"state\":\"\(state)\"}")
    }
}
