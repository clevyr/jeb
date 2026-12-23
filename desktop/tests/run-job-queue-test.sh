#!/bin/sh
# Compiles desktop/src/JobQueue.swift with job-queue-test.swift (plain swiftc, no XCTest). The queue only needs the types in
# ConnectorHost.swift (JobRunner, JobStateStore, HostClock, JobSpec), so ConnectorWire.swift, Sanitize.swift and ConnectorHost.swift
# compile too; JobConditions.swift (SystemConditions) is AppKit and is not compiled; the JobConditions protocol lives in JobQueue.swift. Prints ok/FAIL rows; nothing is written into the repo.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
[ "${1:-}" = "" ] || { echo "usage: sh desktop/tests/run-job-queue-test.sh" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-job-queue.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/job-queue-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
swiftc -warnings-as-errors -target "$(uname -m)-apple-macos15" "$root/desktop/src/ConnectorWire.swift" "$root/desktop/src/Sanitize.swift" "$root/desktop/src/ConnectorHost.swift" "$root/desktop/src/JobQueue.swift" "$tmp/main.swift" -o "$tmp/job-queue-test"
rc=0
"$tmp/job-queue-test" > "$tmp/out.txt" || rc=1
cat "$tmp/out.txt"
! grep -q "^FAIL" "$tmp/out.txt" || rc=1
exit $rc
