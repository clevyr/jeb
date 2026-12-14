// Bench (measuring only, JEB_BENCH=<seconds>): renders the scene's layer tree
// offscreen with CARenderer into a Metal texture the size of the main screen, the
// way the window server's compositor does, and reports what it would have to do:
// how many frames had anything to redraw, the dirty area per frame, how long until
// the next change (nextFrameTime), and the CPU time the rendering took. No window
// is shown. JEB_BENCH_FPS sets the tick rate (default 60). JEB_BENCH_SCALE=1 renders
// at one texture pixel per scene pixel (for the parity fixtures: JEB_STORE_PATH a
// fixture store, JEB_NOW its moment, JEB_BENCH_PNG the picture: with JEB_BENCH=0.01 and
// JEB_BENCH_FREEZE=1 that is one PNG of a given moment, as `jebctl screenshot --fixture` runs it).
// Shooter is the one PNG path: the bench's pictures and the app's Save Screenshot.

import AppKit
import Metal
import QuartzCore
import JebSim

/// A layer tree rendered offscreen with CARenderer into a Metal texture, read back as a PNG.
final class Shooter {
    let queue: MTLCommandQueue, texture: MTLTexture, renderer: CARenderer
    let root = CALayer()
    let pxW: Int, pxH: Int

    init?(width: Int, height: Int) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared // read back for the PNG
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        self.queue = queue; self.texture = texture; pxW = width; pxH = height
        renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue as String: queue])
        quiet {
            root.bounds = CGRect(x: 0, y: 0, width: width, height: height) // device pixels here
            root.anchorPoint = .zero
            root.position = .zero
            root.backgroundColor = CGColor(gray: 0, alpha: 1)
            root.isOpaque = true
        }
        renderer.layer = root
        renderer.bounds = root.bounds
    }

    /// The whole tree as it is now, written to `path`.
    func png(to path: String) throws {
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let cb = queue.makeCommandBuffer()!; cb.commit(); cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: pxW * pxH * 4)
        texture.getBytes(&bytes, bytesPerRow: pxW * 4, from: MTLRegionMake2D(0, 0, pxW, pxH), mipmapLevel: 0)
        // The texture's rows run bottom-up here: flip them for the picture.
        let row = pxW * 4
        for y in 0..<(pxH / 2) { for x in 0..<row { bytes.swapAt(y * row + x, (pxH - 1 - y) * row + x) } }
        let ctx = CGContext(data: &bytes, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: pxW * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        guard let image = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw ShotError("could not encode the PNG") }
        try png.write(to: URL(fileURLWithPath: path))
    }
}

struct ShotError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

/// Where Save Screenshot writes: JEB_SHOT_DIR, else ~/Pictures/Jeb.
let screenshotDir = env["JEB_SHOT_DIR"] ?? NSHomeDirectory() + "/Pictures/Jeb"

