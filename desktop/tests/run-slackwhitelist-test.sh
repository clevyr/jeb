#!/bin/sh
# Compiles the Slack Whitelist's pure pieces (Scope, SlackWhitelist, SlackPickerModel, SlackSample) with slackwhitelist-test.swift
# (plain swiftc, no XCTest) in a temp dir and runs it.
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-slackwhitelist.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/slackwhitelist-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
src="$here/../src"
swiftc -warnings-as-errors "$src/Scope.swift" "$src/SlackWhitelist.swift" "$src/SlackPickerModel.swift" "$src/SlackSample.swift" "$tmp/main.swift" -o "$tmp/slackwhitelist-test"
"$tmp/slackwhitelist-test"
