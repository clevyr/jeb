#!/bin/sh
# P1/P2: the story pipeline driver (desktop/tests/pipeline-test.swift) against the real StoryDirector, World, Store reader and JebSim, with
# a fake mod standing in for Claude Code. Compiles the driver (a dev build: -D JEB_DEV_BUILD, DevTrace.swift) and runs each scenario
# (good, bad-good, bad-bad, no-budget, silence) on a temp home and a temp store, TZ=UTC. Its report and canon dump are diffed against
# desktop/tests/golden/pipeline/<scenario>.txt (check.sh does not walk that folder). --update rewrites the goldens (review every changed line first).
# Then the catch-up phase (CC6) runs on its own home.
# `--build OUT` only compiles the driver to OUT (what dev/run uses): nothing is printed on success, no scenario runs.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
update=0; build_only=""
case "${1:-}" in
  --update) update=1;;
  --build) [ -n "${2:-}" ] || { echo "usage: sh desktop/tests/run-pipeline-test.sh --build OUT" >&2; exit 2; }; build_only=$2;;
  "") ;;
  *) echo "usage: sh desktop/tests/run-pipeline-test.sh [--update | --build OUT]" >&2; exit 2;;
esac
. "$here/jebsim-lib.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/jeb-pipeline.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
if [ -n "$build_only" ]; then jebsim_build > "$tmp/jebsim.txt" 2>&1 || { cat "$tmp/jebsim.txt" >&2; exit 1; }
else jebsim_build || exit 1; fi
src="$root/desktop/src"
cp "$here/pipeline-test.swift" "$tmp/main.swift"     # top-level code must be main.swift when more than one file compiles
compile() {   # compile <out>
  swiftc -warnings-as-errors -D JEB_DEV_BUILD -target "$(uname -m)-apple-macos15" -I "$JEBSIM_MODDIR" -L "$JEBSIM_MODDIR" -lJebSim \
    "$src/World/WorldSchema.swift" "$src/World/WorldStore.swift" "$src/World/WorldImport.swift" "$src/World/WorldBackup.swift" "$src/World/StoryStore.swift" \
    "$src/World/StorySignals.swift" "$src/World/WorldCanon.swift" "$src/World/StoryAsk.swift" "$src/World/StoryReplyParse.swift" "$src/World/StoryReply.swift" \
    "$src/World/World.swift" "$src/ConnectorWire.swift" "$src/Sanitize.swift" "$src/ConnectorHost.swift" "$src/MigrationGate.swift" \
    "$src/StoryDirector.swift" "$src/Store.swift" "$src/Defaults.swift" "$src/DevTrace.swift" "$src/DevRecord.swift" "$src/StoryInspector.swift" "$tmp/main.swift" -lsqlite3 -o "$1"
}
if [ -n "$build_only" ]; then compile "$build_only" > "$tmp/build.txt" 2>&1 || { cat "$tmp/build.txt" >&2; exit 1; }; exit 0; fi
compile "$tmp/pipeline" || { echo "FAIL  the pipeline driver did not build"; exit 1; }
rc=0
mkdir -p "$tmp/out"
DAYS=3
for sc in good bad-good bad-bad no-budget silence; do
  home="$tmp/home-$sc"; mkdir -p "$home"
  env -i PATH="$PATH" HOME="$tmp/hm" TZ=UTC LC_ALL=C LANG=C "$tmp/pipeline" --phase all --home "$home" --days $DAYS --seed 424242 --scenario "$sc" --model stub > "$tmp/out/$sc.txt" 2> "$tmp/out/$sc.err" || { cat "$tmp/out/$sc.err"; echo "FAIL  P1 $sc: the driver exited non-zero"; rc=1; continue; }
  if [ "$update" = 1 ]; then continue; fi
  # a run that fails below still compares to its golden; the database checks come after
  if diff -u "$here/golden/pipeline/$sc.txt" "$tmp/out/$sc.txt" > "$tmp/out/$sc.diff"; then echo "PASS  P1 $sc: report and canon dump equal golden/pipeline/$sc.txt"
  else head -40 "$tmp/out/$sc.diff"; echo "FAIL  P1 $sc: differs from golden/pipeline/$sc.txt"; rc=1; fi
