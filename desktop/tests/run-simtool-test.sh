#!/bin/sh
# D3: builds the jebsim tool (desktop/simtool/build.sh) into a temp folder and checks it. `jebsim play --days 7 --seed 1` under TZ=America/Chicago
# equals desktop/tests/jebsim-play-golden.txt, and is the same on a second run and with SWIFT_DETERMINISTIC_HASHING=1. --creative (asks made, never
# answered) raises the outage count a plain run leaves at 0; another seed gives another run. `jebsim day` runs a sim-day script (its output is that
# script's block of simday-golden.txt) and replays a tiny recorded .jsonl; `jebsim compare` summarizes two play outputs; bad arguments exit 2.
# --update rewrites the golden (review the diff first). Nothing is written into the repo.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
update=0
case "${1:-}" in --update) update=1;; "") ;; *) echo "usage: sh desktop/tests/run-simtool-test.sh [--update]" >&2; exit 2;; esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-simtool.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/home"
JEB_OUT="$tmp/jebsim" sh "$root/desktop/simtool/build.sh" > "$tmp/build.txt" 2>&1 || { cat "$tmp/build.txt"; echo "FAIL  D3 jebsim did not build"; exit 1; }
bin="$tmp/jebsim"
rc=0

# jebsim <hashing: random|fixed> <args...>: stdout of one run in a clean environment
jebsim() {
  hashing=""
  [ "$1" = fixed ] && hashing="SWIFT_DETERMINISTIC_HASHING=1"
  shift
  # shellcheck disable=SC2086
  env -i PATH="$PATH" HOME="$tmp/home" TZ=America/Chicago LC_ALL=C LANG=C $hashing "$bin" "$@"
}
check() { if [ "$2" = 0 ]; then echo "PASS  $1"; else echo "FAIL  $1"; rc=1; fi; }

jebsim random play --days 7 --seed 1 > "$tmp/first.txt" 2> "$tmp/first.err" || { cat "$tmp/first.err"; echo "FAIL  D3 jebsim play exited non-zero"; exit 1; }
if [ "$update" = 1 ]; then
  cp "$tmp/first.txt" "$here/jebsim-play-golden.txt"
  echo "simtool: golden updated ($(wc -l < "$here/jebsim-play-golden.txt" | tr -d ' ') lines)"
  exit 0
fi
if [ -f "$here/jebsim-play-golden.txt" ] && diff -u "$here/jebsim-play-golden.txt" "$tmp/first.txt" > "$tmp/diff.txt"; then check "D3 jebsim play --days 7 --seed 1 equals jebsim-play-golden.txt" 0
else head -40 "$tmp/diff.txt" 2>/dev/null; check "D3 jebsim play --days 7 --seed 1 equals jebsim-play-golden.txt" 1; fi
sleep 1
jebsim random play --days 7 --seed 1 > "$tmp/later.txt" 2>&1
jebsim fixed play --days 7 --seed 1 > "$tmp/hashing.txt" 2>&1
cmp -s "$tmp/first.txt" "$tmp/later.txt"; check "D3 a second run is identical" $?
cmp -s "$tmp/first.txt" "$tmp/hashing.txt"; check "D3 a run with SWIFT_DETERMINISTIC_HASHING=1 is identical" $?

# the seed matters
jebsim random play --days 7 --seed 2 > "$tmp/seed2.txt" 2>&1
cmp -s "$tmp/first.txt" "$tmp/seed2.txt"; [ $? = 0 ] && s=1 || s=0; check "D3 another seed gives another run" $s

# --creative: asks never answered, so the outage count rises (and is the same under both hashing modes)
jebsim random play --days 7 --seed 1 --creative > "$tmp/creative.txt" 2>&1
jebsim fixed play --days 7 --seed 1 --creative > "$tmp/creative-fixed.txt" 2>&1
plain=$(sed -n 's/^outage days=\([0-9]*\) .*/\1/p' "$tmp/first.txt")
raised=$(sed -n 's/^outage days=\([0-9]*\) .*/\1/p' "$tmp/creative.txt")
[ -n "$plain" ] && [ -n "$raised" ] && [ "$plain" = 0 ] && [ "$raised" -gt 0 ]; check "D3 --creative raises the outage count (plain $plain, creative $raised)" $?
cmp -s "$tmp/creative.txt" "$tmp/creative-fixed.txt"; check "D3 a --creative run is the same under the other hashing mode" $?

# jebsim day <script.json>: SimDay unchanged, so the output is the script's block of the sim-day golden
jebsim random day "$here/simday/errands.json" > "$tmp/day.txt" 2> "$tmp/day.err"; code=$?
awk '/^== /{p = ($0 == "== errands")} p' "$here/simday-golden.txt" > "$tmp/day-want.txt"
[ "$code" = 0 ] && [ -s "$tmp/day-want.txt" ] && cmp -s "$tmp/day.txt" "$tmp/day-want.txt"; check "D3 jebsim day errands.json equals its block of simday-golden.txt" $?

