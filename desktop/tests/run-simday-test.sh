#!/bin/sh
# The sim-day golden. Builds the app into a temp folder (never over JebDesktop or JebDesktop.dev), runs every
# desktop/tests/simday/*.json script with JEB_SIMDAY (a manual clock, see the end of desktop/src/Bench.swift) under a fixed
# TZ and locale, joins the output and diffs it against simday-golden.txt. A script's sidecar <name>.env, if any, holds
# environment assignments for that run only (JEB_PLACE and JEB_PLACE_SINCE: the app reads them once at launch).
# P1: stdout equals the golden. P2: a second run a moment later, and a third with the hashing seed setting toggled
# (SWIFT_DETERMINISTIC_HASHING), give identical bytes: no wall-clock or dictionary-order leak.
# --update rewrites the golden (review the diff first). Nothing is written into the repo.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-simday-test.sh [--update]" >&2; exit 2;; esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-simday.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/home"
JEB_OUT="$tmp/JebDesktop" sh "$root/desktop/src/build.sh" > "$tmp/build.txt" 2>&1 || { cat "$tmp/build.txt"; echo "FAIL  simday: the app did not build"; exit 1; }

# D1: this build has no JEB_DEV_BUILD, so it must hold none of the dev-only code (dev/release/devscan.sh, also a release step);
# a positive control proves the scan can fail, and build.sh must refuse a dev build combined with JEB_UNIVERSAL.
rc=0
if sh "$root/dev/release/devscan.sh" "$tmp/JebDesktop" > "$tmp/scan.txt" 2>&1; then echo "PASS  D1 the app built without JEB_DEV_BUILD holds no dev-only code"; else cat "$tmp/scan.txt"; echo "FAIL  D1 devscan found dev-only code in the plain build"; rc=1; fi
mkdir -p "$tmp/ctl"
printf '#if JEB_DEV_BUILD\npublic enum DevRecord { public static let marker = "jeb-dev-record" }\n#endif\n' > "$tmp/ctl/DevRecord.swift"
printf 'print(DevRecord.marker)\n' > "$tmp/ctl/main.swift"
if swiftc -O -D JEB_DEV_BUILD "$tmp/ctl/DevRecord.swift" "$tmp/ctl/main.swift" -o "$tmp/ctl/dev" > "$tmp/ctl/build.txt" 2>&1; then
  if sh "$root/dev/release/devscan.sh" "$tmp/ctl/dev" > "$tmp/ctl/scan.txt" 2>&1; then echo "FAIL  D1 devscan passed a binary built with the dev code (positive control)"; rc=1; else echo "PASS  D1 devscan refuses a binary built with the dev code (positive control)"; fi
else cat "$tmp/ctl/build.txt"; echo "FAIL  D1 the positive-control binary did not build"; rc=1; fi
# the real DevTrace.swift, built as a dev build, carries the DevTrace symbol the scan looks for (a plain build of it is checked by run-devtrace-test.sh)
mkdir -p "$tmp/ctl2"
printf 'let t = DevTrace(home: CommandLine.arguments[0], env: [:], now: { Date() })\nprint(t == nil)\n' > "$tmp/ctl2/main.swift"
printf 'import Foundation\n' | cat - "$tmp/ctl2/main.swift" > "$tmp/ctl2/m.swift" && mv "$tmp/ctl2/m.swift" "$tmp/ctl2/main.swift"
if swiftc -O -D JEB_DEV_BUILD "$root/desktop/src/DevTrace.swift" "$tmp/ctl2/main.swift" -lsqlite3 -o "$tmp/ctl2/dev" > "$tmp/ctl2/build.txt" 2>&1; then
  if sh "$root/dev/release/devscan.sh" "$tmp/ctl2/dev" > "$tmp/ctl2/scan.txt" 2>&1; then echo "FAIL  D1 devscan passed a binary holding DevTrace (positive control)"; rc=1; else echo "PASS  D1 devscan refuses a binary holding DevTrace (positive control)"; fi