/// Save Screenshot and the jebctl trigger: what each screen draws now, rendered offscreen (never a screen capture:
/// no other app's windows, no permission) as jeb-<YYYYMMDD-HHMMSS>[-<n>].png, one per screen. The scene is built
/// the way replaceScene builds one (same art, farm, sessions and story, at the screen's layout) and held still.
func saveScreenshots(art: Art, farm: Farm, live: [String: LiveRecord], story: Story) throws -> [String] {
    try FileManager.default.createDirectory(atPath: screenshotDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
    let stamp = f.string(from: Date()), screens = NSScreen.screens
    guard !screens.isEmpty else { throw ShotError("no screens") }
    var paths: [String] = []
    for (i, screen) in screens.enumerated() {
        let s = screen.backingScaleFactor, layout = Layout(screen: screen)
        guard let shooter = Shooter(width: Int(screen.frame.width * s), height: Int(screen.frame.height * s)) else { throw ShotError("no Metal device") }
        let scene = FarmScene(art: art, layout: layout, farm: farm, live: live, story: story, in: shooter.root)
        defer { scene.tearDown() }
        scene.setRunning(false)
        quiet { scene.world.transform = CATransform3DMakeScale(CGFloat(layout.scale), CGFloat(layout.scale), 1) }
        CATransaction.flush()
        let path = screenshotDir + "/jeb-\(stamp)\(screens.count > 1 ? "-\(i + 1)" : "").png"
        try shooter.png(to: path)
        paths.append(path)
    }
    return paths
}

func runBench(seconds: Double, art: Art, farm: Farm, live: [String: LiveRecord], areas: Areas) -> Never {
    guard let screen = NSScreen.screens.first else { log("bench: no screen"); exit(1) }
    let layout = Layout(screen: screen)
    let s = screen.backingScaleFactor
    let unit = env["JEB_BENCH_SCALE"] == "1"
    let pxW = unit ? layout.width : Int(screen.frame.width * s), pxH = unit ? layout.height : Int(screen.frame.height * s)
    guard let shooter = Shooter(width: pxW, height: pxH) else { log("bench: no Metal device or texture"); exit(1) }
    let renderer = shooter.renderer, root = shooter.root
    let story = Story()
    story.noteAreas(areas)
    story.ingest(live: live)
    let scene = FarmScene(art: art, layout: layout, farm: farm, live: live, story: story, in: root)
    quiet {
        let k = unit ? 1 : CGFloat(layout.scale)
        scene.world.transform = CATransform3DMakeScale(k, k, 1)
    }
    // Fixtures: hold the scene exactly as it was built (passes do not move on before the picture).
    if env["JEB_BENCH_FREEZE"] == "1" { scene.setRunning(false) }
    CATransaction.flush()
    let cast = scene.castCount
    log("bench: \(scene.world.sublayers?.count ?? 0) layers, \(scene.animatedLayers) animated, cast \(cast.jeb) Jeb \(cast.blue) Blue (\(cast.jebAll)/\(cast.blueAll) in the tree)")
    // Where things are, for the parity check: the stage strip (scene pixels, bottom-left) and which place is on it.
    let place = scene.placeCount
    print("area theme \(scene.areaThemed ? 1 : 0) placed \(scene.areaPlaced)")
    print("geometry scene \(layout.width) \(layout.height) farm \(scene.valley.farmX) \(scene.valley.road) \(scene.valley.farmWidth) place \(scene.placeKind) roots \(place.roots) farm \(place.farm) camp \(place.camp) road \(place.road)")
    // The story as a scripted day or a fixture sees it (JEB_BENCH_STORY=1): one line a step, flushed.
    let t0 = CACurrentMediaTime()
    func step(_ tag: String) {
        guard env["JEB_BENCH_STORY"] == "1" else { return }
        let c = scene.castCount, p = scene.placeCount
        print(String(format: "step t=%.2f %@ cast=%d/%d tree=%d/%d roots=%d farm=%d camp=%d road=%d sessions=%d %@", CACurrentMediaTime() - t0, tag, c.jeb, c.blue, c.jebAll, c.blueAll,
                     p.roots, p.farm, p.camp, p.road, scene.sessionCount, story.debug))
        fflush(stdout)
    }
    step("start")
    // The store as the app watches it: changes land in the scene (JEB_BENCH_WATCH=1).
    let source = StoreSource(); _ = source.refresh()
    var watcher: StoreWatcher?
    if env["JEB_BENCH_WATCH"] == "1" {
        watcher = StoreWatcher(path: storePath) {
            let c = source.refresh()
            if c.farm || c.live || c.areas {
                if c.areas { story.noteAreas(source.areas) }
                story.ingest(live: source.live)
                scene.apply(farm: source.farm, live: source.live)
                step("store")
            }
        }
        watcher?.start()
        story.onChange = { scene.apply(farm: source.farm, live: source.live); step("story") }
    }
    // Pictures every JEB_BENCH_SHOT_EVERY seconds into JEB_BENCH_SHOTS (a folder), for a look at the dynamics.
    let shotDir = env["JEB_BENCH_SHOTS"], shotEvery = Double(env["JEB_BENCH_SHOT_EVERY"] ?? "") ?? 2
    var nextShot = CACurrentMediaTime() + shotEvery, shots = 0
    func shoot(_ path: String) { try? shooter.png(to: path) }
    let hz = Double(env["JEB_BENCH_FPS"] ?? "") ?? 60
    var frames = 0, dirtyFrames = 0, dirtyArea = 0.0, fullArea = Double(pxW * pxH)
    var nexts: [Double] = []
    var usage0 = rusage(); getrusage(RUSAGE_SELF, &usage0)
    var renderCPU = 0.0
    let tick = 1 / hz
    var next = t0
    while CACurrentMediaTime() - t0 < seconds {
        // Let the run loop run (the scene's callbacks: passes, acts).
        RunLoop.main.run(until: Date(timeIntervalSinceNow: max(0, next - CACurrentMediaTime())))
        next += tick
        let c0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let now = CACurrentMediaTime()
        renderer.beginFrame(atTime: now, timeStamp: nil)
        let dirty = renderer.updateBounds()
        frames += 1
        if !dirty.isEmpty {
            dirtyFrames += 1
            dirtyArea += Double(dirty.width * dirty.height)
            renderer.addUpdate(dirty)
            renderer.render()
        }
        let nt = renderer.nextFrameTime()
        renderer.endFrame()
        renderCPU += Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - c0) / 1e9
        nexts.append(nt.isInfinite ? 999 : max(0, nt - now))
        if let dir = shotDir, CACurrentMediaTime() >= nextShot {
            shots += 1
            shoot("\(dir)/shot-\(String(format: "%03d", shots)).png")
            nextShot += shotEvery
        }
    }
    _ = watcher
    let elapsed = CACurrentMediaTime() - t0
    if let out = env["JEB_BENCH_PNG"] { try? shooter.png(to: out) } // the last frame, for a look
    var usage1 = rusage(); getrusage(RUSAGE_SELF, &usage1)
    func secs(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    let cpu = secs(usage1.ru_utime) + secs(usage1.ru_stime) - secs(usage0.ru_utime) - secs(usage0.ru_stime)
    let sorted = nexts.sorted()
    let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    let idleable = nexts.filter { $0 > tick * 1.5 }.count
    print(String(format: "bench %@: %.0f s at %.0f Hz: %d frames, %d with something to redraw (%.0f%%), dirty area avg %.1f%% of the screen when dirty; next change median %.3f s, %d frames could have been skipped; render CPU %.2f%%, process CPU %.2f%%",
                 animKinds.sorted().joined(separator: ","), elapsed, hz, frames, dirtyFrames, 100 * Double(dirtyFrames) / Double(max(1, frames)),
                 dirtyFrames == 0 ? 0 : 100 * dirtyArea / Double(dirtyFrames) / fullArea, median, idleable, 100 * renderCPU / elapsed, 100 * cpu / elapsed))
    exit(0)
}

// MARK: Sim day (JEB_SIMDAY=<script.json>, with JEB_BENCH set so nothing is written and no holiday is forced)
//
// A scripted day on a manual clock: no window, no scene, no timers, nothing from the wall clock. The script is a JSON
// object { "name", "start": "yyyy-MM-dd HH:mm:ss" (local time), "ops": [...] }. It drives the real Story (ingest, noteAreas,
// tick) and prints one deterministic line per step, plus the pure-rule sections below. desktop/tests/run-simday-test.sh runs
// every script under a fixed TZ and diffs the bytes against desktop/tests/simday-golden.txt.
//
//   live      records: {token: {store fields}} replaces the live set (a token left out is a session that ended). "_ago": seconds
//             back for `at` (default: now), "_said": seconds back for `saidAt`. "areas": {key: {area}} replaces the areas read.
//   patch     token + set: merge fields into one record (a null deletes a field), then ingest.
//   load      file: a fixture store (path under JEB_SIMDAY_ROOT, the desktop/ folder): its live records and areas, then ingest.
//   wait      s: seconds to move on, firing each wake in order; beat: seconds between store re-writes (records re-stamped).
//   jump      to: set the clock to a local time (no wakes fire).
//   print     tag: a step line now.
//   section   name: looks | days | moon | parse (dir) | audit (file, for the areas)
//
// A start place (JEB_PLACE, JEB_PLACE_SINCE) is read once at launch from the environment: the runner sets it from the
// script's sidecar <name>.env file.

private func simLocal(_ s: String) -> Date? {
    let n = s.split(whereSeparator: { " -:T".contains($0) }).compactMap { Int($0) }
    guard n.count >= 3 else { return nil }
    return Calendar.current.date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: n.count > 3 ? n[3] : 0, minute: n.count > 4 ? n[4] : 0, second: n.count > 5 ? n[5] : 0))
}

