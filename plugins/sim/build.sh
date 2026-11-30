#!/bin/sh
# Builds the connector simulator: single architecture, never bundled. JEB_OUT names the output path (default ./jeb-sim here).
set -e
cd "$(dirname "$0")"
out="${JEB_OUT:-jeb-sim}"
swiftc -O src/*.swift -target "$(uname -m)-apple-macos12" -o "$out.tmp"
mv "$out.tmp" "$out"
