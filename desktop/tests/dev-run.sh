#!/bin/sh
# dev-run.sh: tests dev/run (the repo-only dev entry point) against stubs. HOME, the dev home, the store folder
# and every binary are throwaway: a fake launchctl fails the test if anything calls it, the "installed jebctl"
# logs its argv, the "dev app" is a shell stub that records its environment and sleeps, and the "claude" prints
# what it was given. Nothing here touches ~/.jeb, ~/Library, ~/.claude or a real Jeb.
#
#   sh desktop/tests/dev-run.sh
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
RUN=$ROOT/dev/run
T=$(mktemp -d "${TMPDIR:-/tmp}/jeb-dev-run.XXXXXX") || exit 1
T=$(cd "$T" && pwd -P)
FAILS=0
cleanup() {
  [ -f "$H/dev.pid" ] && kill -KILL "$(cat "$H/dev.pid")" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT INT TERM

for v in $(env | sed -n 's/^\(JEB_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
HOME=$T/home; export HOME
H=$T/dev-home
REAL="$HOME/Library/Application Support/Jeb"
mkdir -p "$HOME" "$T/bin" "$T/store"
export JEB_DEV_HOME=$H JEB_DEV_STORE_DIR=$T/store JEB_DEV_JEBCTL=$T/jebctl JEB_DEV_BIN=$T/devbin JEB_DEV_CLAUDE=$T/claude JEB_DEV_APP_NAME=sleep
PATH=$T/bin:/usr/bin:/bin:/usr/sbin:/sbin; export PATH

printf '#!/bin/sh\ntouch "%s/launchctl-called"\nexit 1\n' "$T" > "$T/bin/launchctl"
cat > "$T/jebctl" <<STUB
#!/bin/sh
# status reports what the seed files say; every other call is logged with whether JEB_HOME was set
if [ "\$1" = status ]; then
  if [ -e "$HOME/seed-running" ]; then echo "running: 1"; else echo "running: 0"; fi
  exit 0
fi
echo "\$* JEB_HOME=\${JEB_HOME-unset}" >> "$T/jebctl.log"
STUB
cat > "$T/devbin" <<STUB
#!/bin/sh
env > "$T/launch.env"
echo \$\$ > "\$JEB_PID_FILE"
exec sleep 300
STUB
cat > "$T/claude" <<'STUB'
#!/bin/sh
for a in "$@"; do echo "ARG:$a"; done
echo "JEB_HOME=$JEB_HOME"
echo "JEB_DROP_NOW=${JEB_DROP_NOW-absent}"
STUB
chmod +x "$T/bin/launchctl" "$T/jebctl" "$T/devbin" "$T/claude"

ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1"; FAILS=$((FAILS + 1)); }
# eq NAME WANT GOT
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1"; printf '      want: %s\n      got:  %s\n' "$2" "$3"; fi; }
reset() { rm -rf "$H" "$T/jebctl.log" "$T/launch.env" "$T/store"/* "$HOME/seed-running" "$REAL"; }
log() { cat "$T/jebctl.log" 2>/dev/null; }

REPO_JSON=$ROOT/mod/.claude-plugin/plugin.json
REPO_HASH=$(shasum -a 256 "$REPO_JSON" | cut -c1-64)
STORE=$T/store/jeb-dev_inline-574da5d906c7.json

# ---- --dry-run: a literal plan, and nothing happens ----
reset
got=$(sh "$RUN" start --dry-run --no-build 2>&1); rc=$?
want="dev/run start: dry run, nothing is changed
  dev home   $H
  store      $STORE
  installed  record its state in $H/restore, then
             $T/jebctl pause-updates (unless already paused)
             $T/jebctl quit (if running)
  sync       copy mod/ to $H/plugin
  build      skipped (--no-build)
  launch     $T/devbin (detached; stderr appended to $H/run.log)
    env      JEB_HOME=$H
             JEB_STORE_PATH=$STORE
             JEB_MOD=$ROOT/mod
             JEB_PID_FILE=$H/dev.pid
             JEB_LAUNCHAGENTS=$H/no-agents
             JEB_NO_LAUNCHCTL=1
             JEB_DEFAULTS_SUITE=com.jeb.desktop.dev
             JEB_DEV=1
    unset    JEB_START JEB_HANDOFF_FROM"
eq "dry-run: exit 0" 0 "$rc"
eq "dry-run: the plan" "$want" "$got"
[ ! -e "$H" ] && [ ! -e "$T/jebctl.log" ] && [ ! -e "$T/launch.env" ] && ok "dry-run: nothing created or called" || bad "dry-run: nothing created or called"

# ---- refusals ----
reset
JEB_DEV_HOME=$REAL sh "$RUN" start --no-build >/dev/null 2>&1; rc=$?
[ $rc -ne 0 ] && [ ! -e "$T/launch.env" ] && [ ! -e "$T/jebctl.log" ] && ok "refuses the real Jeb home" || bad "refuses the real Jeb home (rc $rc)"
JEB_DEV_HOME=$HOME/.claude/jeb-desktop sh "$RUN" start --no-build >/dev/null 2>&1; rc=$?
[ $rc -ne 0 ] && [ ! -e "$T/launch.env" ] && ok "refuses the legacy Jeb home" || bad "refuses the legacy Jeb home (rc $rc)"
JEB_DEV_HOME=$REAL sh "$RUN" stop --purge >/dev/null 2>&1; rc=$?
[ $rc -ne 0 ] && ok "refuses stop --purge on the real Jeb home" || bad "refuses stop --purge on the real Jeb home"

# ---- start: installed app running, updates on ----
reset
touch "$HOME/seed-running"
JEB_HOME=bogus JEB_START=launchd JEB_HANDOFF_FROM=1234 JEB_HOLIDAY=none sh "$RUN" start --no-build >"$T/start.out" 2>&1; rc=$?
eq "start: exit 0" 0 "$rc"
eq "start: pause-updates, then quit, JEB_HOME unset" "pause-updates JEB_HOME=unset
quit JEB_HOME=unset" "$(log)"
eq "start: restore" "paused_before=0
running_before=1" "$(cat "$H/restore")"
want="JEB_DEFAULTS_SUITE=com.jeb.desktop.dev
JEB_DEV=1
JEB_HOLIDAY=none
JEB_HOME=$H
JEB_LAUNCHAGENTS=$H/no-agents
JEB_MOD=$ROOT/mod
JEB_NO_LAUNCHCTL=1
JEB_PID_FILE=$H/dev.pid
JEB_STORE_PATH=$STORE"
eq "start: launch env (JEB_START and JEB_HANDOFF_FROM unset)" "$want" "$(grep '^JEB_' "$T/launch.env" | grep -v '^JEB_DEV_' | sort)"
PID=$(cat "$H/dev.pid" 2>/dev/null)
kill -0 "$PID" 2>/dev/null && ok "start: dev app running under the pid in dev.pid" || bad "start: dev app running under the pid in dev.pid"
[ ! -e "$T/launchctl-called" ] && ok "start: launchctl never called" || bad "start: launchctl never called"

# staged plugin
P=$H/plugin
eq "sync: staged name" '"name": "jeb-dev",' "$(grep '"name"' "$P/.claude-plugin/plugin.json" | sed 's/^ *//')"
sed 's/"name": "jeb-dev"/"name": "jeb"/' "$P/.claude-plugin/plugin.json" > "$T/restored.json"
eq "sync: other fields unchanged" "$REPO_HASH" "$(shasum -a 256 "$T/restored.json" | cut -c1-64)"
for f in hooks/register.tsx hooks/flags.ts hooks/pixel-art.ts types/index.d.ts; do
  [ -f "$P/$f" ] && ok "sync: $f staged" || bad "sync: $f staged"
done
nrepo=$(grep -c "atom({ plugin: 'jeb'," "$ROOT/mod/hooks/register.tsx")
[ "$nrepo" -gt 0 ] && ok "sync: repo atoms are owned by jeb ($nrepo)" || bad "sync: repo atoms are owned by jeb"
eq "sync: staged atoms owned by jeb-dev" "$nrepo" "$(grep -c "atom({ plugin: 'jeb-dev'," "$P/hooks/register.tsx")"
eq "sync: no staged atom left owned by jeb" "0" "$(cat "$P"/hooks/*.ts "$P"/hooks/*.tsx | grep -c "atom({ plugin: 'jeb',")"
[ ! -e "$P/art/out" ] && ok "sync: art previews left out" || bad "sync: art previews left out"
eq "sync: repo plugin.json untouched" "$REPO_HASH" "$(shasum -a 256 "$REPO_JSON" | cut -c1-64)"

# status, and a second start refuses while the first lives
sh "$RUN" status > "$T/status.out" 2>&1
grep -q "dev app: running, pid $PID" "$T/status.out" && ok "status: running pid" || bad "status: running pid"
grep -q "installed Jeb is paused/quit by dev/run; run dev/run stop" "$T/status.out" && ok "status: restore warning" || bad "status: restore warning"
: > "$T/jebctl.log"
sh "$RUN" start --no-build >/dev/null 2>&1; rc=$?
[ $rc -ne 0 ] && [ -z "$(log)" ] && ok "refuses a second start with a live dev.pid" || bad "refuses a second start with a live dev.pid (rc $rc)"

# claude
sh "$RUN" claude --resume abc "two words" > "$T/claude.out" 2>&1
want="ARG:--plugin-dir
ARG:$P
ARG:--settings
ARG:{\"enabledPlugins\":{\"jeb@jeb\":false,\"jeb@inline\":false}}
ARG:--resume
ARG:abc
ARG:two words
JEB_HOME=$H
JEB_DROP_NOW=absent"
eq "claude: argv and JEB_HOME, extra args passed through" "$want" "$(cat "$T/claude.out")"
JEB_DROP_NOW=9 sh "$RUN" claude > "$T/claude.out" 2>&1
eq "claude: an inherited JEB_DROP_NOW is dropped" "JEB_DROP_NOW=absent" "$(grep '^JEB_DROP_NOW=' "$T/claude.out")"
sh "$RUN" claude --surprise x > "$T/claude.out" 2>&1
eq "claude --surprise: JEB_DROP_NOW=1 and no --surprise in argv" "ARG:x
JEB_DROP_NOW=1" "$(grep -v -e '^ARG:--plugin-dir' -e "^ARG:$P" -e '^ARG:--settings' -e '^ARG:{' -e '^JEB_HOME=' "$T/claude.out")"
rm -rf "$P"
sh "$RUN" claude >/dev/null 2>&1
[ -f "$P/.claude-plugin/plugin.json" ] && ok "claude: syncs when plugin/ is missing" || bad "claude: syncs when plugin/ is missing"

# stop
sh "$RUN" stop > "$T/stop.out" 2>&1; rc=$?
eq "stop: exit 0" 0 "$rc"
kill -0 "$PID" 2>/dev/null && bad "stop: dev app terminated" || ok "stop: dev app terminated"
[ ! -e "$H/dev.pid" ] && [ ! -e "$H/restore" ] && ok "stop: dev.pid and restore removed" || bad "stop: dev.pid and restore removed"
eq "stop: start, then resume-updates (the log was emptied after start)" "start JEB_HOME=unset
resume-updates JEB_HOME=unset" "$(log)"
sh "$RUN" stop >/dev/null 2>&1; rc=$?
eq "stop: idempotent" 0 "$rc"
eq "stop: second run calls nothing more" 2 "$(log | wc -l | tr -d ' ')"

# ---- updates already paused, installed app not running: neither is touched ----
reset
mkdir -p "$REAL"; touch "$REAL/updates-paused"
sh "$RUN" start --no-build >/dev/null 2>&1
eq "pre-paused: no pause-updates, no quit" "" "$(log)"
eq "pre-paused: restore" "paused_before=1
running_before=0" "$(cat "$H/restore")"
sh "$RUN" stop >/dev/null 2>&1
eq "pre-paused: stop calls neither resume-updates nor start" "" "$(log)"
[ -e "$REAL/updates-paused" ] && ok "pre-paused: the pause file is still there" || bad "pre-paused: the pause file is still there"

# ---- pre-paused and running: quit and start, but no resume ----
reset
mkdir -p "$REAL"; touch "$REAL/updates-paused" "$HOME/seed-running"
sh "$RUN" start --no-build >/dev/null 2>&1
sh "$RUN" stop >/dev/null 2>&1
eq "pre-paused, running: quit then start, never resume-updates" "quit JEB_HOME=unset
start JEB_HOME=unset" "$(log)"

# ---- --alongside: the installed Jeb is never touched ----
reset
touch "$HOME/seed-running"
sh "$RUN" start --alongside --no-build >/dev/null 2>&1; rc=$?
eq "alongside: exit 0" 0 "$rc"
[ ! -e "$T/jebctl.log" ] && [ ! -e "$H/restore" ] && ok "alongside: no jebctl calls, no restore" || bad "alongside: no jebctl calls, no restore"
[ -s "$T/launch.env" ] && ok "alongside: dev app launched" || bad "alongside: dev app launched"
sh "$RUN" stop >/dev/null 2>&1
[ ! -e "$T/jebctl.log" ] && ok "alongside: stop calls nothing" || bad "alongside: stop calls nothing"

# ---- the one command: show the dev Jeb and return; no Claude Code session ----
reset
JEB_DEV_NO_BUILD=1 sh "$RUN" > "$T/up.out" 2>&1
rc=$?
eq "up: exit 0" 0 "$rc"
[ -s "$T/launch.env" ] && ok "up: dev app launched" || bad "up: dev app launched"
! grep -q "^ARG:" "$T/up.out" && ok "up: no Claude Code session" || bad "up: no Claude Code session"
eq "up: installed Jeb paused, not restored (the dev app keeps running)" "pause-updates JEB_HOME=unset" "$(log)"
[ -s "$H/dev.pid" ] && [ -f "$H/restore" ] && ok "up: dev.pid and restore kept" || bad "up: dev.pid and restore kept"
JEB_DEV_NO_BUILD=1 sh "$RUN" > "$T/up.out" 2>&1
grep -q "already running" "$T/up.out" && ok "up again: says the dev app already runs" || bad "up again: says the dev app already runs"
sh "$RUN" stop >/dev/null 2>&1

# ---- arguments to the bare command are a usage error (claude args go to dev/run claude) ----
reset
JEB_DEV_NO_BUILD=1 sh "$RUN" --resume abc > "$T/up.out" 2>&1; rc=$?
eq "bare args: exit 2" 2 "$rc"
grep -q "^usage:" "$T/up.out" && ok "bare args: usage printed" || bad "bare args: usage printed"
[ ! -e "$T/launch.env" ] && [ ! -e "$T/jebctl.log" ] && ok "bare args: nothing launched or paused" || bad "bare args: nothing launched or paused"

# ---- stop: a live dev.pid that is not the dev app is left alone, but dev.pid and restore are cleaned up ----
reset
mkdir -p "$H"
printf 'paused_before=1\nrunning_before=0\n' > "$H/restore"
tail -f /dev/null &
OTHER=$!
echo "$OTHER" > "$H/dev.pid"
sh "$RUN" stop > "$T/stop.out" 2>&1; rc=$?
eq "stop, not the dev app: exit 0" 0 "$rc"
grep -q "pid $OTHER in dev.pid is not the dev app; left alone" "$T/stop.out" && ok "stop, not the dev app: says it is left alone" || bad "stop, not the dev app: says it is left alone"
kill -0 "$OTHER" 2>/dev/null && ok "stop, not the dev app: the process is not killed" || bad "stop, not the dev app: the process is not killed"
[ ! -e "$H/dev.pid" ] && [ ! -e "$H/restore" ] && ok "stop, not the dev app: dev.pid removed and restore consumed" || bad "stop, not the dev app: dev.pid removed and restore consumed"
grep -q "installed Jeb restored" "$T/stop.out" && ok "stop, not the dev app: restores" || bad "stop, not the dev app: restores"
kill -KILL "$OTHER" 2>/dev/null
wait "$OTHER" 2>/dev/null

# ---- stop --purge ----
reset
sh "$RUN" start --alongside --no-build >/dev/null 2>&1
echo '{}' > "$STORE"
sh "$RUN" stop --purge >/dev/null 2>&1
[ ! -e "$H" ] && [ ! -e "$STORE" ] && ok "stop --purge: dev home and store removed" || bad "stop --purge: dev home and store removed"

# ---- pipeline: the story pipeline driver (stub) and the by-hand --model real probe (G0-G5) ----
SIM_STORE=$T/store/jeb-sim_inline-f18474e5662f.json
TODAY=$(date +%F)
cat > "$T/pipe" <<STUB
#!/bin/sh
echo "PIPE:\$* JEB_STORE_PATH=\${JEB_STORE_PATH-unset} JEB_STORY_HOURS=\${JEB_STORY_HOURS-unset}" >> "$T/pipe.log"
STUB
cat > "$T/claude-pipe" <<STUB
#!/bin/sh
touch "$T/claude-pipe-called"
for a in "\$@"; do echo "ARG:\$a"; done > "$T/claude-pipe.args"
{ echo "JEB_HOME=\${JEB_HOME-unset}"; echo "JEB_DEV=\${JEB_DEV-unset}"; echo "JEB_STORY_HEADLESS=\${JEB_STORY_HEADLESS-unset}"; } > "$T/claude-pipe.env"
echo '{"type":"result","total_cost_usd":0.0123,"usage":{"input_tokens":10,"output_tokens":2}}'
STUB
chmod +x "$T/pipe" "$T/claude-pipe"
preset() { reset; rm -f "$T/pipe.log" "$T/claude-pipe-called" "$T/claude-pipe.args" "$T/claude-pipe.env" "$SIM_STORE"; }
pipe() { JEB_DEV_PIPELINE_BIN=$T/pipe JEB_DEV_CLAUDE=$T/claude-pipe sh "$RUN" pipeline "$@"; }
# a pty for the by-hand checks, CI unset
tty_pipe() { script -q /dev/null env -u CI JEB_DEV_PIPELINE_BIN="$T/pipe" JEB_DEV_CLAUDE="$T/claude-pipe" sh "$RUN" pipeline "$@" </dev/null; }

preset
pipe --days 2 --seed 7 > "$T/p.out" 2>&1; rc=$?
eq "pipeline stub: exit 0" 0 "$rc"
grep -q "^PIPE:--phase all --home $H/pipeline .*--days 2 --seed 7 .*--model stub" "$T/pipe.log" && ok "pipeline stub: driver runs every phase in the probe home" || bad "pipeline stub: driver runs every phase in the probe home ($(cat "$T/pipe.log" 2>/dev/null))"
grep -q "JEB_STORE_PATH=$H/pipeline/store.json" "$T/pipe.log" && ok "pipeline stub: a store inside the probe home" || bad "pipeline stub: a store inside the probe home"
[ ! -e "$T/claude-pipe-called" ] && ok "pipeline stub: claude never runs" || bad "pipeline stub: claude never runs"

for home in "$REAL" "$H" "$HOME" ""; do
  preset
  ( JEB_DEV_PIPELINE_HOME=$home; export JEB_DEV_PIPELINE_HOME; pipe ) > "$T/p.out" 2>&1; rc=$?
  [ $rc -ne 0 ] && [ ! -e "$T/pipe.log" ] && ok "pipeline refuses probe home '$home'" || bad "pipeline refuses probe home '$home' (rc $rc)"
done

preset
pipe --model real > "$T/p.out" 2>&1 </dev/null; rc=$?
[ $rc -ne 0 ] && [ ! -e "$T/claude-pipe-called" ] && [ ! -e "$T/pipe.log" ] && ok "G1 real refused without a terminal" || bad "G1 real refused without a terminal (rc $rc)"
grep -q "by hand" "$T/p.out" && ok "G1 says it runs by hand only" || bad "G1 says it runs by hand only"

preset
script -q /dev/null env CI=1 JEB_DEV_PIPELINE_BIN="$T/pipe" JEB_DEV_CLAUDE="$T/claude-pipe" sh "$RUN" pipeline --model real </dev/null > "$T/p.out" 2>&1
[ ! -e "$T/claude-pipe-called" ] && [ ! -e "$T/pipe.log" ] && ok "G1 real refused under CI" || bad "G1 real refused under CI"

preset
printf '{"storyTaken":{"day":"%s","ids":["11111111","22222222"],"claims":[]}}' "$TODAY" > "$SIM_STORE"
tty_pipe --model real > "$T/p.out" 2>&1
[ ! -e "$T/claude-pipe-called" ] && [ ! -e "$T/pipe.log" ] && ok "G2 real refused with 1 story call left today" || bad "G2 real refused with 1 story call left today"
grep -q "1 of 3 story calls left" "$T/p.out" && ok "G2 says how many calls are left" || bad "G2 says how many calls are left ($(tr -d '\r' < "$T/p.out"))"

preset
printf '{"storyTaken":{"day":"2000-01-01","ids":["11111111","22222222","33333333"],"claims":[]}}' > "$SIM_STORE"
tty_pipe --model real --seed 3 > "$T/p.out" 2>&1
[ -e "$T/claude-pipe-called" ] && ok "real: claude runs with yesterday's calls spent" || bad "real: claude runs with yesterday's calls spent ($(tr -d '\r' < "$T/p.out"))"
args=$(cat "$T/claude-pipe.args" 2>/dev/null)
case "$args" in *"ARG:-p"*"ARG:--model"*"ARG:haiku"*"ARG:--output-format"*"ARG:json"*) ok "G3 claude -p --model haiku --output-format json";; *) bad "G3 claude -p --model haiku --output-format json"; echo "$args";; esac
eq "G0 settings turn off every other Jeb" 'ARG:{"enabledPlugins":{"jeb@jeb":false,"jeb@inline":false,"jeb-dev@inline":false}}' "$(grep '^ARG:{' "$T/claude-pipe.args")"
grep -q "^ARG:$H/pipeline/plugin\$" "$T/claude-pipe.args" && ok "G0 the staged plugin dir" || bad "G0 the staged plugin dir"
eq "G0 claude env" "JEB_HOME=$H/pipeline
JEB_DEV=1
JEB_STORY_HEADLESS=1" "$(cat "$T/claude-pipe.env" 2>/dev/null)"
grep -q '"name": "jeb-sim"' "$H/pipeline/plugin/.claude-plugin/plugin.json" && ok "staging names the plugin jeb-sim (jeb-sim@inline)" || bad "staging names the plugin jeb-sim (jeb-sim@inline)"
! grep -rq "atom({ plugin: 'jeb'," "$H/pipeline/plugin/hooks" && grep -rq "atom({ plugin: 'jeb-sim'," "$H/pipeline/plugin/hooks" && ok "staging gives the atoms to jeb-sim" || bad "staging gives the atoms to jeb-sim"
eq "real: ask phase then take phase, on the jeb-sim@inline store, story hours cover now" "PIPE:--phase ask --home $H/pipeline --seed 3 --model real JEB_STORE_PATH=$SIM_STORE JEB_STORY_HOURS=0-24
PIPE:--phase take --home $H/pipeline --seed 3 --model real JEB_STORE_PATH=$SIM_STORE JEB_STORY_HOURS=0-24" "$(cat "$T/pipe.log" 2>/dev/null)"
grep -q "total_cost_usd 0.0123" "$T/p.out" && ok "G4 prints the session cost claude reported" || bad "G4 prints the session cost claude reported"

# ---- trace: an ask the app wrote that no mod has seen ----
preset
mkdir -p "$H"
printf '{"v":1,"id":"a0123456789ab","slot":"am","at":1,"ttl":900}' > "$H/story-ask.json"
printf '[JebDesktop 1] story: ask am written\n[JebDesktop 1] other line\n' > "$H/run.log"
echo '{"farm":{}}' > "$STORE"
sh "$RUN" trace > "$T/t.out" 2>&1; rc=$?
eq "trace: exit 0" 0 "$rc"
grep -q "story: ask am written" "$T/t.out" && ! grep -q "other line" "$T/t.out" && ok "trace: shows the app's story log lines only" || bad "trace: shows the app's story log lines only"
grep -q "ask written, no mod seen: a0123456789ab" "$T/t.out" && ok "P6 trace flags an ask no mod has seen" || bad "P6 trace flags an ask no mod has seen ($(cat "$T/t.out"))"
echo '{"devStoryTrace":{"v":1,"events":[{"t":2,"ev":"seen","ask":"a0123456789ab","slot":"am"}]}}' > "$STORE"
sh "$RUN" trace > "$T/t.out" 2>&1
! grep -q "no mod seen" "$T/t.out" && grep -q '"seen"' "$T/t.out" && ok "trace: an ask the mod saw is not flagged, its events shown" || bad "trace: an ask the mod saw is not flagged, its events shown"

# ---- sim: play, then compare with the saved baseline (a stub jebsim; nothing is built) ----
cat > "$T/jebsim-stub" <<STUB
#!/bin/sh
echo "\$*" >> "$T/sim.log"
cmd=\$1; shift
if [ "\$cmd" = play ]; then
  [ -e "$T/play-fail" ] && exit 1
  [ -e "$T/play-header" ] && { cat "$T/play-header"; exit 0; }
  days= seed= creative=off
  while [ \$# -gt 0 ]; do
    case "\$1" in --days) days=\$2; shift;; --seed) seed=\$2; shift;; --creative) creative=on;; esac
    shift
  done
  echo "play days=\$days seed=\$seed creative=\$creative start=2026-12-14 zone=\${STUB_ZONE:-America/New_York} hours=8-17"
  cat "$T/sim-body"
  exit 0
fi
[ -e "$T/compare-fail" ] && { echo "jebsim: bad input" >&2; exit 2; }
if cmp -s "\$1" "\$2"; then echo "no change"; exit 0; fi
echo "SUMMARY: first change on day 1"
exit 1
STUB
chmod +x "$T/jebsim-stub"
SIM=$H/sim
BASE=$SIM/baseline-days7-seed1-creative-off-America_New_York.txt
HEAD1="play days=7 seed=1 creative=off start=2026-12-14 zone=America/New_York hours=8-17"
sreset() { reset; rm -f "$T/sim.log" "$T/play-fail" "$T/play-header" "$T/compare-fail"; echo "day 1: one" > "$T/sim-body"; }
sim() { JEB_DEV_SIM_BIN=$T/jebsim-stub sh "$RUN" sim "$@" > "$T/sim.out" 2>&1; }
said() { grep -q -- "$1" "$T/sim.out"; }
simfiles() { ls -A "$SIM" 2>/dev/null | tr '\n' ' '; }

sreset
sim; rc=$?
eq "sim first run: exit 0" 0 "$rc"
eq "sim first run: the run is saved as the baseline" "$HEAD1
day 1: one" "$(cat "$BASE" 2>/dev/null)"
said "now the baseline" && said "next run compares" && ok "sim first run: says so" || bad "sim first run: says so ($(cat "$T/sim.out"))"
eq "sim first run: defaults are 7 days, seed 1" "play --days 7 --seed 1" "$(head -n 1 "$T/sim.log" 2>/dev/null)"
eq "sim: only the baseline is left in the sim folder" "$(basename "$BASE") " "$(simfiles)"
sim; rc=$?
eq "sim identical run: exit 0" 0 "$rc"
said "^no change" && ! said -- "--save" && ok "sim identical run: no change, no accept hint" || bad "sim identical run: no change, no accept hint ($(cat "$T/sim.out"))"

echo "day 1: two" > "$T/sim-body"
sim; rc=$?
eq "sim changed run: exit 0" 0 "$rc"
said "SUMMARY: first change on day 1" && ok "sim changed run: the summary is shown" || bad "sim changed run: the summary is shown"
eq "sim changed run: the accept hint ends the output" "to accept these changes: dev/run sim --save" "$(tail -n 1 "$T/sim.out")"
! said "^-day 1: one" && ok "sim changed run: no line diff without --full" || bad "sim changed run: no line diff without --full"
grep -q "day 1: one" "$BASE" && ok "sim changed run: the baseline is untouched" || bad "sim changed run: the baseline is untouched"
sim --full; rc=$?
eq "sim --full: exit 0" 0 "$rc"
said "^-day 1: one" && said "^+day 1: two" && ok "sim --full: the line diff" || bad "sim --full: the line diff ($(cat "$T/sim.out"))"
grep -q "day 1: one" "$BASE" && ok "sim --full: the baseline is untouched" || bad "sim --full: the baseline is untouched"
sim --save; rc=$?
eq "sim --save: exit 0" 0 "$rc"
said "SUMMARY:" && said "saved" && ok "sim --save: shows the comparison, then says it saved" || bad "sim --save: shows the comparison, then says it saved ($(cat "$T/sim.out"))"
grep -q "day 1: two" "$BASE" && ok "sim --save: the baseline is overwritten" || bad "sim --save: the baseline is overwritten"
eq "sim --save: no temp file left" "$(basename "$BASE") " "$(simfiles)"

sim --days 3 --seed 0 --creative; rc=$?
eq "sim other settings: exit 0" 0 "$rc"
[ -f "$SIM/baseline-days3-seed0-creative-on-America_New_York.txt" ] && ok "sim: days, seed and creative name their own baseline" || bad "sim: days, seed and creative name their own baseline ($(simfiles))"
( STUB_ZONE=America/Argentina/Salta; export STUB_ZONE; sim )
[ -f "$SIM/baseline-days7-seed1-creative-off-America_Argentina_Salta.txt" ] && ok "sim: each zone has its own baseline" || bad "sim: each zone has its own baseline ($(simfiles))"
grep -q "day 1: two" "$BASE" && ok "sim: the other baselines leave the first alone" || bad "sim: the other baselines leave the first alone"
echo "day 1: three" > "$T/sim-body"
sim --days 3 --seed 0 --creative
eq "sim changed run: the hint carries the non-default flags" "to accept these changes: dev/run sim --days 3 --seed 0 --creative --save" "$(tail -n 1 "$T/sim.out")"

sreset
for args in "--days 0" "--days -1" "--days x" "--days 1.5" "--days" "--seed -1" "--seed x" "--seed" "--bogus" "extra"; do
  # shellcheck disable=SC2086
  sim $args; rc=$?
  [ $rc -ne 0 ] && [ ! -e "$H" ] && [ ! -e "$T/sim.log" ] && ok "sim refuses '$args'" || bad "sim refuses '$args' (rc $rc)"
done

sreset
echo "nonsense" > "$T/play-header"
sim; rc=$?
[ $rc -ne 0 ] && said "header" && [ -z "$(simfiles)" ] && ok "sim: an unreadable header is refused, nothing saved" || bad "sim: an unreadable header is refused, nothing saved (rc $rc)"
echo "play days=7 seed=1 creative=off start=2026-12-14 zone=Bad:Zone hours=8-17" > "$T/play-header"
sim; rc=$?
[ $rc -ne 0 ] && [ -z "$(simfiles)" ] && ok "sim: a header giving an unsafe file name is refused" || bad "sim: a header giving an unsafe file name is refused (rc $rc)"

sreset
touch "$T/play-fail"
sim; rc=$?
[ $rc -ne 0 ] && said "play failed" && [ -z "$(simfiles)" ] && ok "sim: a play failure is non-zero and saves nothing" || bad "sim: a play failure is non-zero and saves nothing (rc $rc)"

sreset
sim
touch "$T/compare-fail"
echo "day 1: two" > "$T/sim-body"
sim; rc=$?
eq "sim compare error: exit 2 propagates" 2 "$rc"
said "dev/run sim --save" && ok "sim compare error: says how to replace the baseline" || bad "sim compare error: says how to replace the baseline"
said "jebsim: bad input" && ok "sim compare error: its message is shown" || bad "sim compare error: its message is shown"
grep -q "day 1: one" "$BASE" && [ "$(simfiles)" = "$(basename "$BASE") " ] && ok "sim compare error: nothing saved, no temp file" || bad "sim compare error: nothing saved, no temp file ($(simfiles))"
sim --save; rc=$?
eq "sim compare error with --save: exit 0" 0 "$rc"
grep -q "day 1: two" "$BASE" && ok "sim compare error with --save: the unusable baseline is replaced" || bad "sim compare error with --save: the unusable baseline is replaced"

# the build and its stamp, in a throwaway copy of the repo with a stub builder
F=$T/fake-repo
mkdir -p "$F/dev" "$F/desktop/simtool" "$F/desktop/src/JebSim/Core" "$F/desktop/src/World"
cp "$RUN" "$F/dev/run"
for f in simtool/build.sh simtool/main.swift src/JebSim/build.sh src/JebSim/Core/A.swift src/DevRecord.swift src/DevTrace.swift src/World/StoryReplyParse.swift; do
  echo "// $f" > "$F/desktop/$f"
done
cat > "$T/sim-builder" <<STUB
#!/bin/sh
echo "OUT=\$JEB_OUT BUILD=\$JEB_SIM_BUILD" >> "$T/build.log"
echo "COMPILER NOISE"
[ -e "$T/build-fail" ] && exit 1
cp "$T/jebsim-stub" "\$JEB_OUT"
STUB
fsim() { JEB_DEV_SIM_BUILD="sh '$T/sim-builder'" sh "$F/dev/run" sim "$@" > "$T/sim.out" 2>&1; }
builds() { cat "$T/build.log" 2>/dev/null | wc -l | tr -d ' '; }

sreset; rm -f "$T/build.log" "$T/build-fail"
fsim; rc=$?
eq "sim build: exit 0" 0 "$rc"
eq "sim build: binary and build folder inside the sim folder" "OUT=$SIM/jebsim BUILD=$SIM/build" "$(cat "$T/build.log" 2>/dev/null)"
[ -s "$SIM/build.stamp" ] && ok "sim build: stamp written" || bad "sim build: stamp written"
! said "COMPILER NOISE" && ok "sim build: output hidden on success" || bad "sim build: output hidden on success"
fsim
eq "sim build: skipped when the stamp is current" 1 "$(builds)"
n=1
for f in simtool/build.sh simtool/main.swift src/JebSim/build.sh src/JebSim/Core/A.swift src/DevRecord.swift src/DevTrace.swift src/World/StoryReplyParse.swift; do
  echo "// changed" >> "$F/desktop/$f"
  fsim
  n=$((n + 1))
  eq "sim build: rerun when $f changes" "$n" "$(builds)"
done
rm -f "$SIM/jebsim"
fsim
eq "sim build: rerun when the binary is missing" $((n + 1)) "$(builds)"
echo "// broken" >> "$F/desktop/src/DevTrace.swift"
touch "$T/build-fail"
: > "$T/sim.log"
fsim; rc=$?
[ $rc -ne 0 ] && said "COMPILER NOISE" && ok "sim failed build: non-zero, output shown" || bad "sim failed build: non-zero, output shown (rc $rc)"
[ ! -s "$T/sim.log" ] && ok "sim failed build: the old binary neither plays nor compares" || bad "sim failed build: the old binary neither plays nor compares"
[ ! -e "$SIM/build.stamp" ] && ok "sim failed build: no stamp" || bad "sim failed build: no stamp"

[ ! -e "$T/jebctl.log" ] && [ ! -e "$T/launch.env" ] && [ ! -e "$T/launchctl-called" ] && ok "sim: no jebctl, launchctl or app launch" || bad "sim: no jebctl, launchctl or app launch"
sh "$F/dev/run" stop --purge >/dev/null 2>&1
[ ! -e "$SIM" ] && ok "stop --purge: the sim folder goes too" || bad "stop --purge: the sim folder goes too"

[ ! -e "$T/launchctl-called" ] && ok "launchctl was never called" || bad "launchctl was never called"
if [ $FAILS -eq 0 ]; then echo "dev-run: all passed"; else echo "dev-run: $FAILS failed"; exit 1; fi
