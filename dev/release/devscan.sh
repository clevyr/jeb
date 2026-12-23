#!/bin/sh
# devscan.sh <binary>: fails when the binary holds dev-only code, the code build.sh compiles in only with JEB_DEV_BUILD=1
# (DevRecord.swift, DevTrace.swift, StoryInspector.swift, SimComparePanel.swift, the time-skip menu). Every architecture of a universal binary is checked: its
# symbols (nm) for the dev-only type names and its strings for DevBuild.marker. The release runs it on the universal
# release build; desktop/tests/run-simday-test.sh runs it on a plain build and, as a positive control, on a dev build.
set -u
bin=${1:-}
[ -n "$bin" ] && [ -f "$bin" ] || { echo "usage: sh dev/release/devscan.sh <binary>" >&2; exit 2; }
archs=$(lipo -archs "$bin" 2>/dev/null) || { echo "devscan: cannot read the architectures of $bin" >&2; exit 2; }
syms='DevBuild|DevRecord|DevReplay|DevSkew|devTimeSkip|StoryInspector|DevCanonLog|DevTrace|SimBaseline|SimComparePanel'
rc=0
for a in $archs; do
  n=$(nm -arch "$a" "$bin" 2>/dev/null | swift demangle 2>/dev/null | /usr/bin/grep -E -c "$syms")
  s=$(strings -arch "$a" "$bin" 2>/dev/null | /usr/bin/grep -c 'JEB_DEV_BUILD_PRESENT')
  if [ "$n" -gt 0 ] || [ "$s" -gt 0 ]; then
    echo "devscan: $a holds dev-only code ($n dev symbols, $s marker strings)" >&2
    rc=1
  fi
done
[ $rc = 0 ] && echo "devscan: no dev-only code ($archs)"
exit $rc
