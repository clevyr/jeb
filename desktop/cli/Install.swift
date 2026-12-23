// Install: `jebctl install` and `jebctl uninstall` for an unpacked release bundle (~/.jeb/versions/<tag>), with the
// jebctl link, the PATH line of the shell profile and the state-folder move.
// One command does the whole install and uninstall; the git-clone layout and dev mode are gone (plan D1). The app is never
// compiled: the bundle's own `jebctl apply` gates the prebuilt one and swaps it in.
import Foundation

let installUsage = "usage: jebctl install [--repin] [--add-path[=zsh,bash,fish,nu]] [--no-add-path] [--no-agents] [--dry-run] [--verbose] [--plain]"
let addPathUsage = "usage: jebctl add-path [zsh,bash,fish,nu] [--dry-run]"
let uninstallUsage = "usage: jebctl uninstall [--purge] [--delete-world] [--purge-farm] [--remove-files] [--dry-run] [--verbose] [--plain]"

/// The folder this jebctl's bundle is unpacked in (<root>/desktop/bin/jebctl); it holds bundle.json when this is one.
func bundleRoot() -> String { (codeDir() as NSString).deletingLastPathComponent }

/// Set while the old agents are booted out and the install has not yet replaced them: a failure puts them back.
var installFailHook: (() -> Void)?

/// An install that cannot go on: the open step line is closed with "failed", then the reason on stderr.
func installFail(_ msg: String) -> Never {
    if openLine { fin("failed") }
    installFailHook?()
    die(msg)
}

/// What the hints say to run: `jebctl` when the jebctl on PATH is this one (or the live one), else the absolute path of the
/// jebctl that works (the live one once installed, the standalone's own copy before that).
func selfCommand() -> String {
    if let w = which("jebctl") {
        let exe = CommandLine.arguments[0]
        let me = pyRealpath(exe.contains("/") ? exe : (which(exe) ?? exe))
        if pyRealpath(w) == me || isMe(w) { return "jebctl" }
    }
    return liveValid() ? liveJebctl : toolsDir() + "/jebctl"
}

// ---- the state folder ----

/// Move the old state folder to ~/Library/Application Support/Jeb (once), then follow it. Returns the status.
@discardableResult
func migrateHome() -> String {
    let r = migrate(log: { detail($0) }, dry: dryRun)
    if r == "moved" || r == "failed" { setHome(resolveHome()) }
    return r
}

/// True when the old state folder is still to be moved.
func stateMovePending() -> Bool {
    (envVar("JEB_HOME") ?? "").isEmpty && isRealDir(oldPath()) && !lexists(newPath())
}

/// The state-folder move as its own install step: "state folder ... ok (moved from ~/.claude/jeb-desktop)". Nothing is
/// printed when there is nothing to move; the full sentences show with --verbose.
func moveStateFolderStep() {
    guard stateMovePending() else { return }
    let from = shortPath(oldPath())
    lead("state folder")
    switch migrateHome() {
    case "moved": fin("ok (moved from \(from))")
    case "would move": fin("would move from \(from)")
    case "busy": fin("kept (an update is running; the next run moves it)")
    default: fin("kept (could not move it; Jeb carries on from \(from))")
    }
}

// ---- the jebctl link and PATH ----

let pathMark = "# added by Jeb's ./install"

func binDir() -> String { envVar("JEB_BIN_DIR").flatMap { $0.isEmpty ? nil : $0 } ?? expandUser("~/.local/bin") }
func linkPath() -> String { binDir() + "/jebctl" }

func isSymlink(_ p: String) -> Bool {
    var st = stat()
    return lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
}

func isDir(_ p: String) -> Bool {
    var st = stat()
    return stat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
}

