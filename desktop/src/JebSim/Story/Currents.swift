// Currents: signals pooled into fading pools (docs/design/story-engine.md 2.7). A current has a kind and a strength in
// integer thousandths (0...1000, the `current` table's strength_milli). Each current keeps what every source kind put into it,
// so forgetting a source takes its share out; strength is derived from those shares and fades with the kind's half-life.
// Nothing here holds a name, text or source id: the structure is enums, ids, Ints and Dates, and the privacy test walks it.
// `export` and `restore` are the saved form (chunk 3.4); the world keeps it in current, current_share and entity_current.
//
// Deterministic: ids come from the injected seed and a sequence counter; time is whatever the caller passes; every list is
// sorted before it leaves.

import Foundation

public enum CurrentKind: String, CaseIterable {
    case busy, quiet, late, away, together, change, chatter

    /// Seconds for the strength to halve.
    public var halfLife: TimeInterval {
        switch self {
        case .busy: return 2 * 3600
        case .quiet: return 3 * 3600
        case .late: return 12 * 3600
        case .away: return 24 * 3600
        case .together: return 4 * 3600
        case .change: return 24 * 3600
        case .chatter: return 6 * 3600
        }
    }
}

/// How a current's share from one source kind stands.
public struct Contribution: Equatable {
    public let source: SourceKind
    public let milli: Int
}

public struct Current: Equatable {
    public let id: String                      // "c" + 12 lowercase hex
    public let kind: CurrentKind
    public var shares: [SourceKind: Int]       // each source's share (thousandths) as of `asOf`
    public var asOf: Date                      // when `shares` were last brought up to date
    public let bornAt: Date
    public var fedAt: Date
    public var fadedAt: Date?                  // set once the strength is under `Currents.fadedBelow`
    public var readMilli: Int                  // the strength when the director last read it (the reinterpretation hook)
    public init(id: String, kind: CurrentKind, shares: [SourceKind: Int], asOf: Date, bornAt: Date, fedAt: Date, fadedAt: Date?, readMilli: Int) {
        self.id = id; self.kind = kind; self.shares = shares; self.asOf = asOf; self.bornAt = bornAt; self.fedAt = fedAt; self.fadedAt = fadedAt; self.readMilli = readMilli
    }
}

/// A private link between an entity and a current (many to many). Ids only.
public struct Link: Equatable {
    public let entity: String                  // "e" + 12 hex
    public let current: String                 // "c" + 12 hex
    public let weightMilli: Int
    public init(entity: String, current: String, weightMilli: Int) { self.entity = entity; self.current = current; self.weightMilli = weightMilli }
}

/// The saved form of the currents: ids, enums, numbers and dates only, like the model itself.
public struct CurrentsExport: Equatable {
    public var currents: [Current]
    public var links: [Link]
    public var sequence: UInt64
    public init(currents: [Current], links: [Link], sequence: UInt64) { self.currents = currents; self.links = links; self.sequence = sequence }
}

public final class Currents {
    /// A current under this many thousandths is faded.
    public static let fadedBelow = 50
    /// A rise of this many thousandths since the last reading puts a current up for reinterpretation.
    public static let rereadRise = 300
    /// A signal's count counts up to this many times its weight.
    public static let countCap = 3
    /// Faded currents (and their links) are dropped after this long.
    public static let fadedKeep: TimeInterval = 7 * 86_400

    /// The feed table: what each signal kind adds, in thousandths per count (up to `countCap`), to which current kind. At most two each.
    ///  - arrived: together 250. Someone is here.
    ///  - left: away 400. The place is emptier.
    ///  - returned: together 300 and change 150. Someone came back, and the day shifts.
    ///  - busyStretch: busy 400.
    ///  - quiet: quiet 400.
    ///  - lateNight: late 500 and busy 100.
    ///  - longAbsence: away 600.
    ///  - together: together 400.
    ///  - projectShift: change 400.
    ///  - connector: chatter 250 (any connector, whatever its source).
    public static func feeds(_ kind: SignalKind) -> [(current: CurrentKind, weightMilli: Int)] {
        switch kind {
        case .arrived: return [(.together, 250)]
        case .left: return [(.away, 400)]
        case .returned: return [(.together, 300), (.change, 150)]
        case .busyStretch: return [(.busy, 400)]
        case .quiet: return [(.quiet, 400)]
        case .lateNight: return [(.late, 500), (.busy, 100)]
        case .longAbsence: return [(.away, 600)]
        case .together: return [(.together, 400)]
        case .projectShift: return [(.change, 400)]
        case .connector: return [(.chatter, 250)]
        }
    }

