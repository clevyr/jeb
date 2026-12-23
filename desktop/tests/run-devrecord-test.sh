#!/bin/sh
# D2/D5: compiles desktop/src/DevRecord.swift with -D JEB_DEV_BUILD (its body is dev-only) and devrecord-test.swift against the JebSim
# library in a temp dir and runs it on temp homes: the gate, modes, the size cap, and a scripted run recorded then replayed (D2: the
# replay's lines equal the original run's; also the same under both hashing modes). D5: DevRecord.swift holds no network API (a planted
# file proves the scan can fail). Also checks that without the flag the file compiles to nothing (no DevRecord or DevReplay symbol).
set -u
here=$(cd "$(dirname "$0")" && pwd)
src="$here/../src"
. "$here/jebsim-lib.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-devrecord.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
jebsim_build > "$tmp/build.txt" 2>&1 || { cat "$tmp/build.txt"; echo "FAIL  D2 the JebSim library does not build"; exit 1; }
target="$(uname -m)-apple-macos15"
cp "$here/devrecord-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -target "$target" -D JEB_DEV_BUILD -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim \
  "$src/DevRecord.swift" "$src/DevTrace.swift" "$src/World/StoryReplyParse.swift" "$tmp/main.swift" -lsqlite3 -o "$tmp/devrecord-test" > "$tmp/compile.txt" 2>&1 \
  || { cat "$tmp/compile.txt"; echo "FAIL  D2 devrecord-test does not build"; exit 1; }
mkdir -p "$tmp/work"
rc=0
env TZ=UTC "$tmp/devrecord-test" "$tmp/work" || rc=1

# D2: the replay of the recorded file, in a fresh process, equals the original run's lines under either hashing mode
if [ -f "$tmp/work/d2.jsonl" ]; then
  env TZ=UTC "$tmp/devrecord-test" --replay "$tmp/work/d2.jsonl" > "$tmp/replay-random.txt" || rc=1
  env TZ=UTC SWIFT_DETERMINISTIC_HASHING=1 "$tmp/devrecord-test" --replay "$tmp/work/d2.jsonl" > "$tmp/replay-fixed.txt" || rc=1
  if cmp -s "$tmp/work/d2-expected.txt" "$tmp/replay-random.txt"; then echo "PASS  D2 a replay in a fresh process equals the original run's lines"; else diff "$tmp/work/d2-expected.txt" "$tmp/replay-random.txt" | head -10; echo "FAIL  D2 a replay in a fresh process differs from the original"; rc=1; fi
  if cmp -s "$tmp/replay-random.txt" "$tmp/replay-fixed.txt"; then echo "PASS  D2 the replay is the same with SWIFT_DETERMINISTIC_HASHING=1"; else diff "$tmp/replay-random.txt" "$tmp/replay-fixed.txt" | head -10; echo "FAIL  D2 the replay differs under the other hashing mode"; rc=1; fi
else
  echo "FAIL  D2 the test left no recording to replay"; rc=1
fi

# D5: no network API in DevRecord.swift. netscan <file> prints one line per hit.
netscan() {
  awk '
    /URLSession|URLRequest|NSURLConnection|NWConnection|NWListener|NWPathMonitor|import[ \t]+Network|CFStream|CFReadStream|CFWriteStream|CFSocket|NSStream|socket\(|connect\(|bind\(|getaddrinfo|http:\/\/|https:\/\// {
      print FILENAME ":" FNR ": network API: " $0
    }
  ' "$1"
}
printf 'import Foundation\nlet s = URLSession.shared\n' > "$tmp/planted.swift"
if [ -n "$(netscan "$tmp/planted.swift")" ]; then echo "PASS  D5 the scan flags a planted URLSession"; else echo "FAIL  D5 the scan missed a planted network call"; rc=1; fi
if [ -z "$(netscan "$src/DevRecord.swift")" ]; then echo "PASS  D5 DevRecord.swift holds no network API"; else netscan "$src/DevRecord.swift"; echo "FAIL  D5 DevRecord.swift names a network API"; rc=1; fi

swiftc -warnings-as-errors -target "$target" -parse-as-library -emit-object "$src/DevRecord.swift" -o "$tmp/plain.o" > "$tmp/plain.txt" 2>&1 || { cat "$tmp/plain.txt"; rc=1; }
if [ "$(nm "$tmp/plain.o" | swift demangle | /usr/bin/grep -c 'DevRecord\|DevReplay')" = 0 ]; then echo "PASS  D2 without JEB_DEV_BUILD DevRecord.swift compiles to nothing"; else echo "FAIL  D2 DevRecord.swift holds code in a plain build"; rc=1; fi
exit $rc
