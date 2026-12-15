#!/bin/sh
# Compiles desktop/src/World/*.swift (WorldStore, WorldSchema, WorldImport, WorldBackup, World) with world-test.swift (plain swiftc, no XCTest). World conforms to the
# protocols in ConnectorHost.swift, so ConnectorWire.swift, Sanitize.swift and ConnectorHost.swift compile too (the same set run-connector-host-test.sh uses) and runs it in a temp HOME against throwaway fixture homes. It diffs the rows it
# produced against world-golden.txt. --update rewrites the golden (review every changed row first). Nothing is written into the repo.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-world-test.sh [--update]" >&2; exit 2;; esac
. "$here/jebsim-lib.sh"
jebsim_build   # StorySignals.swift imports JebSim (Signal, SourceKind)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-world.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/world-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim "$root/desktop/src/World/WorldSchema.swift" "$root/desktop/src/World/WorldStore.swift" "$root/desktop/src/World/WorldImport.swift" "$root/desktop/src/World/WorldBackup.swift" "$root/desktop/src/World/StoryStore.swift" "$root/desktop/src/World/StorySignals.swift" "$root/desktop/src/World/WorldCanon.swift" "$root/desktop/src/World/World.swift" "$root/desktop/src/ConnectorWire.swift" "$root/desktop/src/Sanitize.swift" "$root/desktop/src/ConnectorHost.swift" "$root/desktop/src/MigrationGate.swift" "$tmp/main.swift" -lsqlite3 -o "$tmp/world-test"
mkdir -p "$tmp/home" "$tmp/work"
rc=0
HOME="$tmp/home" TZ=UTC "$tmp/world-test" "$tmp/work" "$tmp/produced.txt" "$root/mod/tests/fixtures/world-view-contract.ts" > "$tmp/out.txt" || rc=1   # no pipe: a pipe would report the reader's status, not the test's
cat "$tmp/out.txt"
! grep -q "^FAIL" "$tmp/out.txt" || rc=1
if [ "$update" = 1 ]; then
  [ "$rc" = 0 ] || { echo "world: not updating the golden while a check fails" >&2; exit 1; }
  cp "$tmp/produced.txt" "$here/world-golden.txt"
  echo "world: golden updated"
  exit 0
fi
diff -u "$here/world-golden.txt" "$tmp/produced.txt" || { echo "FAIL  golden differs from world-golden.txt"; rc=1; }
exit $rc