    /// `milli` after `elapsed` seconds at `halfLife`: milli * 2^(-elapsed / halfLife), rounded to thousandths. Time going backwards changes nothing.
    public static func fade(_ milli: Int, elapsed: TimeInterval, halfLife: TimeInterval) -> Int {
        guard elapsed > 0, halfLife > 0 else { return milli }
        return Int((Double(milli) * pow(2, -elapsed / halfLife)).rounded())
    }

    private let seed: UInt64
    private var sequence: UInt64 = 0
    private var table: [String: Current] = [:]
    private var links: [String: Link] = [:]    // keyed "entity|current"

    public init(seed: UInt64) { self.seed = seed }

    // MARK: Feeding

    /// Pools one signal: for each current kind it feeds, adds the source's share to the live current of that kind, or gives birth to one.
    public func feed(_ s: Signal) {
        settle(now: s.at)
        let units = min(max(s.count, 1), Self.countCap)
        for f in Self.feeds(s.kind) {
            let id = table.values.filter { $0.kind == f.current && $0.fadedAt == nil }.map(\.id).min()
            var c = id.flatMap { table[$0] } ?? born(f.current, at: s.at)
            rebase(&c, to: s.at)
            c.shares[s.source, default: 0] = min(1000, c.shares[s.source, default: 0] + f.weightMilli * units)
            c.fedAt = max(c.fedAt, s.at)
            table[c.id] = c
        }
    }

    /// The splitmix64 finalizer: a stable scramble of a 64-bit value (shared by the ids, the plants and the names).
    static func mix(_ value: UInt64) -> UInt64 {
        var x = value
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return x ^ (x >> 31)
    }

    private func born(_ kind: CurrentKind, at: Date) -> Current {
        sequence += 1
        return Current(id: "c" + hex12(Self.mix(seed &+ sequence &* 0x9E37_79B9_7F4A_7C15)), kind: kind, shares: [:], asOf: at, bornAt: at, fedAt: at, fadedAt: nil, readMilli: 0)   // splitmix64
    }

    /// Brings a current's shares up to `to` (never backwards).
    private func rebase(_ c: inout Current, to: Date) {
        let elapsed = to.timeIntervalSince(c.asOf)
        guard elapsed > 0 else { return }
        for (k, v) in c.shares { c.shares[k] = Self.fade(v, elapsed: elapsed, halfLife: c.kind.halfLife) }
        c.asOf = to
    }

    // MARK: Reading

    private func milli(_ c: Current, at: Date) -> Int {
        min(1000, c.shares.values.reduce(0) { $0 + Self.fade($1, elapsed: at.timeIntervalSince(c.asOf), halfLife: c.kind.halfLife) })
    }

    /// Marks every live current under `fadedBelow` as faded at `now`, and drops faded ones kept longer than `fadedKeep` (with their links).
    public func settle(now: Date) {
        for var c in table.values where c.fadedAt == nil && milli(c, at: now) < Self.fadedBelow {
            c.fadedAt = now
            table[c.id] = c
        }
        for c in table.values where c.fadedAt.map({ now.timeIntervalSince($0) > Self.fadedKeep }) == true {
            table[c.id] = nil
            for k in links.keys where links[k]?.current == c.id { links[k] = nil }
        }
    }

    /// The live (not faded) currents at `now`, strongest first, ties by kind then id.
    public func live(now: Date) -> [Current] {
        settle(now: now)
        return table.values.filter { $0.fadedAt == nil }.sorted { (a, b) in
            let (x, y) = (milli(a, at: now), milli(b, at: now))
            return x != y ? x > y : (a.kind.rawValue, a.id) < (b.kind.rawValue, b.id)
        }
    }

    public func current(_ id: String) -> Current? { table[id] }

    /// A current's strength at `now` in thousandths; 0 for an unknown one.
    public func strength(of id: String, now: Date) -> Int { table[id].map { milli($0, at: now) } ?? 0 }

