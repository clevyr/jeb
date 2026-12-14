#!/bin/sh
# Builds the JebSim module: libJebSim.a plus JebSim.swiftmodule from every .swift under this folder (Foundation only, so the
# compiler enforces the fence). Output goes to <build>/<native|arm64|x86_64>, where <build> is JEB_SIM_BUILD or
# desktop/src/.build/jebsim; the app build and the test runners read the same path. JEB_UNIVERSAL=1 builds arm64 and
# x86_64 into one folder each; every build targets macOS 15; JEB_DEBUG=1 builds unoptimized, as the app does.
set -e
here=$(cd "$(dirname "$0")" && pwd)
build="${JEB_SIM_BUILD:-$here/../.build/jebsim}"
FILES=$(find "$here" -name '*.swift' | LC_ALL=C sort)
OPT=-O; [ -n "$JEB_DEBUG" ] && [ -z "$JEB_UNIVERSAL" ] && OPT=-Onone
mkdir -p "$build"
build_one() { # <folder name> [swiftc -target args]
  name=$1; shift
  tmp="$build/$name.tmp.$$"
  rm -rf "$tmp"; mkdir -p "$tmp"
  # shellcheck disable=SC2086
  swiftc $OPT -parse-as-library -emit-library -static -emit-module -module-name JebSim \
    -emit-module-path "$tmp/JebSim.swiftmodule" -o "$tmp/libJebSim.a" "$@" $FILES
  rm -rf "$build/$name"
  mv "$tmp" "$build/$name" # one rename, so a watcher never sees half a library
}
if [ -n "$JEB_UNIVERSAL" ]; then
  for a in arm64 x86_64; do build_one "$a" -target "$a-apple-macos15"; done
else
  build_one native -target "$(uname -m)-apple-macos15"
fi
