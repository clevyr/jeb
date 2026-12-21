#!/bin/sh
# P5: compiles desktop/src/DevTrace.swift with -D JEB_DEV_BUILD (its body is dev-only) and devtrace-test.swift in a temp dir and runs
# it on temp homes. Also checks that without the flag the file compiles to nothing (no DevTrace symbol).
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-devtrace.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/devtrace-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -D JEB_DEV_BUILD "$here/../src/DevTrace.swift" "$tmp/main.swift" -lsqlite3 -o "$tmp/devtrace-test"
mkdir -p "$tmp/work"
rc=0
"$tmp/devtrace-test" "$tmp/work" || rc=1
swiftc -warnings-as-errors -parse-as-library -emit-object "$here/../src/DevTrace.swift" -o "$tmp/plain.o"
if [ "$(nm "$tmp/plain.o" | swift demangle | /usr/bin/grep -c DevTrace)" = 0 ]; then echo "PASS  P5 without JEB_DEV_BUILD DevTrace.swift compiles to nothing"; else echo "FAIL  P5 DevTrace.swift holds code in a plain build"; rc=1; fi
exit $rc
