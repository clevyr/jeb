#!/bin/sh
# Compiles desktop/src/Scope.swift and ScopeFile.swift with scope-test.swift (plain swiftc, no XCTest). writeScope uses writePrivate from World.swift, so the
# world sources compile too (the same set run-world-test.sh uses). Runs in a temp folder; nothing is written into the repo.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
[ "${1:-}" = "" ] || { echo "usage: sh desktop/tests/run-scope-test.sh" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-scope.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
. "$here/jebsim-lib.sh"
jebsim_build   # StoryStore.swift imports JebSim (Limits)
cp "$here/scope-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim "$root/desktop/src/World/WorldSchema.swift" "$root/desktop/src/World/WorldStore.swift" "$root/desktop/src/World/WorldImport.swift" "$root/desktop/src/World/WorldBackup.swift" "$root/desktop/src/World/StoryStore.swift" "$root/desktop/src/World/World.swift" "$root/desktop/src/ConnectorWire.swift" "$root/desktop/src/Sanitize.swift" "$root/desktop/src/ConnectorHost.swift" "$root/desktop/src/MigrationGate.swift" "$root/desktop/src/Scope.swift" "$root/desktop/src/ScopeFile.swift" "$tmp/main.swift" -lsqlite3 -o "$tmp/scope-test"
mkdir -p "$tmp/home"
rc=0
"$tmp/scope-test" "$tmp/home" > "$tmp/out.txt" || rc=1
cat "$tmp/out.txt"
! grep -q "^FAIL" "$tmp/out.txt" || rc=1
exit $rc