/// Same file as the live jebctl (the stable ~/.jeb/current path), however the path is spelled.
func isMe(_ path: String) -> Bool {
    var a = stat(), b = stat()
    return stat(path, &a) == 0 && stat(liveJebctl, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
}

/// none | ours | older (a link to another Jeb clone's or bundle's jebctl) | foreign (anything else: leave it).
func linkState() -> String {
    let p = linkPath()
    if !lexists(p) { return "none" }
    if !isSymlink(p) { return "foreign" }
    let r = pyRealpath(p)
    if pyRealpath(liveJebctl) == r || isMe(p) { return "ours" }
    if danglingOlderLink(p) { return "older" }
    return jebctlShape(r) ? "older" : "foreign"
}

/// A path that ends in desktop/jebctl (a git clone's Python jebctl) or desktop/bin/jebctl (a bundle's).
private func jebctlShape(_ r: String) -> Bool {
    let dir = (r as NSString).deletingLastPathComponent
    let d = (dir as NSString).lastPathComponent, up = ((dir as NSString).deletingLastPathComponent as NSString).lastPathComponent
    return (r as NSString).lastPathComponent == "jebctl" && (d == "desktop" || (d == "bin" && up == "desktop"))
}

/// A link whose target is gone (the clone moved to ~/jeb.old): still Jeb's own when it pointed at a jebctl of an old
/// install, under ~/jeb, ~/jeb.old*, ~/jeb-repo.old* or ~/.jeb/repo*.
private func danglingOlderLink(_ p: String) -> Bool {
    guard !FileManager.default.fileExists(atPath: p), let t = try? FileManager.default.destinationOfSymbolicLink(atPath: p) else { return false }
    let full = normPath(t.hasPrefix("/") ? t : (p as NSString).deletingLastPathComponent + "/" + t), h = homeDir()
    guard jebctlShape(full) else { return false }
    return full.hasPrefix(h + "/jeb/") || full.hasPrefix(h + "/jeb.old") || full.hasPrefix(h + "/jeb-repo.old") || full.hasPrefix(h + "/.jeb/repo")
}

/// Link ~/.local/bin/jebctl to the live jebctl. True when it is (or, in a dry run, would be) ours.
func linkJebctl() -> Bool {
    let p = linkPath(), st = linkState()
    if st == "ours" {
        detail("\(p) already points here")
        return true
    }
    if st == "foreign" {
        say("warning: \(p) exists and is not a link to a Jeb jebctl; left alone, so `jebctl` is not set up (run \(liveJebctl))")
        return false
    }
    detail("link \(p) -> \(liveJebctl)" + (st == "older" ? " (replaces the link to \(pyRealpath(p)))" : ""))
    if !dryRun {
        try? FileManager.default.createDirectory(atPath: binDir(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let tmp = p + ".tmp"
        unlink(tmp)
        guard symlink(liveJebctl, tmp) == 0, rename(tmp, p) == 0 else { installFail("cannot link \(p): \(String(cString: strerror(errno)))") }
    }
    return true
}

/// `install --no-agents` also links jebctl and writes the PATH line, so those targets (JEB_BIN_DIR, JEB_PROFILE, ZDOTDIR,
/// XDG_CONFIG_HOME and the shells' folders) must sit inside the sandbox HOME too. The reason to refuse, or nil.
func checkSandboxLinks() -> String? {
    let me = pyRealpath(homeDir())
    var places = [("JEB_BIN_DIR", binDir())]
    if let p = envVar("JEB_PROFILE"), !p.isEmpty {      // pathFile gives that one file for every shell: the shells' own folders are never written
        places.append(("JEB_PROFILE", (p as NSString).deletingLastPathComponent))
    } else {
        places += [("ZDOTDIR", zshDir()), ("the fish config folder", fishDir()), ("the nushell config folder", nuDir())]
    }
    for (what, p) in places {
        let r = pyRealpath(p)
        if r != me && !r.hasPrefix(me + "/") { return "--no-agents: \(what) (\(p)) is outside the sandbox HOME \(me)" }
    }
    return nil
}

func onPath(_ d: String) -> Bool {
    let want = pyRealpath(d)
    return (envVar("PATH") ?? "").split(separator: ":").contains { pyRealpath(expandUser(String($0))) == want }
}

let pathShells = ["zsh", "bash", "fish", "nu"]

/// One place the PATH line goes: shell (zsh|bash|fish|nu|sh, or "profile" for JEB_PROFILE), its file, and whether
/// the file already has Jeb's line.
struct PathTarget: Equatable {
    var shell: String, file: String, has: Bool
}

/// ZDOTDIR when set, else ~.
func zshDir() -> String { envVar("ZDOTDIR").flatMap { $0.isEmpty ? nil : $0 } ?? expandUser("~") }
func xdgConfig() -> String? { envVar("XDG_CONFIG_HOME").flatMap { $0.isEmpty ? nil : $0 } }
func fishDir() -> String { (xdgConfig() ?? expandUser("~/.config")) + "/fish" }
/// nushell's own rule (nu-path): XDG_CONFIG_HOME/nushell when that is an absolute path, else the macOS default.
func nuDir() -> String { xdgConfig().flatMap { $0.hasPrefix("/") ? $0 + "/nushell" : nil } ?? expandUser("~/Library/Application Support/nushell") }

/// The files a login bash reads, first existing wins (macOS bash: ~/.bash_profile, else ~/.bash_login, else ~/.profile).
func bashCandidates() -> [String] { [".bash_profile", ".bash_login", ".profile"].map { expandUser("~/" + $0) } }

/// The file Jeb's PATH line goes in for a shell (JEB_PROFILE overrides every one). bash: the first of its login files that
/// exists, else ~/.bash_profile, so a new ~/.bash_profile never hides an existing ~/.bash_login or ~/.profile.
func pathFile(_ shell: String) -> String {
    if let p = envVar("JEB_PROFILE"), !p.isEmpty { return p }
    switch shell {
    case "zsh": return zshDir() + "/.zprofile"
    case "bash": return bashCandidates().first { FileManager.default.fileExists(atPath: $0) } ?? expandUser("~/.bash_profile")
    case "fish": return fishDir() + "/conf.d/jeb.fish"
    case "nu": return nuDir() + "/env.nu"
    default: return expandUser("~/.profile")
    }
}

/// Whether the shell has a config already (so Jeb never creates config for a shell the user does not use).
func shellConfigured(_ shell: String) -> Bool {
    let fm = FileManager.default
    switch shell {
    case "zsh": return fm.fileExists(atPath: zshDir() + "/.zprofile") || fm.fileExists(atPath: zshDir() + "/.zshrc")
    case "bash": return ([".bash_profile", ".bash_login", ".bashrc"].map { expandUser("~/" + $0) }).contains { fm.fileExists(atPath: $0) }   // not ~/.profile: zsh users have one too
    case "fish": return isDir(fishDir())
    case "nu": return isDir(nuDir())
    default: return false
    }
}

func exportLine() -> String {
    let d = binDir()
    return d == expandUser("~/.local/bin") ? "export PATH=\"$HOME/.local/bin:$PATH\"" : "export PATH=" + shQuote(d) + ":\"$PATH\""
}

/// A word for fish: as it is when plain, else in single quotes (inside them fish knows only \\ and \' as escapes).
func fishQuote(_ s: String) -> String {
    shQuote(s) == s ? s : "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
}

/// A string for nushell: double quotes when that needs no escaping, else a raw string r#'...'# (more # than any '# inside).
func nuQuote(_ s: String) -> String {
    if !s.contains("\"") && !s.contains("\\") { return "\"" + s + "\"" }
    var n = 1
    while s.contains("'" + String(repeating: "#", count: n)) { n += 1 }
    let h = String(repeating: "#", count: n)
    return "r" + h + "'" + s + "'" + h
}

/// The line after pathMark, in the shell's own syntax (sh for zsh, bash, ~/.profile and JEB_PROFILE).
func pathLine(_ shell: String) -> String {
    let d = binDir(), dflt = d == expandUser("~/.local/bin")
    switch shell {
    case "fish": return "fish_add_path -g " + (dflt ? "~/.local/bin" : fishQuote(d))
    case "nu":
        let p = dflt ? "(\"~/.local/bin\" | path expand)" : nuQuote(d)   // not $nu.home-path: gone in nushell 0.117
        return "$env.PATH = ($env.PATH | split row (char esep) | prepend \(p) | uniq)"
    default: return exportLine()
    }
}

func isPathLine(_ l: String) -> Bool { l.hasPrefix("export PATH=") || l.hasPrefix("$env.PATH = ") || l.hasPrefix("fish_add_path ") }

/// One target: the shell's file (default: pathFile) and whether it already has Jeb's line (fish: as its first line).
func pathTarget(_ s: String, file: String? = nil) -> PathTarget {
    let f = file ?? pathFile(s), text = readText(f) ?? ""
    let has = s == "fish" ? profileLines(text).first.map { bare($0) == pathMark } ?? false : profileLines(text).contains { bare($0) == pathMark }
    return PathTarget(shell: s, file: f, has: has)
}

/// The targets with one per file (two shells can share ~/.profile, or a link can point one profile at another), the first
/// kept; a plain sh target gives way to a named shell's. Files are compared by their resolved path.
func uniqueByFile(_ ts: [PathTarget]) -> [PathTarget] {
    let named = Set(ts.filter { $0.shell != "sh" }.map { pyRealpath($0.file) })
    var seen = Set<String>()
    return ts.filter { t in
        let r = pyRealpath(t.file)
        return (t.shell != "sh" || !named.contains(r)) && seen.insert(r).inserted
    }
}

/// The login shell (zsh|bash|fish|nu, else sh) and every shell of the four that has a config, in that order; or `only`
/// as given. JEB_PROFILE: its one file.
func pathTargets(_ only: [String]?) -> [PathTarget] {
    if let p = envVar("JEB_PROFILE"), !p.isEmpty { return [pathTarget("profile")] }
    var shells: [String] = []
    if let o = only {
        shells = o
    } else {
        let sh = ((envVar("SHELL") ?? "") as NSString).lastPathComponent
        shells.append(pathShells.contains(sh) ? sh : "sh")
        shells += pathShells.filter { shellConfigured($0) }
    }
    var seen = Set<String>()
    return uniqueByFile(shells.filter { seen.insert($0).inserted }.map { pathTarget($0) })
}

/// Every place Jeb's line may be (uninstall looks in all of them, bash's three login files included: an older install
/// may have written to any of them).
func allPathTargets() -> [PathTarget] {
    if envVar("JEB_PROFILE").map({ !$0.isEmpty }) == true { return pathTargets(nil) }
    return uniqueByFile(pathTargets(["zsh"]) + bashCandidates().map { pathTarget("bash", file: $0) } + pathTargets(["fish", "nu", "sh"]))
}

/// A comma list of zsh|bash|fish|nu; nil when a name is not one of them.
func parseShellList(_ s: String) -> [String]? {
    let l = s.split(separator: ",", omittingEmptySubsequences: false).map { String($0) }
    return !l.isEmpty && l.allSatisfy({ pathShells.contains($0) }) ? l : nil
}

let shellListError = "use zsh, bash, fish or nu"

/// What the PATH flags of one command line ask: --add-path[=zsh,fish], --no-add-path.
struct PathFlags: Equatable {
    var add = false, no = false
    var shells: [String]?
    var error: String?

    /// True when `a` is one of the three flags (a bad list or a clash sets `error`).
    mutating func take(_ a: String) -> Bool {
        if a == "--add-path" { add = true } else if a == "--no-add-path" { no = true } else if a.hasPrefix("--add-path=") {
            add = true
            let v = String(a.dropFirst("--add-path=".count))
            if let l = parseShellList(v) { shells = l } else if error == nil { error = "unknown shell in \(a) (\(shellListError))" }
        } else { return false }
        if add && no && error == nil { error = "--add-path and --no-add-path cannot be used together" }
        return true
    }

    /// What the bundle's own install is told.
    var forward: [String] { (add ? ["--add-path" + (shells.map { "=" + $0.joined(separator: ",") } ?? "")] : []) + (no ? ["--no-add-path"] : []) }
}

/// The profile's lines with their newlines kept (str.splitlines(keepends=True) for "\n").
func profileLines(_ text: String) -> [String] {
    var out: [String] = [], cur = ""
    for c in text {
        cur.append(c)
        if c == "\n" { out.append(cur); cur = "" }
    }
    if !cur.isEmpty { out.append(cur) }
    return out
}

func bare(_ l: String) -> String { l.hasSuffix("\n") ? String(l.dropLast()) : l }

/// Copy the profile aside before it is changed. False when that fails: the profile is then left as it is.
func backupProfile(_ prof: String) -> Bool {
    let dest = backupName((prof as NSString).lastPathComponent + "." + Clock.strftime("%Y%m%d-%H%M%S"), "bak")
    do { try copyFile2(prof, dest) } catch { return false }
    detail("  backup: " + dest)
    return true
}

/// False when the file cannot be opened for writing.
func writeProfile(_ prof: String, _ text: String) -> Bool {
    // in place (not a rename): a profile that is a link into a dotfiles folder stays one
    guard let h = FileHandle(forWritingAtPath: prof) ?? (lexists(prof) || !FileManager.default.createFile(atPath: prof, contents: nil) ? nil : FileHandle(forWritingAtPath: prof)) else {
        return false
    }
    h.truncateFile(atOffset: 0)
    h.write(Data(text.utf8))
    h.closeFile()
    return true
}

/// The step text for a profile Jeb could not write (classifyStep reads it as failed).
func unwritableStep(_ prof: String) -> String { "could not write \(prof)" }

/// The step text for a profile Jeb could not back up, or read (classifyStep reads both as failed).
func backupFailedStep(_ prof: String) -> String { "could not back up \(prof)" }
func unreadableStep(_ prof: String) -> String { "could not read \(prof)" }

/// A profile Jeb could not back up (so it is left as it is) or read: a warning line, or in pretty mode a failed step.
func reportProfileProblem(_ step: String, _ plain: String) {
    if Style.pretty { Style.step("PATH setup", step) } else { say(plain) }
}
func reportBackupFailed(_ prof: String) {
    reportProfileProblem(backupFailedStep(prof), "warning: could not back up \(prof); left it as it is")
}

/// A profile Jeb could not write: a warning line, or in pretty mode a failed step (so the ending is not "All set").
func reportUnwritable(_ prof: String) {
    if Style.pretty {
        Style.step("PATH setup", unwritableStep(prof))
    } else {
        say("warning: cannot write \(prof); check its permissions")
    }
}

enum ProfileResult: Equatable { case wrote, already, leftAlone, failed }

/// Add Jeb's lines to one target. wrote also covers a dry run that would write.
@discardableResult
func addToProfile(_ t: PathTarget) -> ProfileResult {
    let prof = t.file, read = readText(prof), text = read ?? ""
    if t.shell == "fish" && lexists(prof) && !t.has {
        say("\(prof) exists and is not Jeb's; left alone, so fish is not set up")
        return .leftAlone
    }
    if read == nil && lexists(prof) {   // never overwrite what could not be read
        reportProfileProblem(unreadableStep(prof), "warning: cannot read \(prof); check its permissions")
        return .failed
    }
    if t.has || (t.shell != "fish" && profileLines(text).contains { bare($0) == pathMark }) {
        say("\(prof) already has the PATH line; open a new terminal")
        return .already
    }
    let body = pathMark + "\n" + pathLine(t.shell) + "\n"
    detail("add to \(prof): \(pathMark) / \(pathLine(t.shell))")
    if dryRun { return .wrote }
    try? FileManager.default.createDirectory(atPath: (prof as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    if t.shell != "fish" && !text.isEmpty && !backupProfile(prof) {
        reportBackupFailed(prof)
        return .failed
    }
    let ok = writeProfile(prof, t.shell == "fish" ? body : text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + body)
    if !ok { reportUnwritable(prof) }
    return ok ? .wrote : .failed
}

/// Jeb's mark line and the PATH line after it, taken out of the profile's lines.
func withoutJebLines(_ lines: [String]) -> [String] {
    var out: [String] = [], i = 0
    while i < lines.count {
        if bare(lines[i]) == pathMark {
            i += i + 1 < lines.count && isPathLine(lines[i + 1]) ? 2 : 1
        } else {
            out.append(lines[i])
            i += 1
        }
    }
    return out
}

/// Take Jeb's lines out of one target (just the block; the file goes only when it is Jeb's jeb.fish with nothing else in it,
/// and a foreign one stays).
func removePathFrom(_ t: PathTarget) {
    guard t.has else { return }
    let prof = t.file, out = withoutJebLines(profileLines(readText(prof) ?? ""))
    if t.shell == "fish" && out.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
        detail("remove \(prof)")
        if !dryRun { unlink(prof) }
        return
    }
    detail("remove the PATH lines from \(prof)")
    if !dryRun {
        if !backupProfile(prof) { reportBackupFailed(prof) } else if !writeProfile(prof, out.joined()) { reportUnwritable(prof) }
    }
}

func removeFromProfile() { allPathTargets().forEach(removePathFrom) }

/// The PATH step. False when a file could not be written, or (for shells named in `only`) was left alone.
@discardableResult
func pathStep(add: Bool, only: [String]? = nil) -> Bool {
    let d = binDir()
    if onPath(d) && only == nil {   // named shells are written even when this shell already has it
        detail("\(d) is on PATH")
        return true
    }
    if add {
        let results = pathTargets(only).map { addToProfile($0) }
        let ok = !results.contains(.failed) && (only == nil || !results.contains(.leftAlone))
        if dryRun { return ok }
        if Style.pretty {   // checked, with the reload line, once the install is done (askPathNow)
            let ready = pathTargets(only).filter { $0.has && pathShells.contains($0.shell) }
            if !ready.isEmpty { pathConfirmPending = ready; return ok }
        }
        if results.contains(.wrote) { say("open a new terminal for `jebctl` to work") }
        return ok
    } else {
        let home = expandUser("~")
        say("Run Jeb's tool as " + (d.range(of: home).map { d.replacingCharacters(in: $0, with: "~") } ?? d) + "/jebctl")
        return true
    }
}

/// `jebctl add-path [zsh,bash,fish,nu]`: the jebctl link and the PATH step alone, for an installed Jeb. The exit code: 1 when
/// the link was refused or a requested file could not be written or was left alone.
func cmdAddPath(_ args: [String]) -> Int32 {
    var shells: [String]?
    if args.count > 1 || args.first?.hasPrefix("-") == true {
        say("jebctl add-path: unexpected \(args.count > 1 ? args[1] : args[0])\n" + addPathUsage)
        return 2
    }
    if let a = args.first {
        guard let l = parseShellList(a) else {
            say("jebctl add-path: unknown shell in \(a) (\(shellListError))\n" + addPathUsage)
            return 2
        }
        shells = l
    }
    guard liveValid() else {
        say("jebctl add-path: Jeb is not installed; run \(selfCommand()) install first")
        return 1
    }
    guard linkJebctl() else { return 1 }
    return pathStep(add: true, only: shells) ? 0 : 1
}

func unlinkJebctl() {
    let p = linkPath()
    if isSymlink(p) && isMe(p) {
        detail("remove \(p)")
        if !dryRun { unlink(p) }
        line("jebctl command", dryRun ? "would remove" : "removed")
    } else if lexists(p) {
        say("\(p) is not a link to this jebctl; left alone")
    } else {
        line("jebctl command", "not installed")
    }
    removeFromProfile()
}

/// An existing standalone jebctl (JEB_TOOLS_DIR, default ~/.jeb/bin: what the README's curl line fetched) becomes this
/// bundle's desktop/bin/jebctl, copied beside it and renamed over. Only a Mach-O replaces it and nothing is created.
/// from: the jebctl to copy (default: this bundle's own; `apply` names the bundle it just installed).
func refreshStandalone(from: String? = nil) {
    let src = from ?? codeDir() + "/bin/jebctl", dst = toolsDir() + "/jebctl"
    if !isRegularFile(dst) || isSymlink(dst) || machoArchs(src).isEmpty || pyRealpath(src) == pyRealpath(dst) { return }
    (dryRun ? say : detail)("\(dryRun ? "would refresh" : "refresh") \(dst) from \(src)")
    if dryRun { return }
    do {
        try? FileManager.default.removeItem(atPath: dst + ".new")
        try FileManager.default.copyItem(atPath: pyRealpath(src), toPath: dst + ".new")
        chmod(dst + ".new", 0o755)
        if rename(dst + ".new", dst) != 0 { throw posixError("rename", dst) }
    } catch { say("warning: could not refresh \(dst): \(error)") }
}

// ---- an older install to move aside ----

/// An old Jeb install (a git clone with the Python jebctl) and why it counts as in use.
typealias OldInstall = (path: String, reasons: [String])

/// True for a Jeb git clone: its Python jebctl is there and its plugin.json names "jeb" (or its git config names clevyr/jeb).
func looksLikeJebClone(_ dir: String) -> Bool {
    guard isRegularFile(dir + "/desktop/jebctl") else { return false }
    return isJebModDir(dir + "/mod") || (readText(dir + "/.git/config") ?? "").contains("clevyr/jeb")
}

/// A path that is dir or sits under it, spelled literally or through links.
private func pointsInto(_ s: String, _ dir: String) -> Bool {
    let n = normPath(s), d = normPath(dir)
    if n == d || n.hasPrefix(d + "/") { return true }
    let r = pyRealpath(s), rd = pyRealpath(dir)
    return r == rd || r.hasPrefix(rd + "/")
}

/// What still uses dir: a LaunchAgent plist, a CLAUDE_CODE_PLUGIN_DIRS entry, the jebctl link, or release-state's legacy_clone.
func oldInstallWiring(_ dir: String, legacyClone: String?) -> [String] {
    var why: [String] = []
    for l in allLabels {
        guard let doc = plistAt(agentsDir() + "/" + l + ".plist") else { continue }
        let env = doc["EnvironmentVariables"] as? [String: Any]
        let named = ((doc["ProgramArguments"] as? [String]) ?? []) + ["JEB_MOD", "JEB_SRC"].compactMap { env?[$0] as? String }
        if named.contains(where: { pointsInto($0, dir) }) { why.append("the \(l) agent runs from it"); break }
    }
    if let v = try? currentDirs(loadSettings(settingsPath())), dirEntries(v).contains(where: { pointsInto($0, dir) }) {
        why.append("Claude Code loads its mod")
    }
    if isSymlink(linkPath()), let t = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath()),
       pointsInto(t.hasPrefix("/") ? t : binDir() + "/" + t, dir) {
        why.append("the jebctl command links to it")
    }
    if let lc = legacyClone, !lc.isEmpty, pointsInto(lc, dir) { why.append("an earlier install recorded it") }
    return why
}

/// The old installs under home (~/.jeb/repo, ~/jeb): those still in use (to move aside) and the Jeb-looking ones that
/// nothing uses any more (left alone, named in a note). A folder that is not Jeb is ignored, and so is any when this
/// state folder records a dev-mode install.
func scanOldInstalls(home: String) -> (replace: [OldInstall], unwired: [String]) {
    if (readText(modeFilePath) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == "dev" { return ([], []) }
    let legacy = loadRState()["legacy_clone"]?.string
    var seen: [String] = [], replace: [OldInstall] = [], unwired: [String] = []
    for dir in [home + "/.jeb/repo", home + "/jeb"] where isDir(dir) {
        let real = pyRealpath(dir)
        if seen.contains(real) || !looksLikeJebClone(dir) { continue }
        seen.append(real)
        let why = oldInstallWiring(dir, legacyClone: legacy)
        if why.isEmpty { unwired.append(dir) } else { replace.append((dir, why)) }
    }
    return (replace, unwired)
}

/// oldInstallToReplace: the old installs that are Jeb, in use and not dev mode.
func oldInstallToReplace(home: String) -> [OldInstall] { scanOldInstalls(home: home).replace }

/// Where an old install moves to, in the same folder: <name>.old, then .old-2, .old-3 (~/.jeb/repo leaves ~/.jeb, for ~/jeb-repo.old).
func asidePath(_ path: String, home: String) -> String {
    let base = path == home + "/.jeb/repo" ? home + "/jeb-repo.old" : path + ".old"
    var dst = base, n = 2
    while lexists(dst) { dst = base + "-\(n)"; n += 1 }
    return dst
}

/// Move each old install aside (rename within its folder, never a delete), once Jeb is registered with Claude Code.
/// A dirty clone moves too, with a note. A rename that fails leaves the folder where it is and the install carries on.
func moveOldInstallsAside(_ olds: [OldInstall], registered: Bool) {
    let home = homeDir()
    for o in olds {
        let dst = asidePath(o.path, home: home), from = shortPath(o.path), to = shortPath(dst)
        detail("old install \(from): " + o.reasons.joined(separator: "; "))
        if !registered {
            line("old install", "kept (Jeb is not registered with Claude Code yet; the next install moves \(from) aside)")
            continue
        }
        if dryRun {
            line("old install", "would move \(from) to \(to)")
            continue
        }
        let dirty = isDir(o.path + "/.git") && !cleanGitClone(o.path)
        if rename(o.path, dst) != 0 {
            line("old install", "kept (could not move \(from): \(String(cString: strerror(errno))))")
            rlog("note: \(from) was left where it is; the next install tries again")
            continue
        }
        var rs = loadRState()
        rs.set("legacy_clone", .string(dst))
        try? saveRState(rs)
        line("old install", "ok (moved \(from) to \(to))")
        if dirty { say("note: \(from) had local changes; they are in \(to)") }
    }
}

/// The LaunchAgents an install booted out come back when it fails before replacing them.
func restoreAgents() {
    for l in allLabels where isRegularFile(agentsDir() + "/" + l + ".plist") {
        launchctl(["bootstrap", guiDomain, agentsDir() + "/" + l + ".plist"])
    }
}

// ---- the bundle's app ----

/// JEB_MOD of the loaded desktop agent's plist: where the mod loaded from before this install.
func agentMod() -> String? {
    (plistAt(agentsDir() + "/com.jeb.desktop.plist")?["EnvironmentVariables"] as? [String: Any])?["JEB_MOD"] as? String
}

/// Gates and first start through the bundle's own `jebctl apply` (it points `current` at the bundle and swaps the
/// app in, and puts both back when a gate fails). This process holds release.lock for it.
func applyBundle(_ clone: String, tag: String) {
    let cmd = [clone + "/desktop/bin/jebctl", "apply", clone, "--lock-held", "--no-watch"]
    if dryRun {
        detail("$ " + cmd.joined(separator: " "))
        detail("\(currentDir()) -> versions/\(tag)")
        return
    }
    let lock = open(stateHome + "/release.lock", O_WRONLY | O_CREAT, 0o644)
    if lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0 { installFail("an update is running; try again in a few minutes") }
    defer { close(lock) }
    let cur = currentDir()
    let before = lexists(cur) ? pyRealpath(cur) : nil
    var env = scrubbedEnv()
    env["JEB_HOME"] = stateHome
    env["JEB_APP_DIR"] = appDir()
    let r = run(cmd, env: env, capture: !verbose)
    if r.status == 0 && isDir(installedApp) { return }
    var tail = Array(splitLines(readText(updateLogPath) ?? "").suffix(6))
    if tail.isEmpty && !verbose { tail = Array(splitLines(r.text).suffix(6)) }
    // the safety net of the apply contract: `current` never stays at a bundle that was not installed
    putBackCurrent(after: clone, before: before, rc: r.status == 0 ? 1 : r.status)      // a zero exit with no app installed counts as failed
    installFail("a gate failed; nothing installed.\n" + tail.joined(separator: "\n"))
}

// ---- install ----

/// A JebDesktop that is not the installed app (an older install, a manual start) hands the desktop to the installed one.
func handOver() {
    guard let old = running().first?.pid else { return }
    detail("handing over from pid \(old)")
    if dryRun {
        detail("$ JEB_HANDOFF_FROM=\(old) JEB_START=manual \(installedExe)")
        return
    }
    var env = ProcessInfo.processInfo.environment
    env["JEB_HANDOFF_FROM"] = String(old)
    env["JEB_START"] = "manual"
    var actions: posix_spawn_file_actions_t?
    var attr: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attr)
    defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attr) }
    posix_spawn_file_actions_addopen(&actions, 1, stateHome + "/run.log", O_WRONLY | O_CREAT | O_APPEND, 0o644)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
    var cargv: [UnsafeMutablePointer<CChar>?] = [strdup(installedExe), nil]
    var cenv: [UnsafeMutablePointer<CChar>?] = env.map { strdup($0.key + "=" + $0.value) } + [nil]
    defer { for p in cargv + cenv { free(p) } }
    var child: pid_t = 0
    guard posix_spawn(&child, installedExe, &actions, &attr, &cargv, &cenv) == 0 else {
        installFail("the installed app did not start (\(String(cString: strerror(errno)))); nothing was loaded, the old instance runs on")
    }
    for _ in 0..<120 {
        Clock.sleep(1)
        if kill(old, 0) != 0 && errno == ESRCH {
            detail("pid \(child) took over; pid \(old) is gone")
            return
        }
        var status: Int32 = 0
        if waitpid(child, &status, WNOHANG) == child {
            let rc = status & 0x7f == 0 ? (status >> 8) & 0xff : -(status & 0x7f)
            installFail("the installed app exited (\(rc)) before taking over; nothing was loaded, the old instance runs on")
        }
    }
    kill(child, SIGTERM)
    installFail("no takeover within 120 s (waiting for a desktop Space?); stopped the new one, the old instance runs on. Nothing was loaded.")
}

/// Plists, the LaunchAgents, the desktop wait and the jebctl link.
func finishInstall(noAgents: Bool, path: PathFlags, fresh: Bool = false) {
    let mode = "release", fm = FileManager.default
    lead("LaunchAgents")
    detail("2. plists")
    writePlists(stateHome + "/launchd", mode)
    if !dryRun { unlink(stateHome + "/quit") }
    if noAgents {
        detail("3-4. hand-over, LaunchAgents (copy, bootout, bootstrap) and waiting for the desktop: skipped (--no-agents)")
        fin("skipped (--no-agents)")
        lead("desktop")
        fin("skipped (--no-agents)")
    } else {
        detail("3. hand the desktop over from any running instance")
        handOver()
        detail("4. LaunchAgents")
        let mine = labelsFor(mode), agents = agentsDir()
        for l in mine {
            let src = stateHome + "/launchd/" + l + ".plist", dst = agents + "/" + l + ".plist"
            if dryRun {
                detail("$ cp \(src) \(dst)")
                continue
            }
            try? fm.createDirectory(atPath: agents, withIntermediateDirectories: true)
            try? fm.removeItem(atPath: dst)
            do { try fm.copyItem(atPath: src, toPath: dst) } catch { installFail("cannot copy \(src) to \(dst): \(error.localizedDescription)") }
        }
        for l in allLabels {
            launchctl(["bootout", "\(guiDomain)/\(l)"])     // a re-install: "not loaded" is ignored
            if !mine.contains(l) {                          // an agent of the old dev mode goes
                detail("remove \(agents)/\(l).plist (not part of \(mode) mode)")
                if !dryRun { unlink(agents + "/" + l + ".plist") }
            }
        }
        for l in ["com.jeb.desktop.update", "com.jeb.desktop.watchdog", "com.jeb.desktop", "com.jeb.desktop.release"] where mine.contains(l) {
            let a = ["bootstrap", guiDomain, agents + "/" + l + ".plist"]
            if launchctl(a) != 0 { installFail("failed: launchctl " + a.joined(separator: " ")) }
        }
        fin(dryRun ? "skipped (dry run)" : "ok")
        lead("desktop")
        var up = false
        if !dryRun {
            for _ in 0..<60 {
                Clock.sleep(1)
                let procs = running()
                if procs.count == 1 && procs[0].path.hasPrefix(installedApp) {
                    up = true
                    break
                }
            }
            if verbose { cmdStatus() }
        }
        fin(dryRun ? "skipped (dry run)" : up ? "running" : "not running yet; see `jebctl status`")
    }
    detail("5. jebctl on PATH")
    let st = linkState()
    let ok = linkJebctl()
    line("jebctl command", !ok ? "not set up" : dryRun && st != "ours" ? "would link" : "ok")
    if ok {
        if shouldAskForPath(pretty: Style.pretty, fresh: fresh, addFlag: path.add, noFlag: path.no, dry: dryRun,
                            onPath: onPath(binDir()), ttyAvailable: canOpenTTY()) {
            pathAskPending = true       // asked by cmdInstall once every step is done
            return
        }
        pathStep(add: path.add, only: path.shells)
    }
}

/// A pin that cannot check the signatures of this bundle's releases (an old key only) is replaced by the bundle's
/// release-signers, so updates do not silently stop. True when it was.
func repinUnusablePin() -> Bool {
    let shipped = repoSignersPath()
    guard !dryRun, let new = readText(shipped), let pin = readText(pinnedSignersPath) else { return false }
    if pinCanVerify(pinLines: splitLines(pin), shippedLines: splitLines(new)) { return false }
    guard parseSigners(new) != nil else {
        detail("signers: \(shipped) is not usable; the old pin stays")
        return false
    }
    detail("signers: the pin cannot check this release's signatures; replaced by \(shipped)")
    do { try writePrivate(new, to: pinnedSignersPath) } catch { installFail("jebctl: \(error)") }
    return true
}

/// Install from the unpacked bundle this jebctl sits in: signers pinned, the prebuilt app gated and swapped in with
/// ~/.jeb/current pointed at the bundle, then the plists, the LaunchAgents and the jebctl link, all on that one path.
func installBundle(_ clone: String, repin: Bool, noAgents: Bool, path: PathFlags, fresh: Bool = false, olds: [OldInstall] = []) {
    let vd = versionsDir()
    guard let tag = codeBundle()?["tag"]?.string, pyRealpath((clone as NSString).deletingLastPathComponent) == pyRealpath(vd) else {
        installFail("run install from the unpacked bundle in \(vd)/<tag>, as the README says")
    }
    let liveOld = readBundle(currentDir()).map { ($0["schema"]?.int ?? 1) != 2 } ?? false
    if !noAgents && !dryRun && (!olds.isEmpty || stateMovePending() || liveOld) {
        detail("booting out the old LaunchAgents before anything moves")
        for l in allLabels { launchctl(["bootout", "\(guiDomain)/\(l)"]) }        // "not loaded" is ignored
        installFailHook = restoreAgents
    }
    moveStateFolderStep()
    lead("signers")
    makePrivateDir(stateHome)
    pinSigners(repin: repin)
    widenSigners(repoSignersPath())
    let repinned = repinUnusablePin()
    fin(repinned ? "ok (re-pinned; the old pin could not check new releases)" : "ok")
    lead("app")
    if !dryRun, let why = bundleAppProblem(clone + "/app") {
        installFail("the bundle's app is unusable: \(why)\nNothing was installed or changed.")
    }
    detail("1. gates and first start through the bundle's jebctl apply (prebuilt app, never compiled)")
    let t0 = Clock.now
    let oldMod = agentMod()
    applyBundle(clone, tag: tag)
    installFailHook = nil
    fin(dryRun ? "skipped (dry run)" : "ok (prebuilt \(tag), \(fixed(Clock.now - t0, 0))s)")
    if !dryRun {
        FileManager.default.createFile(atPath: modeFilePath, contents: Data("release\n".utf8))
        var rs = loadRState()
        rs.set("layout", .string("bundle"))
        rs.set("last", .object([("at", .int(Clock.epoch)), ("tag", .string(tag)), ("result", .string("ok")), ("app", .string("prebuilt"))]))
        if !(rs["installed"]?.array ?? []).contains(where: { $0["tag"]?.string == tag }) { recordInstalled(&rs, tag) }
        if let m = oldMod, pyRealpath(m) != pyRealpath(liveMod) { rs.set("legacy_mod", .string(m)) }
        if repinned { rs.set("signers_from", .string(tag)) } else { adoptSigners(&rs, tag: tag, src: repoSignersPath()) }
        do { try saveRState(rs) } catch { installFail("jebctl: \(error)") }
    }
    finishInstall(noAgents: noAgents, path: path, fresh: fresh)
    refreshStandalone()
    if !dryRun { pruneVersions() }
}

/// `jebctl install [--repin] [--add-path[=shells]] [--no-add-path] [--no-agents]`: checks, the bundle install, then the mod registered through
/// Claude Code's plugin system (Jeb's own CLAUDE_CODE_PLUGIN_DIRS entry leaves settings.json, backup first) and the
/// doctor. The exit code.
func cmdInstall(_ flags: [String]) -> Int32 {
    var path = PathFlags()
    if let bad = flags.first(where: { !["--repin", "--no-agents", "--plain"].contains($0) && !path.take($0) }) {
        say("jebctl install: unknown option \(bad)\n" + installUsage)
        return 2
    }
    if let e = path.error {
        say("jebctl install: \(e)\n" + installUsage)
        return 2
    }
    let clone = bundleRoot(), noAgents = flags.contains("--no-agents")
    let fresh = !liveValid()        // before the install makes it valid: the shell picker is for a first install only
    if verbose {
        say("Jeb install (release mode\(dryRun ? ", dry run" : "")) from \(clone)")
    } else {
        Style.announce(plain: "Installing Jeb (release mode\(dryRun ? ", dry run" : ""))", mode: .install, version: codeBundle()?["tag"]?.string)
        lead("checks")
    }
    if !isDir(clone + "/mod") { installFail("install: \(clone)/mod not found; the bundle is incomplete") }
    fin("ok")
    if findClaude() == nil {
        say("note: Claude Code was not found on this Mac; Jeb installs anyway, but it needs Claude Code to show up in sessions")
    }
    let olds = scanOldInstalls(home: homeDir())
    for p in olds.unwired { say("note: an old Jeb folder is at \(shortPath(p)); nothing uses it now, so it is safe to delete.") }
    installBundle(clone, repin: flags.contains("--repin"), noAgents: noAgents, path: path, fresh: fresh, olds: olds.replace)
    if lexists(stateHome + "/updates-paused") {
        say("note: updates are paused (carried over); run \(selfCommand()) resume-updates to turn them on")
    }

    lead("Claude Code plugin")
    var msgs: [String] = []
    let old = loadRState()["legacy_mod"]?.string ?? ""      // a git clone's entry from before this bundle
    // the old clones' entries, spelled as listed and as resolved now: the folders move only after this works
    let extra = [old] + olds.replace.flatMap { [$0.path + "/mod", pyRealpath($0.path) + "/mod"] }
    let res = registerPlugin(currentDir(), dry: dryRun, say: { verbose ? say($0) : msgs.append($0) }, extra: extra)
    if res == "ok" {
        fin("ok")
    } else {
        fin("not registered")
        if !verbose { msgs.forEach { say("  " + $0) } }
        switch res {
        case "no-claude": say("note: Claude Code is not installed, so Jeb is not registered yet; run \(selfCommand()) install again after installing it")
        case "conflict": say("note: a Claude Code marketplace named \"jeb\" already points elsewhere; Jeb was left as it was (run \(selfCommand()) doctor)")
        default: say("note: Claude Code refused the plugin install; Jeb was left as it was (run \(selfCommand()) install again, or \(selfCommand()) doctor)")
        }
    }
    for m in msgs where m.hasPrefix("moved") { say("  " + m) }
    moveOldInstallsAside(olds.replace, registered: res == "ok" || res == "no-claude")
    askPathNow()
    if dryRun {
        if !verbose { say("Dry run only; nothing was changed.") }
        return 0
    }
    if !noAgents {      // a sandbox has no agents loaded; ./release smoke runs the doctor itself
        if Style.pretty {
            prettyHealthCheck()
        } else {
            say("Health check (\(selfCommand()) doctor):")
            _ = printDoctor()   // its result does not fail the install
        }
    }
    Style.doneCommand = selfCommand()
    sayDone()
    return 0
}

/// The steps every first install leaves for later (no session has run yet, PATH not set up); pretty mode does not list them.
let expectedAfterInstall: Set<FixID> = [.newSession, .addPath, .pathOrder]

/// Pretty mode's health check: one step line, plus the doctor's numbered list when something besides the expected steps is left.
func prettyHealthCheck() {
    lead("health")
    let r = diagnose()
    let left = r.steps.filter { !expectedAfterInstall.contains($0.id) }
    if left.isEmpty {
        fin("ok")
        return
    }
    fin("needs a look")
    doctorSummary(steps: left, problems: left.count, jebctl: r.jebctl).dropFirst().forEach(say)
    say("  Run `\(selfCommand()) doctor --fix` to sort it out.")
}

// ---- uninstall ----

/// The desktop part: the LaunchAgents, the running app and the app bundle go; --purge empties the state folder too, and
/// --delete-world removes only Jeb's world (world.db and its backups).
func uninstallDesktop(purge: Bool, deleteWorld: Bool = false) {
    let fm = FileManager.default
    if purge && ["/", "~", "~/.claude", "~/Library/Application Support"].map({ pyRealpath(expandUser($0)) }).contains(pyRealpath(stateHome)) {
        die("refusing to purge \(stateHome): JEB_HOME must be the desktop's own folder")       // purge empties it whole
    }
    lead("LaunchAgents and app")
    for l in ["com.jeb.desktop.release", "com.jeb.desktop.update", "com.jeb.desktop.watchdog", "com.jeb.desktop"] {
        launchctl(["bootout", "\(guiDomain)/\(l)"])
    }
    for l in allLabels {
        let p = agentsDir() + "/" + l + ".plist"
        detail("remove \(p)")
        if !dryRun { unlink(p) }
    }
    if !dryRun {
        writeQuitMarker()
        let pids = running().map { $0.pid }
        terminateAll()
        // an app that is upgrading its data finishes (or rolls back) before the folder under it goes
        if !waitPids(pids, seconds: 15) { detail("the app is still running after 15 s; continuing") }
    }
    detail("remove \(installedApp)")
    if !dryRun {
        try? fm.removeItem(atPath: installedApp)
        unlink(stateHome + "/quit")
    }
    fin(dryRun ? "would remove" : "removed")
    // Jeb's world: the database and its sidecars, the corrupt move-asides, the status and migration markers, the lock, the backups
    // and the story ask the app wrote for the plugin. The plugin's own store (the `story` key) is never edited here.
    // --purge empties the whole folder below, so it needs no lines of its own here.
    let worldFiles = isDir(stateHome) ? ((try? fm.contentsOfDirectory(atPath: stateHome)) ?? []).sorted().filter {
        ["world.db", "world.db-wal", "world.db-shm", "world-status.json", "world-migrating", "world.lock", "backups", "story-ask.json"].contains($0) || $0.hasPrefix("world.db.corrupt-")
    }.map { stateHome + "/" + $0 } : []
    if !purge && deleteWorld && !worldFiles.isEmpty {
        lead("Jeb's world")
        // a symlink is unlinked, never followed
        for p in worldFiles {
            detail("delete \(p)")
            if dryRun { continue }
            if isRealDir(p) { try? fm.removeItem(atPath: p) } else { unlink(p) }
        }
        fin(dryRun ? "would delete" : "deleted")
    }
    if purge {
        lead("desktop folder")
        // everything in the state folder (the desktop's own 0700 folder), then the folder if it is empty; a symlink is
        // unlinked, never followed
        for n in isDir(stateHome) ? ((try? fm.contentsOfDirectory(atPath: stateHome)) ?? []).sorted() : [] {
            let p = stateHome + "/" + n
            detail("purge \(p)")
            if dryRun { continue }
            if isRealDir(p) { try? fm.removeItem(atPath: p) } else { unlink(p) }
        }
        detail("purge \(stateHome)")
        if !dryRun { rmdir(stateHome) }
        fin(dryRun ? "would purge" : "purged")
    } else {
        detail("kept versions and logs")
        if !deleteWorld && !worldFiles.isEmpty { detail("kept Jeb's world; --delete-world removes it") }
    }
    let old = oldPath()
    if isSymlink(old) && pyRealpath(old) == pyRealpath(stateHome) {
        detail("remove the link \(old)")
        if !dryRun { unlink(old) }
    }
    unlinkJebctl()
}

/// True when path is a git clone with no local changes (so deleting it loses nothing).
func cleanGitClone(_ path: String) -> Bool {
    guard isDir(path + "/.git"), let git = which("git") ?? (isExecutableFile("/usr/bin/git") ? "/usr/bin/git" : nil) else { return false }
    let r = run([git, "-C", path, "status", "--porcelain"])
    return r.status == 0 && r.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

/// --remove-files, the last step: ~/.jeb goes entirely (this program runs from it, but is loaded by now), plus an old
/// git clone named in release-state when it is clean.
func removeFiles(legacyClone: String?) {
    let jd = jebDir()
    if let old = legacyClone, !old.isEmpty, isDir(old), pyRealpath(old) != pyRealpath(jd), !isSymlink(old) {
        if cleanGitClone(old) {
            stepSay("old clone", (dryRun ? "would remove " : "removed ") + old)
            if !dryRun { try? FileManager.default.removeItem(atPath: old) }
        } else {
            stepSay("old clone", "kept \(old) (has local changes or is not a git clone)")
        }
    }
    // an old install moved aside inside ~/.jeb (<name>.old*) or recorded as the legacy clone is user data unless it is a clean clone
    let fm = FileManager.default
    var keep: [String] = []
    for n in ((try? fm.contentsOfDirectory(atPath: jd)) ?? []).sorted() where n.contains(".old") {
        let p = jd + "/" + n
        if isRealDir(p) && !cleanGitClone(p) {
            keep.append(p)
            if !(legacyClone.map { sameDir($0, p) } ?? false) { stepSay("old clone", "kept \(p) (has local changes)") }
        }
    }
    if let lc = legacyClone, !lc.isEmpty, isRealDir(lc), isUnder(lc, jd), !cleanGitClone(lc), !keep.contains(where: { sameDir($0, lc) }) { keep.append(lc) }
    if keep.isEmpty {
        stepSay("files", (dryRun ? "would remove " : "removed ") + jd)
        if !dryRun { try? fm.removeItem(atPath: jd) }
        return
    }
    stepSay("files", (dryRun ? "would remove " : "removed ") + jd + " except what is kept above")
    if dryRun { return }
    for n in (try? fm.contentsOfDirectory(atPath: jd)) ?? [] {
        let p = jd + "/" + n
        if !keep.contains(where: { $0 == p || isUnder($0, p) }) { try? fm.removeItem(atPath: p) }
    }
}

/// `jebctl uninstall [--purge] [--delete-world] [--purge-farm] [--remove-files]`: the desktop part, then the plugin leaves Claude Code
/// (its farm kept unless --purge-farm, backed up first) and Jeb's CLAUDE_CODE_PLUGIN_DIRS entries leave settings.json.
func cmdUninstall(_ flags: [String]) -> Int32 {
    if let bad = flags.first(where: { !["--purge", "--delete-world", "--purge-farm", "--remove-files", "--remove-clone", "--plain"].contains($0) }) {
        say("jebctl uninstall: unknown option \(bad)\n" + uninstallUsage)
        return 2
    }
    let farm = flags.contains("--purge-farm")
    // the bundle this jebctl sits in; a standalone copy speaks for the live one
    let clone = codeBundle() != nil ? bundleRoot() : pyRealpath(currentDir())
    if verbose {
        say("Jeb uninstall\(dryRun ? " (dry run)" : "") from \(clone)")
    } else {
        Style.announce(plain: "Uninstalling Jeb\(dryRun ? " (dry run)" : "")", mode: .uninstall)
    }
    let rs = Json.load(releaseStatePath)        // read before the desktop part runs (--purge deletes it)
    uninstallDesktop(purge: flags.contains("--purge"), deleteWorld: flags.contains("--delete-world"))
    let note: (String) -> Void = { if verbose { say($0) } }
    unregisterPlugin(purgeFarm: farm, dry: dryRun, say: note, source: currentDir())
    removeEntry(liveMod, dry: dryRun, say: note)        // settings.json only ever named the stable path
    for k in ["legacy_clone", "legacy_mod"] {
        if let old = rs?[k]?.string, !old.isEmpty { removeEntry(old.hasSuffix("/mod") ? old : old + "/mod", dry: dryRun, say: note) }
    }
    line("plugin", dryRun ? "would unregister" : "unregistered from Claude Code")
    let files = storeFiles()
    if farm {
        for f in files {
            detail("farm \(f): back up, then remove")
            if dryRun { continue }
            do { detail("  backup: " + (try backupStoreFile(f))) } catch { die("cannot back up \(f): \(error.localizedDescription)") }
            unlink(f)
        }
        if files.isEmpty {
            if verbose { say("no farm file found") } else { line("farm", "none found") }
        } else {
            line("farm", dryRun ? "would remove (backup first)" : "removed (backed up first)")
        }
    } else if verbose {
        say("farm kept (\(files.count) file(s) in \(storeDir())); --purge-farm removes it")
    } else {
        line("farm", "kept (\(files.count) file(s)); --purge-farm removes it")
    }
    if flags.contains("--remove-files") || flags.contains("--remove-clone") {
        removeFiles(legacyClone: rs?["legacy_clone"]?.string)
    } else {
        say("the files at \(clone) were not removed")
    }
    return 0
}
