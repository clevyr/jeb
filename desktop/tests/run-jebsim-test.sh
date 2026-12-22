#!/bin/sh
# The JebSim module checks. Builds the library (F1), lints every JebSim/**/*.swift for the fence (F2: Foundation only, no
# ProcessInfo, env[, Date(), Calendar.current, FileManager, Timer or RunLoop outside the system clock region marked by
# sim-lint comments in Core/SimClock.swift; a self-check proves the lint flags a violation), then compiles
# jebsim-test.swift (with jebsim-currents-test.swift, jebsim-gate-test.swift, jebsim-canon-test.swift, jebsim-local-test.swift, jebsim-spotlight-test.swift, jebsim-cadence-test.swift, jebsim-director-test.swift, jebsim-kit-test.swift, jebsim-stage-test.swift, jebsim-catchup-test.swift, jebsim-plugin-test.swift, jebsim-sprite-test.swift and jebsim-egg-test.swift) against the prebuilt library.
# Prints PASS/FAIL lines; exits non-zero on any FAIL. Nothing is written into the repo but the library's own build folder
# (desktop/src/.build/jebsim, ignored). --update also rewrites desktop/tests/story-golden.txt (the 7-day scripted player, L1): review the diff first.
set -u
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-jebsim-test.sh [--update]" >&2; exit 2;; esac
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
. "$here/jebsim-lib.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-jebsim.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
rc=0
if jebsim_build > "$tmp/build.txt" 2>&1; then
  echo "PASS  F1 the module compiles alone (Foundation only)"
else
  cat "$tmp/build.txt"; echo "FAIL  F1 the module does not compile"; exit 1
fi

# lint <file>: prints one line per violation. Lines between the sim-lint:system-clock markers are skipped.
lint() {
  awk '
    /sim-lint:system-clock-begin/ { skip = 1; next }
    /sim-lint:system-clock-end/   { skip = 0; next }
    skip { next }
    /^[ \t]*import[ \t]/ { if ($0 !~ /^[ \t]*import[ \t]+Foundation[ \t]*$/) print FILENAME ":" FNR ": import other than Foundation: " $0; next }
    /ProcessInfo|env\[|Date\(\)|Calendar\.current|FileManager|Timer|RunLoop/ { print FILENAME ":" FNR ": forbidden: " $0 }
  ' "$1"
}
printf 'import Foundation\nlet t = Date()\n' > "$tmp/bad.swift"
printf 'import AppKit\n' > "$tmp/bad2.swift"
if [ -n "$(lint "$tmp/bad.swift")" ] && [ -n "$(lint "$tmp/bad2.swift")" ]; then
  echo "PASS  F2 the lint flags a Date() and a non-Foundation import"
else
  echo "FAIL  F2 the lint missed a planted violation"; rc=1
fi
: > "$tmp/lint.txt"
find "$root/desktop/src/JebSim" -name '*.swift' | LC_ALL=C sort | while read -r f; do lint "$f"; done > "$tmp/lint.txt"
if [ -s "$tmp/lint.txt" ]; then
  cat "$tmp/lint.txt"; echo "FAIL  F2 JebSim breaks the fence"; rc=1
else
  echo "PASS  F2 every JebSim file imports only Foundation and avoids ambient time, env and I/O"
fi

cp "$here/jebsim-test.swift" "$tmp/main.swift"
# S2 compiles the app's story state file alongside the test (it must not reference app globals). S1 runs the sim-day scripts
# against the golden (JEBSIM_REPO), under the golden's own time zone and locale.
mkdir -p "$tmp/work"
if swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim "$tmp/main.swift" "$here/jebsim-currents-test.swift" "$here/jebsim-gate-test.swift" "$here/jebsim-canon-test.swift" "$here/jebsim-local-test.swift" "$here/jebsim-spotlight-test.swift" "$here/jebsim-cadence-test.swift" "$here/jebsim-director-test.swift" "$here/jebsim-kit-test.swift" "$here/jebsim-stage-test.swift" "$here/jebsim-skip-test.swift" "$here/jebsim-catchup-test.swift" "$here/jebsim-plugin-test.swift" "$here/jebsim-sprite-test.swift" "$here/jebsim-egg-test.swift" "$root/desktop/src/StoryStateFile.swift" -o "$tmp/jebsim-test" > "$tmp/swiftc.txt" 2>&1; then
  env TZ=America/Chicago LC_ALL=C LANG=C JEBSIM_UPDATE_STORY="$update" JEBSIM_UPDATE_KIT="$update" JEBSIM_REPO="$root" JEBSIM_TMP="$tmp/work" "$tmp/jebsim-test" > "$tmp/out.txt" || rc=1
  cat "$tmp/out.txt"
  ! grep -q "^FAIL" "$tmp/out.txt" || rc=1
else
  cat "$tmp/swiftc.txt"; echo "FAIL  jebsim-test.swift did not compile"; rc=1
fi
exit $rc
