#!/bin/sh
# The KitPaint checks (story-engine 3.10b, P1 and P2): compiles desktop/tests/kitpaint-test.swift with desktop/src/KitPaint.swift
# against the JebSim library, runs it, and compares the "== P1 paint golden" section with desktop/tests/kitpaint-golden.txt (bounding boxes, palette
# names and the picture of a spread of kits). --update rewrites the golden (read the pictures first). Nothing is written into the repo otherwise.
set -u
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-kitpaint-test.sh [--update]" >&2; exit 2;; esac
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
. "$here/jebsim-lib.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-kitpaint.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
jebsim_build > "$tmp/build.txt" 2>&1 || { cat "$tmp/build.txt"; echo "FAIL  kitpaint: the JebSim module does not build"; exit 1; }
cp "$here/kitpaint-test.swift" "$tmp/main.swift"
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim "$tmp/main.swift" "$root/desktop/src/KitPaint.swift" -o "$tmp/kitpaint-test" > "$tmp/swiftc.txt" 2>&1 \
  || { cat "$tmp/swiftc.txt"; echo "FAIL  kitpaint-test.swift did not compile"; exit 1; }
env TZ=America/Chicago LC_ALL=C LANG=C JEBSIM_REPO="$root" "$tmp/kitpaint-test" > "$tmp/out.txt"; rc=$?
grep -v '^\(PASS\|FAIL\|note:\|kitpaint:\)' "$tmp/out.txt" > "$tmp/golden.txt"
grep '^\(PASS\|FAIL\|kitpaint:\)' "$tmp/out.txt"
if [ "$update" = 1 ]; then cp "$tmp/golden.txt" "$here/kitpaint-golden.txt"; echo "kitpaint: golden updated"; exit $rc; fi
if diff -u "$here/kitpaint-golden.txt" "$tmp/golden.txt" > "$tmp/diff.txt"; then echo "PASS  kitpaint: the paint golden matches"; else head -60 "$tmp/diff.txt"; echo "FAIL  kitpaint: the paint golden differs"; rc=1; fi
exit $rc
