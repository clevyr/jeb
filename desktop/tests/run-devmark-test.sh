#!/bin/sh
# Compiles desktop/src/DevMark.swift with devmark-test.swift (plain swiftc, no XCTest) in a temp dir and runs it.
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-devmark.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/devmark-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors "$here/../src/DevMark.swift" "$tmp/main.swift" -o "$tmp/devmark-test"
"$tmp/devmark-test"
