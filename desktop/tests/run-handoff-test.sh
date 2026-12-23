#!/bin/sh
# Compiles desktop/src/Handoff.swift with handoff-test.swift (plain swiftc, no XCTest) in a temp dir and runs it.
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-handoff.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/handoff-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors "$here/../src/Handoff.swift" "$tmp/main.swift" -o "$tmp/handoff-test"
"$tmp/handoff-test"
