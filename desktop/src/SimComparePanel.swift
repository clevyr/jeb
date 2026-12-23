// SimComparePanel.swift: the dev-only sim comparison (docs/design/story-engine.md chunk 3.14). A panel from the Dev menu plays
// `jebsim play --days 7 --seed 1` in the running build and shows what changed since the saved baseline. `dev/run sim` shares the baseline
// files in <home>/sim. Only Save as Baseline replaces one. SimBaseline is tested by run-inspector-test.sh (D7).
// The whole file is wrapped in #if JEB_DEV_BUILD, which only dev/run sets, so a release binary carries none of it
// (dev/release/devscan.sh checks that).
#if JEB_DEV_BUILD
import AppKit
import JebSim

/// The saved play outputs in <home>/sim, one per setting (SimCompare.baselineName).
struct SimBaseline {
    let folder: String
    init(home: String) { folder = home + "/sim" }

    /// The same text `jebsim play --days 7 --seed 1` prints in `zone`.
    static func play(zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var out = ""
        SimPlay.run(days: 7, seed: 1, creative: false, calendar: calendar, out: { out += $0 + "\n" })
        return out
    }

    /// Compares `play` with its baseline; with none yet, saves it as the baseline.
    func check(_ play: String) -> [String] {
        guard let path = path(play) else { return ["The run has no header line."] }
        guard FileManager.default.fileExists(atPath: path) else {
            return [save(play) ? "Saved this run as the baseline. Change the sim, relaunch with dev/run and open this again." : "Could not save the baseline to \(path)."]
        }
        guard let before = try? String(contentsOfFile: path, encoding: .utf8) else { return ["Could not read the baseline \(path)."] }
        switch SimCompare.compare(before: before, after: play) {
        case .same: return ["No change since the baseline."]
        case .changed(let lines): return lines
        case .invalid(let why): return ["Could not compare with the baseline \(path): \(why)"]
        }
    }

    /// Makes `play` the baseline: folder 0700, file 0600, written whole or not at all.
    func save(_ play: String) -> Bool {
        guard let path = path(play) else { return false }
        mkdir(folder, 0o700)
        let tmp = path + ".\(getpid()).tmp"
        guard FileManager.default.createFile(atPath: tmp, contents: Data(play.utf8), attributes: [.posixPermissions: 0o600]) else { return false }
        if rename(tmp, path) == 0 { return true }
        unlink(tmp)
        return false
    }

    private func path(_ play: String) -> String? { SimCompare.baselineName(play).map { folder + "/" + $0 } }
}

/// The comparison window: monospaced text, Run Again and Save as Baseline. The sim plays off the main thread.
final class SimComparePanel: NSObject {
    private let baseline: SimBaseline
    private let panel: NSPanel
    private let text = NSTextView()
    private var saveButton = NSButton()
    private var runButton = NSButton()
    private var play: String?

    init(baseline: SimBaseline) {
        self.baseline = baseline
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered, defer: false)
        super.init()
        panel.title = "What Changed in the Sim"
        panel.isReleasedWhenClosed = false
        runButton = NSButton(title: "Run Again", target: self, action: #selector(run))
        saveButton = NSButton(title: "Save as Baseline", target: self, action: #selector(save))
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        text.autoresizingMask = [.width]
        let stack = NSStackView(views: [NSStackView(views: [runButton, saveButton]), scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = stack
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16)])
    }

    func show() {
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        run()
    }

    @objc private func run() {
        guard runButton.isEnabled else { return }
        runButton.isEnabled = false
        saveButton.isEnabled = false
        text.string = "Playing 7 days…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let play = SimBaseline.play()
            DispatchQueue.main.async { self?.finish(play) }
        }
    }

    private func finish(_ play: String) {
        self.play = play
        text.string = baseline.check(play).joined(separator: "\n")
        runButton.isEnabled = true
        saveButton.isEnabled = true
    }

    @objc private func save() {
        guard let play else { return }
        text.string = baseline.save(play) ? "Saved this run as the baseline." : "Could not save the baseline in \(baseline.folder)."
    }
}
#endif