# jebsim day <file.jsonl>: a recording replayed. 2026-12-14 10:00 Chicago, a connector signal and two minutes.
t0=$(TZ=UTC date -j -f '%Y-%m-%d %H:%M:%S' '2026-12-14 16:00:00' +%s)
ms=$((t0 * 1000))
{
  printf '{"k":"start","t":%s,"tz":"America/Chicago","v":1}\n' "$ms"
  printf '{"k":"signal","t":%s,"kind":"connector","source":"slack","count":2,"at":%s}\n' "$((ms + 60000))" "$((ms + 60000))"
  printf '{"k":"minute","t":%s}\n' "$((ms + 120000))"
  printf '{"k":"minute","t":%s}\n' "$((ms + 180000))"
} > "$tmp/rec.jsonl"
jebsim random day "$tmp/rec.jsonl" > "$tmp/replay.txt" 2> "$tmp/replay.err"; code=$?
[ "$code" = 0 ] && [ "$(wc -l < "$tmp/replay.txt" | tr -d ' ')" = 3 ] && /usr/bin/grep -q '^2026-12-14 10:01:00 +60.000 signal' "$tmp/replay.txt" && /usr/bin/grep -q '^2026-12-14 10:03:00 +180.000 minute' "$tmp/replay.txt"; check "D3 jebsim day recording.jsonl replays its three events" $?
jebsim fixed day "$tmp/rec.jsonl" > "$tmp/replay-fixed.txt" 2>&1
cmp -s "$tmp/replay.txt" "$tmp/replay-fixed.txt"; check "D3 the replay is the same under the other hashing mode" $?
jebsim random day "$tmp/none.jsonl" > /dev/null 2>&1; [ $? = 1 ]; check "D3 jebsim day with a recording that is not there exits 1" $?

# jebsim compare <before> <after>: exit 0 "no change", 1 with a summary, 2 for bad input
compare() { jebsim random compare "$1" "$2" > "$tmp/cmp.txt" 2> "$tmp/cmp.err"; code=$?; }
has() { /usr/bin/grep -qxF -- "$1" "$tmp/cmp.txt"; }
same() { [ "$code" = 0 ] && [ "$(cat "$tmp/cmp.txt")" = "no change" ]; }

compare "$tmp/first.txt" "$tmp/later.txt"; same; check "compare: identical runs are no change" $?
compare "$tmp/first.txt" "$tmp/hashing.txt"; same; check "compare: the other hashing mode is no change" $?

sed 's/^\(2026-12-14 Mon .*\) beats=7 /\1 beats=9 /' "$tmp/first.txt" > "$tmp/count.txt"
compare "$tmp/first.txt" "$tmp/count.txt"
[ "$code" = 1 ] && has "first day that differs: 2026-12-14 Mon" && has "2026-12-14 Mon: beats 7 -> 9"; check "compare: a changed daily count is reported" $?

awk '{print} $0 == "== entities" {print "e000000000abc figure miller '\''Zed Tester'\'' here anchor=0 days=1 origin=local look={} seen=12-16 10:00 trait=tests things"}' "$tmp/first.txt" > "$tmp/added.txt"
compare "$tmp/first.txt" "$tmp/added.txt"
[ "$code" = 1 ] && has "characters and places: 1 added" && has "+ Zed Tester (figure miller)"; check "compare: an added character is reported" $?

entity=$(awk '$0 == "== entities" {getline; print $1; exit}' "$tmp/first.txt")
current=$(awk '$1 == "current" {print $2; exit}' "$tmp/first.txt")
sed -e "s/$entity/e000000000001/g" -e "s/$current/cfffffffffff0/g" "$tmp/first.txt" > "$tmp/ids.txt"
compare "$tmp/first.txt" "$tmp/ids.txt"
[ -n "$entity" ] && [ -n "$current" ] && ! cmp -s "$tmp/first.txt" "$tmp/ids.txt" && same; check "compare: different generated ids alone are no change" $?

compare "$tmp/first.txt" "$tmp/seed2.txt"
[ "$code" = 2 ] && [ ! -s "$tmp/cmp.txt" ] && /usr/bin/grep -q 'seed' "$tmp/cmp.err"; check "compare: mismatched settings exit 2 and name the setting" $?

compare "$tmp/first.txt" "$tmp/none.txt"
[ "$code" = 2 ] && [ ! -s "$tmp/cmp.txt" ] && /usr/bin/grep -q 'none.txt' "$tmp/cmp.err"; check "compare: an unreadable file exits 2" $?

sed 's/^outage days=0 flag=no$/outage days=0 flag=yes/' "$tmp/first.txt" > "$tmp/other.txt"
compare "$tmp/first.txt" "$tmp/other.txt"
[ "$code" = 1 ] && has "other lines changed: 1"; check "compare: a difference no rule describes is still reported" $?

# a big difference (seed 2 passed off as seed 1): the cap on listed items leaves room for both removed and added ones
sed '1s/seed=2/seed=1/' "$tmp/seed2.txt" > "$tmp/big.txt"
jebsim random compare "$tmp/first.txt" "$tmp/big.txt" > "$tmp/big-out.txt" 2>&1
awk '/^beats: /{p=1; next} p && !/^[-+~] /{exit} p' "$tmp/big-out.txt" > "$tmp/big-beats.txt"
[ "$(wc -l < "$tmp/big-beats.txt" | tr -d ' ')" = 8 ] && [ "$(/usr/bin/grep -c '^- ' "$tmp/big-beats.txt")" = 4 ] && [ "$(/usr/bin/grep -c '^+ ' "$tmp/big-beats.txt")" = 4 ]; check "D3 compare lists both removed and added items of a big difference" $?

# bad arguments exit 2
bad=0
for a in "" "nope" "day" "day x.txt" "day a.json b.json" "play" "play --days 7" "play --seed 1" "play --days x --seed 1" "play --days 0 --seed 1" "play --days 7 --seed -1" "play --days 7 --seed 1 --extra" "play --days" "compare" "compare a.txt" "compare a.txt b.txt c.txt"; do
  # shellcheck disable=SC2086
  jebsim random $a > /dev/null 2>&1
  [ $? = 2 ] || { echo "  exit was not 2 for: jebsim $a"; bad=1; }
done
check "D3 bad arguments exit 2" $bad
exit $rc
