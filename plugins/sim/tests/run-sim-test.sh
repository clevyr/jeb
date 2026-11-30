#!/bin/sh
# Builds the connector simulator into a temp dir, compiles plugins/sim/tests/sim-test.swift with the simulator's sources
# (not its main.swift) and the app's ConnectorWire.swift and Sanitize.swift, and runs it against the built binary.
# Nothing is written into the repo.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-sim.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/sim-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
set --
for f in "$here"/../src/*.swift; do
  case "$f" in */main.swift) ;; *) set -- "$@" "$f";; esac
done
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" "$@" "$root/desktop/src/ConnectorWire.swift" "$root/desktop/src/Sanitize.swift" "$tmp/main.swift" -o "$tmp/sim-test"
JEB_OUT="$tmp/jeb-sim" sh "$here/../build.sh"
rc=0
"$tmp/sim-test" "$root" "$tmp/jeb-sim" > "$tmp/out.txt" || rc=1   # no pipe: a pipe would report the reader's status, not the test's
cat "$tmp/out.txt"
! grep -q "^FAIL" "$tmp/out.txt" || rc=1
exit $rc
