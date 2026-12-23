#!/bin/sh
# D6: compiles desktop/src/DevTimeSkip.swift with -D JEB_DEV_BUILD (its body is dev-only) and devskip-test.swift in a temp dir and runs
# it on a temp home.
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-devskip.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/devskip-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -D JEB_DEV_BUILD "$here/../src/DevTimeSkip.swift" "$tmp/main.swift" -o "$tmp/devskip-test"
mkdir -p "$tmp/home"
"$tmp/devskip-test" "$tmp/home"
