#!/bin/sh
# Builds the jebsim command line tool (dev only, never shipped): JebSim's library plus the dev recorder's replay (DevRecord.swift, built with
# -D JEB_DEV_BUILD, with DevTrace.swift and World/StoryReplyParse.swift). Output: JEB_OUT, else desktop/simtool/jebsim (gitignored).
set -e
here=$(cd "$(dirname "$0")" && pwd)
src="$here/../src"
. "$here/../tests/jebsim-lib.sh"
jebsim_build
out="${JEB_OUT:-$here/jebsim}"
mkdir -p "$(dirname "$out")"
swiftc -O -warnings-as-errors -target "$(uname -m)-apple-macos15" -D JEB_DEV_BUILD -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim \
  "$here/main.swift" "$src/DevRecord.swift" "$src/DevTrace.swift" "$src/World/StoryReplyParse.swift" -lsqlite3 -o "$out"
