#!/bin/sh
# The story-beats goldens (story-engine 3.10): what the road and the arrival show when a model reply's beat is taken.
# Builds the app into a temp folder (never over JebDesktop or JebDesktop.dev) and runs, under TZ=America/Chicago with a clean environment:
#   (a) the sim-day scripts in desktop/tests/story-beats/*.json (JEB_SIMDAY, a manual clock): the `story` op applies a fixture store's
#       reply ring, then the trip's leave, road and arrive steps print, the road step with the beat's cast (` cast=`: people, things, crowd, `@place`) and its line, and a stay beat at home;
#   (b) each story-* parity fixture through the bench (JEB_BENCH_FREEZE, JEB_BENCH_AGO setting the trip back so the frozen picture is on
#       the road or arrived): the geometry line (cut to its place and strip counts: the screen's size is the machine's), `stage cast` (what the Stage budget drew over what the beat named, and how many of those were drawn from a sprite) and the step line, its time normalised.
# The output of each is compared with desktop/tests/golden/runtime/story-beats/<name>.txt (check.sh does not walk that folder).
# --update rewrites the goldens (read them first). Nothing is written into the repo otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
gold="$here/golden/runtime/story-beats"
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-story-beats-test.sh [--update]" >&2; exit 2;; esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-story-beats.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/home" "$tmp/out"
JEB_OUT="$tmp/JebDesktop" sh "$root/desktop/src/build.sh" > "$tmp/build.txt" 2>&1 || { cat "$tmp/build.txt"; echo "FAIL  story-beats: the app did not build"; exit 1; }
base() { env -i PATH="$PATH" HOME="$tmp/home" TZ=America/Chicago LC_ALL=C LANG=C JEB_ART_PATH="$root/mod/hooks/pixel-art.ts" "$@"; }

# (a) the sim-day scripts
for s in "$here"/story-beats/*.json; do
  n=$(basename "$s" .json)
  base JEB_BENCH=1 JEB_SIMDAY="$s" JEB_SIMDAY_ROOT="$root/desktop" JEB_STORE_PATH="$tmp/no-store.json" "$tmp/JebDesktop" > "$tmp/out/$n.txt" 2> "$tmp/err.txt" \
    || { echo "FAIL  story-beats: $n exited non-zero"; cat "$tmp/err.txt"; exit 1; }
done
# (b) the parity fixtures, frozen at 2026-10-21 15:00 Eastern (the fixtures' own moment), at home since 400 s, the trip set back by `ago` seconds
now=1792609200000
bench() { # <fixture> <ago> [<output name>] [<extra env assignment>]
  base ${4:-} JEB_BENCH=0.01 JEB_BENCH_FREEZE=1 JEB_BENCH_SCALE=1 JEB_BENCH_STORY=1 JEB_STORE_PATH="${store:-$root/desktop/src/fixtures}/$1.store.json" \
    JEB_NOW=$now JEB_PLACE=home JEB_PLACE_SINCE=400 JEB_BENCH_AGO="$2" "$tmp/JebDesktop" 2> "$tmp/err.txt" \
    | grep -E '^(geometry|stage cast |step )' | sed -E 's/^step t=[0-9.]+/step t=T/; s/^geometry scene .* place /geometry place /' > "$tmp/out/${3:-$1}.txt" \
    || { echo "FAIL  story-beats: ${3:-$1} did not run"; cat "$tmp/err.txt"; exit 1; }
}
bench story-meet 11
bench story-place 11
bench story-setpiece 11
bench story-arrive 19
bench story-declined 11
bench story-home 5
# story-home with a drawn sprite for one newcomer (chunk 3.17): drawn, then hidden so the kit is drawn. The fixture is test-only.
store="$here/story-beats/fixtures"
bench story-sprite 5
bench story-sprite 5 story-sprite-hidden JEB_BENCH_HIDE_SPRITES=1

rc=0
if [ "$update" = 1 ]; then
  mkdir -p "$gold"
  cp "$tmp"/out/*.txt "$gold/"
  echo "story-beats: goldens updated ($(ls "$gold" | wc -l | tr -d ' ') files)"
  exit 0
fi
for f in "$tmp"/out/*.txt; do
  n=$(basename "$f")
  if [ ! -f "$gold/$n" ]; then echo "FAIL  story-beats: no golden for $n"; rc=1; continue; fi
  diff -u "$gold/$n" "$f" > "$tmp/diff.txt" || { head -40 "$tmp/diff.txt"; echo "FAIL  story-beats: $n differs from its golden"; rc=1; }
done
for g in "$gold"/*.txt; do [ -f "$g" ] && [ ! -f "$tmp/out/$(basename "$g")" ] && { echo "FAIL  story-beats: stale golden $(basename "$g")"; rc=1; }; done
[ "$rc" = 0 ] && echo "PASS  story-beats: every output equals its golden"
exit $rc
