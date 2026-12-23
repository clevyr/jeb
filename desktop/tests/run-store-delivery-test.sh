#!/bin/sh
# Compiles desktop/src/StoreDelivery.swift with store-delivery-test.swift (plain swiftc, no XCTest) in a temp dir and runs it.
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-store-delivery.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/store-delivery-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors "$here/../src/StoreDelivery.swift" "$tmp/main.swift" -o "$tmp/store-delivery-test"
"$tmp/store-delivery-test"
