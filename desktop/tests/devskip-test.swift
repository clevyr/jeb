// D6: the dev time skip's saved skew (desktop/src/DevTimeSkip.swift, compiled with -D JEB_DEV_BUILD by run-devskip-test.sh).
import Foundation

var failed = 0
func check(_ name: String, _ ok: Bool) { print("\(ok ? "PASS" : "FAIL")  \(name)"); if !ok { failed += 1 } }
func mode(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1 }

let home = CommandLine.arguments[1]
let file = DevSkew.path(home: home)
check("D6 the skew file is <home>/dev/time-skew", file == home + "/dev/time-skew")
check("D6 no file reads as no skew", DevSkew.load(home: home) == 0)
check("D6 a skew of 3600 is saved", DevSkew.save(home: home, 3600))
check("D6 it reads back as 3600", DevSkew.load(home: home) == 3600)
check("D6 the folder is 0700 and the file 0600", mode(home + "/dev") == 0o700 && mode(file) == 0o600)
check("D6 a smaller skew is refused (the skew only grows) and the saved one stays", !DevSkew.save(home: home, 1800) && DevSkew.load(home: home) == 3600)
check("D6 a larger skew is saved", DevSkew.save(home: home, 7200) && DevSkew.load(home: home) == 7200)
check("D6 reset (New world) puts it back to 0", DevSkew.reset(home: home) && DevSkew.load(home: home) == 0)
for bad in ["junk", "-50", "nan", "inf", ""] {
    try? bad.write(toFile: file, atomically: true, encoding: .utf8)
    check("D6 a file holding \"\(bad)\" reads as no skew", DevSkew.load(home: home) == 0)
}
exit(failed == 0 ? 0 : 1)
