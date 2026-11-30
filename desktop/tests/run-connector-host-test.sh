#!/bin/sh
# Builds the connector simulator into a temp dir, compiles desktop/src/ConnectorWire.swift, Sanitize.swift and ConnectorHost.swift with
# connector-host-test.swift (plain swiftc, no XCTest; the host's file set is exactly these three on purpose), and runs it against the
# built simulator in a temp HOME. It diffs the rows it produced against connector-host-golden.txt. --update rewrites the golden (review
# every changed row first). Nothing is written into the repo.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-connector-host-test.sh [--update]" >&2; exit 2;; esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-connector-host.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/connector-host-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" "$root/desktop/src/ConnectorWire.swift" "$root/desktop/src/Sanitize.swift" "$root/desktop/src/ConnectorHost.swift" "$tmp/main.swift" -o "$tmp/connector-host-test"
JEB_OUT="$tmp/jeb-sim" sh "$root/plugins/sim/build.sh"
mkdir -p "$tmp/home" "$tmp/work"
rc=0
HOME="$tmp/home" "$tmp/connector-host-test" "$tmp/jeb-sim" "$root/plugins/sim" "$tmp/work" "$tmp/produced.txt" > "$tmp/out.txt" || rc=1   # no pipe: a pipe would report the reader's status, not the test's
cat "$tmp/out.txt"
! grep -q "^FAIL" "$tmp/out.txt" || rc=1
if [ "$update" = 1 ]; then
  [ "$rc" = 0 ] || { echo "connector-host: not updating the golden while a check fails" >&2; exit 1; }
  cp "$tmp/produced.txt" "$here/connector-host-golden.txt"
  echo "connector-host: golden updated"
  exit 0
fi
diff -u "$here/connector-host-golden.txt" "$tmp/produced.txt" || { echo "FAIL  golden differs from connector-host-golden.txt"; rc=1; }
exit $rc
