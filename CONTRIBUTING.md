# Contributing

How to build Jeb from a clone and change it.

## Setting up

You need everything from [Requirements](docs/install-and-updates.md#requirements), including the developer tools. Work from a clone of `main`:

    git clone https://github.com/clevyr/jeb.git ~/jeb-dev
    cd ~/jeb-dev

There is no separate development install: the repo's `./install` and `./uninstall` only work inside a release bundle, and a working tree never follows releases. You build the pieces you are changing, check them with the tools below, and run them on a separate dev farm with `dev/run` (see [Running a development build](#running-a-development-build)). A release (see [Releasing](docs/releasing.md)) is what puts a change on a Mac.

Make your changes on a branch and open a pull request against `main`.

Before changing how the desktop app decides or draws what happens, read [the engine design](docs/design/engine.md) (the simulation, its determinism rules and the Stages) and [the glossary](docs/design/glossary.md) for the terms.

## The desktop app

    cd desktop/src
    JEB_OUT=JebDesktop.dev ./build.sh

Launch `JebDesktop.dev` only through `dev/run`: started by hand, a new copy takes over from the running app. Look at your changes through `jebctl screenshot --fixture NAME` instead, which renders one of the test scenes with your build without touching the running app. Build `jebctl` with `JEB_VERSION=dev desktop/cli/build.sh`, then:

    JEB_SRC=desktop/src JEB_BIN=desktop/src/JebDesktop.dev desktop/cli/jebctl screenshot --fixture NAME --out shots

`JEB_SRC` points it at this clone's fixtures (without it, it reads the installed ones). `--list` shows the scene names, and `--hour H` fixes the hour of day.

To run every gate a release runs (parity, a scripted day) against your build:

    sh desktop/gates/build.sh
    desktop/gates/jebgates all --bin desktop/src/JebDesktop.dev

That takes several minutes. `jebgates` also runs one piece at a time: `parity`, `day [day|kinds|limit|evening|again|night|all]`, `smoke` (every fixture renders) and `start` (twenty seconds headless). The parity check compares each fixture against `desktop/src/fixtures/band-out.txt`, which is the reference output: don't regenerate it.

## Running a development build

`dev/run` runs this working tree's plugin and desktop app on a separate dev farm, with the installed Jeb paused meanwhile. Most of the time one command is all you need:

    dev/run            # shows the dev Jeb and gives the terminal back; run it again after a change

It starts the dev app, or, when one already runs, syncs the plugin and relaunches the app only if the Swift sources changed. The build is skipped when nothing in `desktop/src` changed (a stamp in the dev home), and dev builds are unoptimized for speed (about 13 s instead of 40 s); set `JEB_DEV_OPT=1` for an optimized dev build. It does not open Claude Code: use `dev/run claude` for a dev session (`dev/run claude --surprise` also runs one surprise right away instead of waiting for a 9, 12 or 15 weekday slot, at any hour; the Creative Drops switch and the daily model-call cap still apply). `dev/run stop` stops the dev app and restores the installed Jeb. The pieces, for when you want them separately:

    dev/run start      # pauses updates and quits the installed app, builds, syncs the plugin, launches the dev app
    dev/run claude     # a Claude Code session with the staged dev plugin (extra arguments pass through)
    dev/run sync       # after a change in mod/: copies it to the dev plugin; then run /reload-plugins in the dev session
    dev/run status     # whether the dev app runs, its heartbeat, the dev store, and a warning if the installed Jeb is still paused
    dev/run stop       # stops the dev app and restores the installed Jeb

`dev/run start --alongside` leaves the installed Jeb running and its updates on (two desktops draw at once). `--no-build` skips the app build, and `--dry-run` prints the plan and does nothing. `dev/run stop --purge` also removes the dev state and the dev store file.

`dev/run` builds with `JEB_DEV_BUILD=1`, which compiles in the dev-only code (`-D JEB_DEV_BUILD`, native builds only; `build.sh` refuses it with `JEB_UNIVERSAL`). Releases, `install-sandbox` and the test runners never set it, and `dev/release/devscan.sh` checks the release binary for it.

Until `dev/run stop`, the installed Jeb has its updates paused and its app quit. A login brings the app back, but updates stay paused until `stop`; if you forget, `dev/run status` warns and `dev/run stop` puts it right (it resumes updates only when `dev/run` paused them).

Dev state lives in `~/Library/Application Support/Jeb Dev` (`JEB_DEV_HOME`): the staged `plugin/`, `dev.pid`, `run.log`, and what the app and plugin write there. The dev plugin is named `jeb-dev`, so its store file is `~/.claude/plugins/store/jeb-dev_inline-*.json`, apart from the installed Jeb's `jeb_jeb-*.json`.

To see the real `jebctl install` (the styled progress output, the shell picker for PATH, the check that your shells find `jebctl`, and the reload offer) from this working tree without touching your own install:

    dev/run install-sandbox [--no-build] [--keep] [install args...]

It builds the app, the gate helpers and `jebctl` from the working tree, makes a bundle signed with a throwaway key, unpacks it into a throwaway `HOME` under `$TMPDIR`, and runs that bundle's `jebctl install --no-agents` in your terminal. No LaunchAgents are loaded, and shell config, the `jebctl` link and all state land under the throwaway `HOME`; nothing real is read or written. `--no-build` reuses the last `JebDesktop.dev`, `--keep` leaves the folder in place (it prints the path and a `jebctl doctor` command to poke at it), and other arguments such as `--plain` or `--verbose` pass through to `install`.

To run the story pipeline headless (the app writes an ask, the mod answers it into its `story` ring, the app takes the ring and applies it to canon) and see what each side did:

    dev/run pipeline [--days N] [--seed S] [--scenario NAME] [--model stub|real]
    dev/run trace

`--model stub` (the default) runs the pipeline driver alone, with a fake mod inside it, in a probe home (`$JEB_DEV_HOME/pipeline`, or `JEB_DEV_PIPELINE_HOME`) and a store inside that home. It makes no model call. Scenarios: `good`, `bad-good`, `bad-bad` (a decline), `no-budget` and `silence` (the deadline passes and the slot is planned locally); `--start EPOCH` fixes the sim clock's start.

`--model real` makes real Haiku calls and runs only by hand: it refuses without a terminal or when `CI` is set. It stages the plugin as `jeb-sim@inline`, which is not the same as `plugins/sim`, the connector simulator also called jeb-sim. Its store is `~/.claude/plugins/store/jeb-sim_inline-f18474e5662f.json`, whose cap of 3 story calls a day lasts across runs. The run refuses when fewer than 2 calls are left today. It has the driver write an ask, then runs one `claude -p --model haiku --output-format json` session with every other Jeb plugin turned off (`jeb@jeb`, `jeb@inline`, `jeb-dev@inline`) and `JEB_DEV=1 JEB_STORY_HEADLESS=1`, so the mod answers the ask at session start. The driver then takes the ring. It prints the cost and tokens `claude -p` reported, then the trace. Whether those figures include the plugin's own model call is shown by the trace's `cost` event (the session's cost before and after the ask).

`dev/run trace` shows three sources side by side, for the dev home and the probe home:
- the app's `story` log lines from `run.log`;
- the app's `dev-trace.db` (dev builds with `JEB_DEV=1` only; newest 5000 rows);
- the mod's `devStoryTrace` key from the `jeb-dev@inline` and `jeb-sim@inline` stores (written only with `JEB_DEV=1`; at most 20 events, 8 KiB).

An ask file whose id no mod trace event names is flagged `ask written, no mod seen`.

### Dev tools

A dev build (`dev/run`) adds a Dev submenu to the menu bar item. None of it is in a release binary.

- Skip 1 Hour, Skip 3 Hours, Skip to Next Slot and Skip to Next Morning move the sim clock forward. The total is saved in `$JEB_DEV_HOME/dev/time-skew`, so a restart keeps the sim where it was; the skew only grows, and New world sets it back to 0.
- Story Inspector opens a panel with the clock skew, the outage count, the size of `world.db`, today's slots and asks, the canon and the currents. Plants are hidden unless the Spoilers box is ticked (not saved). It refreshes every 2 seconds.
- What Changed in the Sim plays 7 simulated days in the running build and lists what differs from the saved baseline. Relaunch with `dev/run` after an edit to compare the new code.

To see what an edit does to the simulator without the app:

    dev/run sim              # the first run saves a baseline; later runs show what changed since then
    dev/run sim --save       # accept the current result as the new baseline
    dev/run sim --full       # add the raw line diff

It builds `jebsim` when its sources changed and plays 7 days with seed 1 (`--days`, `--seed` and `--creative` as in `jebsim play` below). Run it once before you edit, so there is a baseline to compare with. Each combination of settings and time zone has its own baseline in `$JEB_DEV_HOME/sim/`, shared with the Dev menu; `dev/run stop --purge` removes them. A difference in generated ids alone is not reported.

To record a session for replay, launch the dev app with `JEB_RECORD=1` in the environment (for example `JEB_RECORD=1 dev/run start`). The recorder writes one JSON object per line to `$JEB_DEV_HOME/dev-record/<stamp>.jsonl`: what the sim was fed (store reads, signals, the minute, local plans, accepted replies and time skips), each with the sim time `t` in milliseconds. The folder is 0700 and each file 0600, and a recording stops at 4 MB. It runs only with `JEB_DEV=1`, never from an app bundle and never on the installed home. Recordings hold local text and stay on your Mac.

`jebsim` runs the story sim from the command line. It is dev only and never shipped:

    sh desktop/simtool/build.sh                          # builds desktop/simtool/jebsim (gitignored); JEB_OUT sets another path
    desktop/simtool/jebsim day <script.json>             # a sim-day script, as the tests run it
    desktop/simtool/jebsim day <recording.jsonl>         # a dev recording replayed on a manual clock
    desktop/simtool/jebsim play --days N --seed S [--creative]   # a synthetic player and the local director
    desktop/simtool/jebsim compare <before> <after>      # two saved play outputs; exit 0 no change, 1 changed, 2 not comparable

Times print in the process's zone (`TZ`). A replay feeds the recorded events to a fresh sim with an empty canon; it does not replay farm ingests, director ticks or asks (plans and replies carry their effects). `play` starts on Monday 2026-12-14 with a fixed world seed; `--seed` drives only the player. A script's audit section needs the app and is not run.

Never start a session with a plain `claude --plugin-dir mod`, and never point `JEB_STORE_PATH` at a real store: a plugin loaded that way is `jeb@inline`, which can be someone's real farm. `dev/run` refuses a dev home or store that is the installed Jeb's.

## The plugin

    claude plugin validate mod
    claude plugin test mod

A few rules the plugin has to keep, and the tests check most of them:

- Hooks only observe. No network, no processes, no file writes and no notifications. `$.model` (the daily Haiku calls) is only used in `hooks/signals.ts`.
- Nothing identifying leaves a session. See [Cost and privacy](README.md#cost-and-privacy).
- A quiet tick makes no `$` calls at all.
- `tests/guard`, `tests/perf`, `tests/lore` and `tests/drops` are locked. Don't edit them; add new tests in a new file instead.

The plugin reloads in sessions started after a change.

## Art

The sprites come from `jebart`, the Swift art tool in `art/` (it needs only the Xcode command line tools):

    art/build.sh && art/jebart build mod/art/out mod/hooks/pixel-art.ts

That rewrites `mod/hooks/pixel-art.ts` and writes previews to `mod/art/out/` (not tracked). Rebuild the logo and the plugin icon with `art/jebart logo mod/hooks/pixel-art.ts docs mod/.claude-plugin/icon.png`. Sprites live in `art/src/*.swift`, and `jebart` has more subcommands (`jebart` with no arguments lists them).

## Tests

Each tool has its own suite, and each runs on its own:

    sh desktop/cli/tests/run.sh     # jebctl
    sh desktop/tests/check.sh       # the golden scenarios across the Swift tools
    sh art/tests/run.sh             # jebart
    sh creative/tests/run.sh        # the creative builder

`check.sh --only <name>` runs one piece; the names are listed at the top of `desktop/tests/check.sh`. The dev tools have their own: `devskip`, `devtrace`, `devrecord`, `inspector`, `pipeline` and `simtool`.

## Commit messages and versions

Write commit subjects as [Conventional Commits](https://www.conventionalcommits.org), because the release reads them to pick the next version and write the release notes:

- `fix: ...` for a bug fix (patch release). `perf:` and `revert:` count the same.
- `feat: ...` for something new (minor release).
- `feat!: ...` (any type with `!`), or a `BREAKING CHANGE: ...` line in the body, for a change that breaks existing installs (major release).
- `docs:`, `test:`, `refactor:`, `chore:` and the rest don't trigger a release on their own.

A scope is fine too, like `fix(desktop): ...` or `feat(mod): ...`. Leave `"version"` in `mod/.claude-plugin/plugin.json` alone; the release sets it.
