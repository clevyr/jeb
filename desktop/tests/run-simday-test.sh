#!/bin/sh
# The sim-day golden. Builds the app into a temp folder (never over JebDesktop or JebDesktop.dev), runs every
# desktop/tests/simday/*.json script with JEB_SIMDAY (a manual clock, see the end of desktop/src/Bench.swift) under a fixed
# TZ and locale, joins the output and diffs it against simday-golden.txt. A script's sidecar <name>.env, if any, holds
# environment assignments for that run only (JEB_PLACE and JEB_PLACE_SINCE: the app reads them once at launch).
# P1: stdout equals the golden. P2: a second run a moment later, and a third with the hashing seed setting toggled
# (SWIFT_DETERMINISTIC_HASHING), give identical bytes: no wall-clock or dictionary-order leak.
# --update rewrites the golden (review the diff first). Nothing is written into the repo.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-simday-test.sh [--update]" >&2; exit 2;; esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-simday.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/home"
JEB_OUT="$tmp/JebDesktop" sh "$root/desktop/src/build.sh" > "$tmp/build.txt" 2>&1 || { cat "$tmp/build.txt"; echo "FAIL  simday: the app did not build"; exit 1; }

# run <label> <hashing: random|fixed>: every script's stdout, in file order, into $tmp/<label>.txt
run() {
  : > "$tmp/$1.txt"
  for s in "$here"/simday/*.json; do
    extra=""
    [ -f "${s%.json}.env" ] && extra=$(cat "${s%.json}.env")
    hashing=""
    [ "$2" = fixed ] && hashing="SWIFT_DETERMINISTIC_HASHING=1"
    # shellcheck disable=SC2086
    env -i PATH="$PATH" HOME="$tmp/home" TZ=America/Chicago LC_ALL=C LANG=C $hashing \
      JEB_BENCH=1 JEB_SIMDAY="$s" JEB_SIMDAY_ROOT="$root/desktop" JEB_ART_PATH="$root/mod/hooks/pixel-art.ts" JEB_STORE_PATH="$tmp/no-store.json" \
      $extra "$tmp/JebDesktop" >> "$tmp/$1.txt" 2> "$tmp/$1.err" || { echo "FAIL  simday: $(basename "$s") exited non-zero"; cat "$tmp/$1.err"; return 1; }
  done
}
rc=0
run first random || exit 1
sleep 2
run later random || exit 1
run hashing fixed || exit 1
cmp -s "$tmp/first.txt" "$tmp/later.txt" || { echo "FAIL  P2 a later run differs from the first"; diff "$tmp/first.txt" "$tmp/later.txt" | head -20; rc=1; }
cmp -s "$tmp/first.txt" "$tmp/hashing.txt" || { echo "FAIL  P2 a run with the other hashing seed setting differs from the first"; diff "$tmp/first.txt" "$tmp/hashing.txt" | head -20; rc=1; }
if [ "$update" = 1 ]; then
  [ "$rc" = 0 ] || { echo "simday: not updating the golden while a check fails" >&2; exit 1; }
  cp "$tmp/first.txt" "$here/simday-golden.txt"
  echo "simday: golden updated ($(wc -l < "$here/simday-golden.txt" | tr -d ' ') lines)"
  exit 0
fi
if diff -u "$here/simday-golden.txt" "$tmp/first.txt" > "$tmp/diff.txt"; then
  [ "$rc" = 0 ] && echo "PASS  simday: output equals simday-golden.txt, and is the same on a later run and with the other hashing seed setting"
else
  head -60 "$tmp/diff.txt"; echo "FAIL  P1 output differs from simday-golden.txt"; rc=1
fi
exit $rc
