#!/bin/sh
# D4: compiles desktop/src/StoryInspector.swift with -D JEB_DEV_BUILD (its body is dev-only) and inspector-test.swift against the JebSim
# library in a temp dir and runs it. Also checks that without the flag the file compiles to nothing (no StoryInspector symbol).
# D7: the same two checks for the Dev menu's sim comparison (desktop/src/SimComparePanel.swift, simcompare-test.swift).
set -e
here=$(cd "$(dirname "$0")" && pwd)
. "$here/jebsim-lib.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-inspector.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
jebsim_build > "$tmp/build.txt" 2>&1 || { cat "$tmp/build.txt"; echo "FAIL  D4 the JebSim library does not build"; exit 1; }
cp "$here/inspector-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -D JEB_DEV_BUILD -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim \
  "$here/../src/StoryInspector.swift" "$tmp/main.swift" -o "$tmp/inspector-test"
rc=0
"$tmp/inspector-test" || rc=1
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -parse-as-library -I "$JEBSIM_MODDIR" -emit-object "$here/../src/StoryInspector.swift" -o "$tmp/plain.o"
if [ "$(nm "$tmp/plain.o" | swift demangle | /usr/bin/grep -c -i inspector)" = 0 ]; then echo "PASS  D4 without JEB_DEV_BUILD StoryInspector.swift compiles to nothing"; else echo "FAIL  D4 StoryInspector.swift holds code in a plain build"; rc=1; fi

mkdir -p "$tmp/sim/home"
cp "$here/simcompare-test.swift" "$tmp/sim/main.swift"
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -D JEB_DEV_BUILD -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim \
  "$here/../src/SimComparePanel.swift" "$tmp/sim/main.swift" -o "$tmp/simcompare-test"
"$tmp/simcompare-test" "$tmp/sim/home" "$here/jebsim-play-golden.txt" || rc=1
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -parse-as-library -I "$JEBSIM_MODDIR" -emit-object "$here/../src/SimComparePanel.swift" -o "$tmp/simplain.o"
if [ "$(nm "$tmp/simplain.o" | swift demangle | /usr/bin/grep -c -E 'SimBaseline|SimComparePanel')" = 0 ]; then echo "PASS  D7 without JEB_DEV_BUILD SimComparePanel.swift compiles to nothing"; else echo "FAIL  D7 SimComparePanel.swift holds code in a plain build"; rc=1; fi
exit $rc