else cat "$tmp/ctl2/build.txt"; echo "FAIL  D1 the DevTrace control binary did not build"; rc=1; fi
# the real SimComparePanel.swift, the same way (it has no marker string, so only its type names can be found)
mkdir -p "$tmp/ctl3"
printf 'print(SimBaseline(home: "x").folder)\n' > "$tmp/ctl3/main.swift"
simlib="${JEB_SIM_BUILD:-$root/desktop/src/.build/jebsim}/native"
if swiftc -O -D JEB_DEV_BUILD -I "$simlib" -L "$simlib" -lJebSim "$root/desktop/src/SimComparePanel.swift" "$tmp/ctl3/main.swift" -o "$tmp/ctl3/dev" > "$tmp/ctl3/build.txt" 2>&1; then
  if sh "$root/dev/release/devscan.sh" "$tmp/ctl3/dev" > "$tmp/ctl3/scan.txt" 2>&1; then echo "FAIL  D1 devscan passed a binary holding SimComparePanel (positive control)"; rc=1; else echo "PASS  D1 devscan refuses a binary holding SimComparePanel (positive control)"; fi
else cat "$tmp/ctl3/build.txt"; echo "FAIL  D1 the SimComparePanel control binary did not build"; rc=1; fi
if JEB_DEV_BUILD=1 JEB_UNIVERSAL=1 JEB_OUT="$tmp/refused" sh "$root/desktop/src/build.sh" > "$tmp/refuse.txt" 2>&1; then echo "FAIL  D1 build.sh accepted JEB_DEV_BUILD=1 with JEB_UNIVERSAL=1"; rc=1; else echo "PASS  D1 build.sh refuses JEB_DEV_BUILD=1 with JEB_UNIVERSAL=1"; fi

# run <label> <hashing: random|fixed>: every script's stdout, in file order, into $tmp/<label>.txt
run() {
  : > "$tmp/$1.txt"
  for s in "$here"/simday/*.json; do
    extra=""
    [ -f "${s%.json}.env" ] && extra=$(cat "${s%.json}.env")
    hashing=""
    [ "$2" = fixed ] && hashing="SWIFT_DETERMINISTIC_HASHING=1"
    # shellcheck disable=SC2086
    env -i PATH="$PATH" HOME="$tmp/home" TZ=America/Chicago LC_ALL=C LANG=C $hashing \
      JEB_BENCH=1 JEB_SIMDAY="$s" JEB_SIMDAY_ROOT="$root/desktop" JEB_ART_PATH="$root/mod/hooks/pixel-art.ts" JEB_STORE_PATH="$tmp/no-store.json" \
      $extra "$tmp/JebDesktop" >> "$tmp/$1.txt" 2> "$tmp/$1.err" || { echo "FAIL  simday: $(basename "$s") exited non-zero"; cat "$tmp/$1.err"; return 1; }
  done
}
run first random || exit 1
sleep 2
run later random || exit 1
run hashing fixed || exit 1
cmp -s "$tmp/first.txt" "$tmp/later.txt" || { echo "FAIL  P2 a later run differs from the first"; diff "$tmp/first.txt" "$tmp/later.txt" | head -20; rc=1; }
cmp -s "$tmp/first.txt" "$tmp/hashing.txt" || { echo "FAIL  P2 a run with the other hashing seed setting differs from the first"; diff "$tmp/first.txt" "$tmp/hashing.txt" | head -20; rc=1; }
if [ "$update" = 1 ]; then
  [ "$rc" = 0 ] || { echo "simday: not updating the golden while a check fails" >&2; exit 1; }
  cp "$tmp/first.txt" "$here/simday-golden.txt"
  echo "simday: golden updated ($(wc -l < "$here/simday-golden.txt" | tr -d ' ') lines)"
  exit 0
fi
if diff -u "$here/simday-golden.txt" "$tmp/first.txt" > "$tmp/diff.txt"; then
  [ "$rc" = 0 ] && echo "PASS  simday: output equals simday-golden.txt, and is the same on a later run and with the other hashing seed setting"
else
  head -60 "$tmp/diff.txt"; echo "FAIL  P1 output differs from simday-golden.txt"; rc=1
fi
exit $rc