done
db() { sqlite3 -readonly "$1/world.db" "$2"; }   # <home> <sql>
if [ "$update" != 1 ]; then
  # P1: story_beat rows from the model's replies are in world.db for good and bad-good
  for sc in good bad-good; do
    n=$(db "$tmp/home-$sc" "SELECT count(*) FROM story_beat WHERE author = 'haiku'")
    if [ "${n:-0}" -ge 3 ]; then echo "PASS  P1 $sc: world.db holds $n story_beat rows written from replies"; else echo "FAIL  P1 $sc: world.db holds ${n:-0} story_beat rows from replies"; rc=1; fi
  done
  # P1: the dev trace is written (JEB_DEV=1), 0600, and holds the steps
  tr="$tmp/home-good/dev-trace.db"
  kinds=$(sqlite3 -readonly "$tr" "SELECT group_concat(kind, ',') FROM (SELECT DISTINCT kind FROM ev ORDER BY kind)")
  mode=$(stat -f %Lp "$tr")
  if [ "$kinds" = "apply,ask,outage,ring,take" ] && [ "$mode" = 600 ]; then echo "PASS  P1 good: dev-trace.db is 0600 and holds the ask, ring, take, apply and outage steps"; else echo "FAIL  P1 good: dev-trace.db kinds=$kinds mode=$mode"; rc=1; fi
  # P2: one ask per slot per working day (3 days x 2 slots), none a second time, whatever the mod does
  for sc in good bad-good bad-bad no-budget silence; do
    n=$(db "$tmp/home-$sc" "SELECT count(*) FROM story_ask"); d=$(db "$tmp/home-$sc" "SELECT count(*) FROM (SELECT DISTINCT day, slot FROM story_ask)")
    t=$(db "$tmp/home-$sc" "SELECT max(tries) FROM story_ask")
    if [ "$n" = $((DAYS * 2)) ] && [ "$d" = "$n" ] && [ "$t" = 1 ]; then echo "PASS  P2 $sc: $n asks, one per slot, each tried once (no second ask)"; else echo "FAIL  P2 $sc: asks=$n distinct=$d max tries=$t"; rc=1; fi
  done
  # P2: a decline hands its slot to the local director at once: every ask ends local, each with one local plan step and no beat from a reply
  s=$(db "$tmp/home-bad-bad" "SELECT group_concat(DISTINCT state) FROM story_ask"); l=$(grep -c "local plan slot=" "$tmp/out/bad-bad.txt"); b=$(db "$tmp/home-bad-bad" "SELECT count(*) FROM story_beat WHERE author = 'haiku'")
  if [ "$s" = local ] && [ "$l" = $((DAYS * 2)) ] && [ "$b" = 0 ]; then echo "PASS  P2 bad-bad: every declined ask went local ($l local plan steps)"; else echo "FAIL  P2 bad-bad: states=$s local plans=$l reply beats=$b"; rc=1; fi
  # P2: no reply by the deadline (silence, no budget): every ask goes local, each with one local plan step and no beat from a reply
  for sc in no-budget silence; do
    s=$(db "$tmp/home-$sc" "SELECT group_concat(DISTINCT state) FROM story_ask"); l=$(grep -c "local plan slot=" "$tmp/out/$sc.txt"); b=$(db "$tmp/home-$sc" "SELECT count(*) FROM story_beat WHERE author = 'haiku'")
    if [ "$s" = local ] && [ "$l" = $((DAYS * 2)) ] && [ "$b" = 0 ]; then echo "PASS  P2 $sc: every ask went local after its deadline ($l local plan steps)"; else echo "FAIL  P2 $sc: states=$s local plans=$l reply beats=$b"; rc=1; fi
  done

  # P3: the two phases apart, as dev/run drives them with the real model: phase ask writes the ask and never creates the store;
  # a reply planted in the store between is taken by phase take, which only reads the store.
  sh_home="$tmp/home-split"; sh_store="$tmp/split-store.json"; mkdir -p "$sh_home"
  run_split() { env -i PATH="$PATH" HOME="$tmp/hm" TZ=UTC LC_ALL=C LANG=C JEB_STORE_PATH="$sh_store" "$tmp/pipeline" --home "$sh_home" --seed 424242 --model real "$@"; }
  run_split --phase ask --start 1780300800 > "$tmp/out/split-ask.txt" 2> "$tmp/out/split-ask.err" || { cat "$tmp/out/split-ask.err"; rc=1; }
  if grep -q "ask written slot=am" "$tmp/out/split-ask.txt" && [ -f "$sh_home/story-ask.json" ] && [ ! -e "$sh_store" ]; then echo "PASS  P3 phase ask writes the ask file and does not create the store"; else cat "$tmp/out/split-ask.txt"; echo "FAIL  P3 phase ask"; rc=1; fi
  id=$(db "$sh_home" "SELECT id FROM story_ask")
  printf '{"story":{"ring":[{"beats":[{"cue":"arrive","kind":"meet","line":"A tinker with a squeaky cart rolls up behind Jeb.","short":"Squeaky cart here.","who":["n1"]}],"departs":[],"id":"%s","interpretations":[],"newcomers":[{"kind":"tinker","kit":{"build":"stocky","form":"person","hat":"brim","main":"denim","rests":"ground","size":"m","trim":"wood"},"ref":"n1","role":"figure","trait":"mends anything but his own cart"}],"plants":[],"summary":"A tinker turns up on the road.","thread":null,"v":1,"wants":[]}],"v":1}}\n' "$id" > "$sh_store"
  cp "$sh_store" "$tmp/split-store.before"
  run_split --phase take --start 1780311720 > "$tmp/out/split-take.txt" 2> "$tmp/out/split-take.err" || { cat "$tmp/out/split-take.err"; rc=1; }
  st=$(db "$sh_home" "SELECT state FROM story_ask"); bt=$(db "$sh_home" "SELECT count(*) FROM story_beat WHERE author = 'haiku'")
  if grep -q '"admitted":1' "$tmp/out/split-take.txt" && grep -q 'take result {"acted":1}' "$tmp/out/split-take.txt" && [ "$st" = answered ] && [ "$bt" = 1 ] && cmp -s "$sh_store" "$tmp/split-store.before"; then
    echo "PASS  P3 phase take reopens the world, applies the planted reply (ask answered, one story_beat) and leaves the store as it was"
  else cat "$tmp/out/split-take.txt"; echo "FAIL  P3 phase take (state=$st beats=$bt)"; rc=1; fi

  # CC6 (story-engine 3.11): the app's side of the catch-up chapter (last-seen, launch, sleep, wake) against a real world.db
  home="$tmp/home-catchup"; mkdir -p "$home"
  env -i PATH="$PATH" HOME="$tmp/hm" TZ=UTC LC_ALL=C LANG=C "$tmp/pipeline" --phase catchup --home "$home" --seed 424242 > "$tmp/out/catchup.txt" 2> "$tmp/out/catchup.err" || { cat "$tmp/out/catchup.err"; rc=1; }
  grep -E "^(PASS|FAIL)" "$tmp/out/catchup.txt" || { echo "FAIL  CC6 the catch-up phase printed no result"; rc=1; }
fi
if [ "$update" = 1 ]; then
  [ "$rc" = 0 ] || { echo "pipeline: not updating the goldens while a run fails" >&2; exit 1; }
  mkdir -p "$here/golden/pipeline"
  for sc in good bad-good bad-bad no-budget silence; do cp "$tmp/out/$sc.txt" "$here/golden/pipeline/$sc.txt"; done
  echo "pipeline: goldens updated"; exit 0
fi
exit $rc
