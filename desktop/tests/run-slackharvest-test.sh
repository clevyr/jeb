#!/bin/sh
# Compiles desktop/src/SlackHarvest.swift (and JebLines.swift for AppFlags, with HolidayNow.swift and UpdateStatus.swift; SlackDir.swift, Scope.swift, Store.swift) with slackharvest-test.swift (plain swiftc, no XCTest). flags.json is written with writePrivate from World.swift, so the
# world sources compile too (the same set run-world-test.sh uses). Runs in a temp folder; nothing is written into the repo.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
[ "${1:-}" = "" ] || { echo "usage: sh desktop/tests/run-slackharvest-test.sh" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-slackharvest.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
printf 'import Foundation\nlet env = ProcessInfo.processInfo.environment\n' > "$tmp/env.swift"   # stands in for what the app's main.swift defines
cp "$here/slackharvest-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
. "$here/jebsim-lib.sh"
jebsim_build   # Farm, Live, Area, Holiday and hashOf live in the JebSim module
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim "$root/desktop/src/World/WorldSchema.swift" "$root/desktop/src/World/WorldStore.swift" "$root/desktop/src/World/WorldImport.swift" "$root/desktop/src/World/WorldBackup.swift" "$root/desktop/src/World/StoryStore.swift" "$root/desktop/src/World/World.swift" "$root/desktop/src/ConnectorWire.swift" "$root/desktop/src/Sanitize.swift" "$root/desktop/src/ConnectorHost.swift" "$root/desktop/src/MigrationGate.swift" "$root/desktop/src/Scope.swift" "$root/desktop/src/ScopeFile.swift" "$root/desktop/src/SlackDir.swift" "$root/desktop/src/SlackHarvest.swift" "$root/desktop/src/JebLines.swift" "$root/desktop/src/HolidayNow.swift" "$root/desktop/src/AppConfig.swift" "$root/desktop/src/UpdateStatus.swift" "$root/desktop/src/SlackWhitelist.swift" "$root/desktop/src/SlackPickerModel.swift" "$root/desktop/src/Store.swift" "$tmp/env.swift" "$tmp/main.swift" -lsqlite3 -o "$tmp/slackharvest-test"
mkdir -p "$tmp/home"
rc=0
export TZ=UTC
"$tmp/slackharvest-test" "$tmp/home" "$root/mod/tests/fixtures/slackdir-vector.ts" > "$tmp/out.txt" || rc=1
cat "$tmp/out.txt"
! grep -q "^FAIL" "$tmp/out.txt" || rc=1
exit $rc