private func simStamp(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
    return String(format: "%04d-%02d-%02d %02d:%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
}

/// One value as one line, in a fixed order (dictionaries and sets sorted), whatever the type.
func simDescribe(_ v: Any) -> String {
    let m = Mirror(reflecting: v)
    switch m.displayStyle {
    case .optional:
        return m.children.first.map { simDescribe($0.value) } ?? "nil"
    case .collection:
        return "[" + m.children.map { simDescribe($0.value) }.joined(separator: ",") + "]"
    case .set:
        return "{" + m.children.map { simDescribe($0.value) }.sorted().joined(separator: ",") + "}"
    case .dictionary:
        let pairs = m.children.map { c -> (String, String) in
            let kv = Array(Mirror(reflecting: c.value).children)
            return (simDescribe(kv[0].value), simDescribe(kv[1].value))
        }
        return "{" + pairs.sorted { $0.0 < $1.0 }.map { "\($0.0):\($0.1)" }.joined(separator: ",") + "}"
    case .struct, .class, .tuple:
        let parts = m.children.map { c in c.label.map { "\($0)=\(simDescribe(c.value))" } ?? simDescribe(c.value) }
        return (m.displayStyle == .tuple ? "" : "\(m.subjectType)") + "(" + parts.joined(separator: ",") + ")"
    default:
        if v is String { return String(reflecting: v) }
        return String(describing: v)
    }
}

private final class SimDay {
    let clock: ManualSimClock
    let story: Story
    let start: Date
    var raw: [String: [String: Any]] = [:]
    var areasRaw: [String: Any] = [:]
    var changed = false
    var lastDebug = ""
    let root = env["JEB_SIMDAY_ROOT"] ?? "."

    init(start: Date) {
        self.start = start
        clock = ManualSimClock(now: start)
        simClock = clock
        story = Story()
        story.onChange = { [unowned self] in changed = true }
    }

    func step(_ tag: String) {
        let d = story.debug
        lastDebug = d
        print("\(simStamp(clock.now)) +\(String(format: "%.3f", clock.now.timeIntervalSince(start))) \(tag)\(changed ? " *" : "") \(d)")
        changed = false
    }

    /// The records as the mod would have written them now.
    func records() -> [String: LiveRecord] {
        let nowMs = clock.now.timeIntervalSince1970 * 1000
        var out: [String: LiveRecord] = [:]
        for (token, r) in raw {
            var d = r
            d["v"] = 1
            if d["frame"] == nil { d["frame"] = 0 }
            d["at"] = nowMs - ((d.removeValue(forKey: "_ago") as? NSNumber)?.doubleValue ?? 0) * 1000
            if let said = (d.removeValue(forKey: "_said") as? NSNumber)?.doubleValue { d["saidAt"] = nowMs - said * 1000 }
            if let rec = LiveRecord(d) { out[token] = rec }
        }
        return out
    }

    func ingest() { story.ingest(live: records()) }

    func wait(_ seconds: Double, beat: Double?) {
        let target = clock.now.addingTimeInterval(seconds)
        var nextBeat = beat.map { clock.now.addingTimeInterval($0) }
        while true {
            let wake = clock.nextWake.flatMap { $0 <= target ? $0 : nil }
            let b = nextBeat.flatMap { $0 <= target ? $0 : nil }
            if let w = wake, b == nil || w <= b! {
                clock.advanceToNextWake()
                step("wake")
            } else if let t = b {
                clock.now = max(clock.now, t)
                nextBeat = t.addingTimeInterval(beat ?? 1)
                ingest()
                if story.debug != lastDebug { step("beat") }
            } else {
                clock.now = max(clock.now, target)
                break
            }
        }
    }

    func readFixture(_ path: String) -> (live: [String: [String: Any]], areas: [String: Any])? {
        guard let data = FileManager.default.contents(atPath: path), let parts = storeSlices(data) else { return nil }
        var live: [String: [String: Any]] = [:]
        for (t, b) in parts.live { if let o = (try? JSONSerialization.jsonObject(with: b)) as? [String: Any] { live[t] = o } }
        let areas = parts.areas.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        return (live, areas)
    }

    func op(_ o: [String: Any]) {
        switch o["op"] as? String ?? "" {
        case "live":
            raw = (o["records"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
            if let a = o["areas"] as? [String: Any] { areasRaw = a; story.noteAreas(readAreas(a)) }
            ingest()
            step(o["tag"] as? String ?? "live")
        case "patch":
            let token = o["token"] as? String ?? ""
            var r = raw[token] ?? [:]
            for (k, v) in (o["set"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) { if v is NSNull { r[k] = nil } else { r[k] = v } }
            raw[token] = r
            ingest()
            step(o["tag"] as? String ?? "patch \(token)")
        case "load":
            guard let f = readFixture(root + "/" + (o["file"] as? String ?? "")) else { print("load: cannot read \(o["file"] ?? "")"); return }
            raw = f.live; areasRaw = f.areas
            story.noteAreas(readAreas(f.areas))
            ingest()
            step(o["tag"] as? String ?? "load")
        case "wait":
            wait((o["s"] as? NSNumber)?.doubleValue ?? 0, beat: (o["beat"] as? NSNumber)?.doubleValue)
        case "jump":
            if let d = (o["to"] as? String).flatMap(simLocal) { clock.now = d }
            step(o["tag"] as? String ?? "jump")
        case "print":
            step(o["tag"] as? String ?? "print")
        case "section":
            section(o)
        default:
            print("unknown op \(o["op"] ?? "")")
        }
    }

    // MARK: pure-rule sections

    func section(_ o: [String: Any]) {
        let name = o["name"] as? String ?? ""
        print("-- \(name)")
        switch name {
        case "looks": looks()
        case "days": days()
        case "moon": moon()
        case "parse": parse(root + "/" + (o["dir"] as? String ?? "src/fixtures"))
        case "audit":
            let areas = (o["file"] as? String).flatMap { readFixture(root + "/" + $0) }.map { readAreas($0.areas) } ?? [:]
            if let art = simArt { Story.audit(art: art, areas: areas) } else { print("audit: no art") }
        default: print("unknown section")
        }
    }

    /// looksOf across every unlock, a week in four months, every half hour; a line only where the looks change.
    func looks() {
        let unlocks = ["creek", "washday", "deer", "woodpile", "garden", "birdhouse", "cardinal", "owl", "butterflies", "drift", "afterrain", "shootingstar",
                       "mug", "midnightcoffee", "lunch", "napchair", "porchlight", "sundayhat", "postcard", "anniversary"]
        var farm = Farm()
        farm.unlocks = unlocks; farm.upgrades = ["chair"]; farm.since = "2024-08-14"; farm.pile = 3
        for (variant, flags) in [("on", (true, true, 3)), ("off", (false, false, 0))] {
            for (year, month) in [(2027, 1), (2026, 4), (2026, 8), (2026, 11)] {
                print("looks \(variant) \(year)-\(month)")
                var prev = ""
                for day in 11...17 {
                    for slot in 0..<48 {
                        guard let t = Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: slot / 2, minute: slot % 2 * 30)) else { continue }
                        farm.coffee = dateKeyOf(t)
                        let list = looksOf(farm, now: t, rainbow: flags.0, wet: flags.1, star: flags.2).map { "\($0.id)\($0.n == 0 ? "" : ":\($0.n)")" }.joined(separator: ",")
                        if list != prev {
                            let wd = Calendar.current.component(.weekday, from: t)
                            print("  \(simStamp(t).dropLast(3)) wd\(wd) \(list.isEmpty ? "-" : list)")
                            prev = list
                        }
                    }
                }
            }
        }
    }

    /// Day flags, holiday windows and the festival tint at their edge dates.
    func days() {
        var dates = Set<String>()
        func add(_ y: Int, _ m: Int, _ d: Int) {
            guard let t = Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) else { return }
            dates.insert(simStamp(t))
        }
        for (m, d) in [(10, 24), (10, 25), (10, 26), (11, 25), (11, 26), (11, 27), (12, 19), (12, 20), (12, 26), (12, 27), (2, 1), (2, 2), (2, 3)] { add(2026, m, d) }
        for year in [2026, 2027] {
            for w in Holiday.windows(startYear: year) {
                for day in [w.start, w.coreFrom, w.coreTo, w.end] { for off in [-1, 0, 1] where off == 0 || day == w.start || day == w.end {
                    guard let base = Calendar.current.date(from: DateComponents(year: day.y, month: day.m, day: day.d, hour: 12)),
                          let t = Calendar.current.date(byAdding: .day, value: off, to: base) else { continue }
                    dates.insert(simStamp(t))
                } }
            }
        }
        var farm = Farm()
        farm.festival = (d: "2026-10-21", tint: "gold")
        for stamp in dates.sorted() {
            guard let t = simLocal(stamp) else { continue }
            let f = DayFlags(t)
            print("\(stamp.prefix(10)) pumpkin=\(f.isPumpkin) thanks=\(f.isThanksgiving) xmas=\(f.isChristmas) groundhog=\(f.isGroundhog) holidays=\(Holiday.active(on: t, calendar: .current).joined(separator: ","))")
        }
        for d in 20...22 {
            if let t = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: d, hour: 9)) { print("festival 2026-10-\(d) tint=\(farm.festivalTint(now: t))") }
        }
    }

    /// The moon's frame for 30 days, and which hours are night.
    func moon() {
        var frames: [String] = []
        for d in 0..<30 {
            guard let t = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1 + d, hour: 12)) else { continue }
            frames.append("\(moonPhase(t))")
        }
        print("moon 2026-12-01..30 \(frames.joined(separator: ""))")
        print("night " + (0..<24).map { isNightHour($0) ? "N" : "d" }.joined())
    }

    /// Farm, LiveRecord and Area as parsed from every fixture store.
    func parse(_ dir: String) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".store.json") }.sorted()
        for n in names {
            guard let data = FileManager.default.contents(atPath: dir + "/" + n), let parts = storeSlices(data) else { print("\(n): unreadable"); continue }
            print("fixture \(n)")
            if let b = parts.farm, let o = (try? JSONSerialization.jsonObject(with: b)) as? [String: Any] { print("  \(simDescribe(Farm(o)))") }
            for t in parts.live.keys.sorted() {
                let rec = (try? JSONSerialization.jsonObject(with: parts.live[t]!)).flatMap { $0 as? [String: Any] }.flatMap(LiveRecord.init)
                print("  live:\(t) \(rec.map(simDescribe) ?? "nil")")
            }
            if let b = parts.areas, let o = (try? JSONSerialization.jsonObject(with: b)) as? [String: Any] {
                for (k, a) in readAreas(o).sorted(by: { $0.key < $1.key }) { print("  area:\(k) \(simDescribe(a))") }
            }
        }
    }
}

private var simArt: Art?

/// JEB_SIMDAY: run the script and exit. Needs the art only for the audit section.
func runSimDay(script path: String, art: Art) -> Never {
    simArt = art
    guard let data = FileManager.default.contents(atPath: path), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let start = (o["start"] as? String).flatMap(simLocal) else { log("simday: cannot read the script \(path)"); exit(1) }
    print("== \(o["name"] as? String ?? path)")
    let day = SimDay(start: start)
    for op in (o["ops"] as? [Any] ?? []).compactMap({ $0 as? [String: Any] }) { day.op(op) }
    exit(0)
}
