// The simulator's whole behaviour as a pure state machine: host lines in, output actions out. It holds no
// clock, file or descriptor, so the same scenario, seed and inputs always give the same outputs. SimIO.swift
// carries the actions out.

import Foundation

enum SimOut: Equatable {
    case write([UInt8])     // one line to stdout
    case stderr([UInt8])    // one line to stderr
    case exit(Int32)
    case abort              // die by a signal, as a crash does
    case record(String)     // a note for events.log; "expect:<reason>" tells a test which reject the next write must get
}

struct SimCore {
    let scenario: SimScenario
    private var rng: SimRNG
    private var nextSeq = 1
    private var pc = 0
    private var pending: [String: Int] = [:]
    private(set) var initialized = false
    private(set) var exited = false

    init(scenario: SimScenario, seed: Int? = nil) {
        self.scenario = scenario
        rng = SimRNG(seed: UInt64(bitPattern: Int64(seed ?? scenario.seed)))
    }

    /// A scenario that never reads its input still completes the handshake (a canned answer to the host's `initialize`, id 1,
    /// then `initialized`) and starts its steps at once; it never reads anything after that.
    mutating func start() -> [SimOut] {
        var outs = [SimOut.record("spawn")]
        if scenario.noRead {
            initialized = true
            handshake(id: 1, requested: 1, &outs)
            run(&outs)
        }
        return outs
    }

    mutating func received(_ line: [UInt8]) -> [SimOut] {
        guard !exited, let message = SimWire.parseHostLine(line) else { return [] }
        var outs: [SimOut] = []
        switch message {
        case .initialize(let id, let requested):
            guard !initialized else { return [] }
            initialized = true
            handshake(id: id, requested: requested, &outs)
        case .ping(let id):
            pending["ping", default: 0] += 1
            if scenario.answerPings { outs.append(.write(SimWire.emptyResult(id: id))) }
        case .shutdown(let id):
            pending["shutdown", default: 0] += 1
            switch scenario.onShutdown {
            case .comply:
                outs.append(.write(SimWire.emptyResult(id: id)))
                outs.append(.exit(0))
                exited = true
                return outs
            case .exit:
                outs.append(.exit(0))
                exited = true
                return outs
            case .ignore: break
            }
        case .event(let type, _):
            if type == "jeb.ack" {
                pending["ack", default: 0] += 1
                outs.append(.record("ack"))
            }
        case .rejected(_, let reason):
            outs.append(.record("rejected:" + reason))
        case .error:
            break
        }
        run(&outs)
        return outs
    }

    /// The host closed stdin.
    mutating func eof() -> [SimOut] {
        guard !exited else { return [] }
        var outs = [SimOut.record("eof")]
        pending["eof", default: 0] += 1
        run(&outs)
        if !exited, scenario.onEOF != .ignore {
            outs.append(.exit(0))
            exited = true
        }
        return outs
    }

    // MARK: steps

    private mutating func handshake(id: Int, requested: Int, _ outs: inout [SimOut]) {
        let h = scenario.handshake
        let reply = h?.reply ?? "ok"
        switch reply {
        case "silent":
            break
        case "unsupported":
            outs.append(.write(SimWire.unsupported(id: id, supported: h?.protocolVersion ?? 2, requested: requested)))
        default:
            var proto = h?.protocolVersion ?? 1
            if reply.hasPrefix("protocol:"), let n = Int(reply.dropFirst(9)) { proto = n }
            outs.append(.write(SimWire.initializeResult(id: id, protocolVersion: proto, version: h?.version ?? SimWire.version)))
            outs.append(.write(SimWire.initialized()))
        }
    }

    /// Runs steps until one waits for something that has not arrived, or the steps are done.
    private mutating func run(_ outs: inout [SimOut]) {
        guard initialized else { return }
        while !exited, pc < scenario.steps.count {
            let step = scenario.steps[pc]
            if let w = step.wait {
                if w == "initialized" { pc += 1; continue }
                if let n = pending[w], n > 0 {
                    pending[w] = n - 1
                    pc += 1
                    continue
                }
                return
            }
            execute(step, &outs)
            pc += 1
        }
    }

    private mutating func execute(_ step: SimStep, _ outs: inout [SimOut]) {
        let count = step.repeatCount ?? 1
        if let type = step.emit {
            for i in 0..<count {
                let seq = step.seq.map { $0 + i } ?? nextSeq
                nextSeq = seq + 1
                let data = step.data?.json(&rng) ?? "{}"
                mark(step, &outs)
                outs.append(.write(SimWire.event(type: type, seq: seq, data: data)))
            }
        } else if step.raw != nil {
            for _ in 0..<count {
                mark(step, &outs)
                outs.append(.write(rawLine(step) + [0x0A]))
            }
        } else if let text = step.stderr {
            for _ in 0..<count { outs.append(.stderr(Array((text + "\n").utf8))) }
        } else if step.abort == true {
            outs.append(.abort)
            exited = true
        } else if let code = step.exit {
            outs.append(.exit(Int32(code)))
            exited = true
        }
    }

    private func mark(_ step: SimStep, _ outs: inout [SimOut]) {
        if let e = step.expect { outs.append(.record("expect:" + e)) }
    }

    /// The raw text with "@p@" replaced by `pad` filler bytes and "@t@" by a token-shaped string; a marker that is absent
    /// puts the filler, then the token, at the end. The token is built here at run time, so no file holds one.
    private func rawLine(_ step: SimStep) -> [UInt8] {
        var text = step.raw ?? ""
        let filler = String(repeating: "a", count: step.pad ?? 0)
        let token: String
        switch step.token {
        case "bot"?: token = "xox" + "b-sim0"
        case "app"?: token = "xapp" + "-sim0"
        default: token = ""
        }
        if text.contains("@p@") { text = text.replacingOccurrences(of: "@p@", with: filler) } else { text += filler }
        if text.contains("@t@") { text = text.replacingOccurrences(of: "@t@", with: token) } else { text += token }
        return Array(text.utf8)
    }
}
