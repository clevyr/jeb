// D7: the Dev menu's sim comparison (SimBaseline in desktop/src/SimComparePanel.swift, compiled with -D JEB_DEV_BUILD by
// run-inspector-test.sh): the first check saves the baseline, later checks compare against it, and only `save` replaces it.
import Foundation
import JebSim

var failed = 0
func check(_ name: String, _ ok: Bool) { print("\(ok ? "PASS" : "FAIL")  \(name)"); if !ok { failed += 1 } }

let home = CommandLine.arguments[1]
let folder = home + "/sim"
let zone = TimeZone(identifier: "America/Chicago")!
let play = SimBaseline.play(zone: zone)
check("D7 the panel plays the 7 days and seed 1 of jebsim-play-golden.txt", play == (try? String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)))

let store = SimBaseline(home: home)
let path = folder + "/baseline-days7-seed1-creative-off-America_Chicago.txt"
func saved() -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
func mode(_ p: String) -> Int? { (try? FileManager.default.attributesOfItem(atPath: p))?[.posixPermissions] as? Int }

let first = store.check(play)
check("D7 the first check saves the baseline and says so", saved() == play && first.contains { $0.contains("Saved") })
check("D7 the baseline folder and file are private", mode(folder) == 0o700 && mode(path) == 0o600)
check("D7 the same run again shows no change", store.check(play).contains("No change since the baseline."))

let changed = play.replacingOccurrences(of: "beats=7 shown=2", with: "beats=9 shown=2")
let lines = store.check(changed)
check("D7 a changed run lists the day that changed", changed != play && lines.contains { $0.contains("2026-12-14") && $0.contains("beats") })
check("D7 a changed run leaves the baseline alone", saved() == play)
check("D7 save replaces the baseline", store.save(changed) && saved() == changed)

try! Data("not a run\n".utf8).write(to: URL(fileURLWithPath: path))
check("D7 an unreadable baseline is reported and kept", !store.check(play).contains { $0.contains("No change") || $0.contains("Saved") } && saved() == "not a run\n")
let blocked = SimBaseline(home: home + "/missing/deeper")
check("D7 a baseline that cannot be written is reported", !blocked.save(play) && !blocked.check(play).contains { $0.contains("Saved") })
exit(failed == 0 ? 0 : 1)
