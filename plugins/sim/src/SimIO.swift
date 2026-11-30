// Everything the simulator does outside the pure core: the command line, the file descriptors, the signal
// and the real-time watchdog. Files are written only under JEB_CONNECTOR_DATA, and not at all when it is unset.

import Foundation

struct SimOptions: Equatable {
    enum Mode: Equatable { case scenario(String), live, setup, forget, job(String) }
    var mode: Mode
    var seed: Int?
    var scenariosDir: String?
    var lifetimeMs: Int?

    /// The arguments after the program name; nil when they are not a command the simulator knows.
    static func parse(_ args: [String]) -> SimOptions? {
        guard let first = args.first else { return nil }
        if first == "setup" || first == "forget" { return args.count == 1 ? SimOptions(mode: first == "setup" ? .setup : .forget) : nil }
        if first == "job" { return args.count == 2 ? SimOptions(mode: .job(args[1])) : nil }
        guard first == "serve" else { return nil }
        var mode: Mode?
        var o = SimOptions(mode: .live)
        var i = 1
        while i < args.count {
            let flag = args[i]
            if flag == "--live" { mode = .live; i += 1; continue }
            guard i + 1 < args.count else { return nil }
            let value = args[i + 1]
            switch flag {
            case "--scenario": mode = .scenario(value)
            case "--seed": guard let n = Int(value) else { return nil }; o.seed = n
            case "--scenarios": o.scenariosDir = value
            case "--lifetime-ms": guard let n = Int(value), n > 0 else { return nil }; o.lifetimeMs = n
            default: return nil
            }
            i += 2
        }
        guard let m = mode else { return nil }
        o.mode = m
        return o
    }
}

final class SimIO {
    let dataDir: String?

    init(dataDir: String?) {
        self.dataDir = dataDir
        if let d = dataDir {
            try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    static func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var off = 0
        return bytes.withUnsafeBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return true }
            while off < buf.count {
                let n = Darwin.write(fd, base + off, buf.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                off += n
            }
            return true
        }
    }

    /// stdout is the protocol; a failed write means the host is gone.
    func write(_ bytes: [UInt8]) {
        if !Self.writeAll(1, bytes) {
            log("stdout closed")
            finish(1)
        }
    }

    func writeErr(_ bytes: [UInt8]) { _ = Self.writeAll(2, bytes) }

    /// Appends to a file under the data directory; does nothing without one.
    func append(_ name: String, _ bytes: [UInt8]) {
        guard let dir = dataDir else { return }
        let fd = open(dir + "/" + name, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        _ = Self.writeAll(fd, bytes)
        close(fd)
    }

    func log(_ s: String) { append("events.log", Array((s + "\n").utf8)) }

    func finish(_ code: Int32) -> Never {
        log("exit \(code)")
        Darwin.exit(code)
    }

    /// argv.txt, env.txt (names only, never values) and fds.txt (open descriptors above 2), written before anything else opens one.
    func writeStartSnapshot() {
        append("argv.txt", Array((CommandLine.arguments.joined(separator: "\n") + "\n").utf8))
        let names = ProcessInfo.processInfo.environment.keys.sorted()
        append("env.txt", Array(names.map { $0 + "\n" }.joined().utf8))
        var open: [String] = []
        for fd in 3..<256 where fcntl(Int32(fd), F_GETFD) != -1 { open.append(String(fd) + "\n") }
        append("fds.txt", Array(open.joined().utf8))
    }
}

final class SimRunner {
    private let io: SimIO
    private let q = DispatchQueue(label: "jeb-sim")
    private var core: SimCore
    private var live: SimLiveGen?
    private let lifetimeMs: Int?
    private var termSource: DispatchSourceSignal?

    init(scenario: SimScenario, options: SimOptions, isLive: Bool, io: SimIO) {
        self.io = io
        core = SimCore(scenario: scenario, seed: options.seed)
        if isLive { live = SimLiveGen(seed: UInt64(bitPattern: Int64(options.seed ?? scenario.seed))) }
        // a scenario run always has a lifetime, so an orphaned simulator dies; a live run has one only when asked
        lifetimeMs = options.lifetimeMs ?? scenario.lifetimeMs ?? (isLive ? nil : SimScenario.defaultLifetimeMs)
    }

    func run() -> Never {
        if live == nil { io.writeStartSnapshot() }
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: q)
        src.setEventHandler { [self] in
            io.log("sigterm")
            if core.scenario.onShutdown == .comply { io.finish(143) }
        }
        src.resume()
        termSource = src
        if let ms = lifetimeMs {
            let io = self.io
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(ms)) {
                io.log("watchdog")
                io.log("exit 124")
                _exit(124)
            }
        }
        q.async { [self] in apply(core.start()) }
        if !core.scenario.noRead { startReader() }
        dispatchMain()
    }

    private func startReader() {
        let io = self.io
        let thread = Thread { [self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            var acc: [UInt8] = []
            while true {
                let n = read(0, &buf, buf.count)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if n == 0 { break }
                let chunk = Array(buf[0..<n])
                io.append("received.ndjson", chunk)
                acc += chunk
                while let nl = acc.firstIndex(of: 0x0A) {
                    let line = Array(acc[0..<nl])
                    acc.removeSubrange(0...nl)
                    q.async { [self] in handle(line) }
                }
                if acc.count > (1 << 20) { acc.removeAll() }
            }
            q.async { [self] in apply(core.eof()) }
        }
        thread.start()
    }

    private func handle(_ line: [UInt8]) {
        let was = core.initialized
        apply(core.received(line))
        if live != nil, !was, core.initialized { scheduleLive() }
    }

    private func scheduleLive() {
        guard let item = live?.next() else { return }
        q.asyncAfter(deadline: .now() + .milliseconds(item.delayMs)) { [self] in
            guard !core.exited else { return }
            io.write(item.line)
            scheduleLive()
        }
    }

    private func apply(_ outs: [SimOut]) {
        for out in outs {
            switch out {
            case .write(let bytes): io.write(bytes)
            case .stderr(let bytes): io.writeErr(bytes)
            case .record(let s):
                if s == "ack" { live?.ack() }
                if !s.hasPrefix("expect:") { io.log(s) }
            case .exit(let code): io.finish(code)
            case .abort:
                io.log("abort")
                kill(getpid(), SIGKILL)   // dies by a signal like a crash, without a crash report
            }
        }
    }
}
