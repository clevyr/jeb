#!/bin/sh
# Compiles desktop/src/ConnectorWire.swift and Sanitize.swift with sanitize-test.swift (plain swiftc, no XCTest) in a temp dir,
# runs it, and diffs the rows it produced against sanitize-golden.txt. --update rewrites the golden (review every changed row first).
set -e
here=$(cd "$(dirname "$0")" && pwd)
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-sanitize-test.sh [--update]" >&2; exit 2;; esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-sanitize.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/sanitize-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos12" "$here/../src/ConnectorWire.swift" "$here/../src/Sanitize.swift" "$tmp/main.swift" -o "$tmp/sanitize-test"
rc=0
"$tmp/sanitize-test" "$tmp/produced.txt" > "$tmp/out.txt" || rc=1   # no pipe: a pipe would report tee's status, not the test's
cat "$tmp/out.txt"
! grep -q "^FAIL" "$tmp/out.txt" || rc=1
if [ "$update" = 1 ]; then
  [ "$rc" = 0 ] || { echo "sanitize: not updating the golden while a check fails" >&2; exit 1; }
  cp "$tmp/produced.txt" "$here/sanitize-golden.txt"
  echo "sanitize: golden updated"
  exit 0
fi
diff -u "$here/sanitize-golden.txt" "$tmp/produced.txt" || { echo "FAIL  golden differs from sanitize-golden.txt"; rc=1; }
exit $rc