    /// What each source kind holds in a current at `now`, sorted by source.
    public func contributions(of id: String, now: Date) -> [Contribution] {
        guard let c = table[id] else { return [] }
        let order = SourceKind.allCases
        return c.shares.map { Contribution(source: $0.key, milli: Self.fade($0.value, elapsed: now.timeIntervalSince(c.asOf), halfLife: c.kind.halfLife)) }
            .sorted { order.firstIndex(of: $0.source)! < order.firstIndex(of: $1.source)! }
    }

    // MARK: Forgetting

    /// Removes a source kind's share from every current. A current left with nothing fades at once; one with other sources fades with them.
    public func forget(source: SourceKind) {
        for var c in table.values where c.shares[source] != nil {
            c.shares[source] = nil
            table[c.id] = c
        }
    }

    // MARK: Links

    private static func isID(_ s: String, _ prefix: Character) -> Bool {
        s.count == 13 && s.first == prefix && s.dropFirst().allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Links an entity to a current (replacing an earlier link between them). False when an id is malformed or the current is unknown.
    @discardableResult
    public func link(entity: String, current: String, weightMilli: Int) -> Bool {
        guard Self.isID(entity, "e"), Self.isID(current, "c"), table[current] != nil else { return false }
        links[entity + "|" + current] = Link(entity: entity, current: current, weightMilli: min(1000, max(0, weightMilli)))
        return true
    }

    /// The links of a current, sorted by entity id.
    public func entities(of current: String) -> [Link] { links.values.filter { $0.current == current }.sorted { $0.entity < $1.entity } }

    /// The current ids an entity is linked to, sorted.
    public func currents(of entity: String) -> [String] { links.values.filter { $0.entity == entity }.map(\.current).sorted() }

    // MARK: Reinterpretation

    /// The live currents whose strength rose by `rereadRise` or more since the last reading (a newborn counts from 0), sorted by id.
    public func needsReading(now: Date) -> [String] {
        live(now: now).filter { milli($0, at: now) - $0.readMilli >= Self.rereadRise }.map(\.id).sorted()
    }

    /// Records that the director has read a current at `at`: the strength then is the new baseline.
    public func markRead(id: String, at: Date) {
        guard var c = table[id] else { return }
        c.readMilli = milli(c, at: at)
        table[id] = c
    }

    // MARK: Saving

    /// Everything a restore needs, sorted: the currents (with their shares as of `asOf`), the links, and the id sequence.
    public func export() -> CurrentsExport {
        CurrentsExport(currents: table.values.sorted { $0.id < $1.id },
                       links: links.values.sorted { ($0.entity, $0.current) < ($1.entity, $1.current) },
                       sequence: sequence)
    }

    /// Replaces what is held with a saved export. The dump after a restore is byte for byte the dump before the export, and
    /// feeding goes on from the same id sequence.
    public func restore(_ e: CurrentsExport) {
        table = Dictionary(uniqueKeysWithValues: e.currents.map { ($0.id, $0) })
        links = Dictionary(uniqueKeysWithValues: e.links.map { ($0.entity + "|" + $0.current, $0) })
        sequence = e.sequence
    }

    // MARK: Canonical bytes

    /// One line per current (sorted by id) and one per link (sorted by entity then current), as of `now`. Same stream, same bytes.
    public func dump(now: Date) -> String {
        settle(now: now)
        var lines: [String] = []
        for c in table.values.sorted(by: { $0.id < $1.id }) {
            let parts = contributions(of: c.id, now: now).map { "\($0.source.rawValue)=\($0.milli)" }.joined(separator: ",")
            let faded = c.fadedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
            lines.append("current \(c.id) \(c.kind.rawValue) \(milli(c, at: now)) born=\(Int(c.bornAt.timeIntervalSince1970)) fed=\(Int(c.fedAt.timeIntervalSince1970)) faded=\(faded) read=\(c.readMilli) [\(parts)]")
        }
        for l in links.values.sorted(by: { ($0.entity, $0.current) < ($1.entity, $1.current) }) {
            lines.append("link \(l.entity) \(l.current) \(l.weightMilli)")
        }
        return lines.map { $0 + "\n" }.joined()
    }
}
