#!/bin/sh
# Builds JebDesktop (Core Animation; no SpriteKit, no JavaScript, so no JIT
# entitlement). The art is read from the mod's pixel-art.ts as text at run time, so
# nothing is exported or executed here. A running instance sees the new binary and
# hands over to it. JEB_OUT names another output (e.g. JebDesktop.dev, for checks that
# must not hand the live desktop over to a build under review). JEB_UNIVERSAL=1 builds arm64 and
# x86_64 (macOS 15) and joins them with lipo; the release ships that binary. JebSim/ is a separate module (Foundation
# only, built by JebSim/build.sh into .build/jebsim) that the app imports and links as a static library.
# JEB_DEV_BUILD=1 (dev/run only) adds -D JEB_DEV_BUILD to the native build, which compiles in the dev-only code
# (DevRecord.swift, DevTimeSkip.swift, DevCanonLog.swift, DevTrace.swift, StoryInspector.swift, SimComparePanel.swift, the time-skip menu). Without it those files compile to nothing, and the
# release gate dev/release/devscan.sh checks the shipped binary for them. It is refused with JEB_UNIVERSAL: a
# release binary is never a dev build.
set -e
if [ -n "$JEB_DEV_BUILD" ] && [ -n "$JEB_UNIVERSAL" ]; then
  echo "build.sh: JEB_DEV_BUILD=1 cannot be combined with JEB_UNIVERSAL (a release binary is never a dev build)" >&2
  exit 1
fi
cd "$(dirname "$0")"
OUT="${JEB_OUT:-JebDesktop}"
APP="main.swift Store.swift StoryDirector.swift Live.swift Story.swift StoryStateFile.swift FarmScene.swift Valley.swift Strip.swift Homestead.swift Camp.swift Road.swift Cast.swift Broadcast.swift Art.swift KitPaint.swift PixelArt.swift StatusMenu.swift UpdateStatus.swift AgentHeal.swift JebLines.swift BannerArt.swift Banner.swift UpdateNotifier.swift IconExport.swift EmojiExport.swift Heartbeat.swift Probe.swift Bench.swift Defaults.swift ConnectorWire.swift Sanitize.swift ConnectorHost.swift JobQueue.swift JobConditions.swift MigrationGate.swift Scope.swift ScopeFile.swift SlackDir.swift SlackHarvest.swift SlackWhitelist.swift SlackSample.swift SlackPickerModel.swift PixelControls.swift SlackPicker.swift SlackConsent.swift SlackWhitelistController.swift DevMark.swift Handoff.swift StoreDelivery.swift FarmCalendar.swift HolidayNow.swift AppConfig.swift DevRecord.swift DevTimeSkip.swift DevCanonLog.swift DevTrace.swift StoryInspector.swift SimComparePanel.swift"
WORLD="World/WorldStore.swift World/WorldSchema.swift World/WorldImport.swift World/WorldBackup.swift World/StoryStore.swift World/StorySignals.swift World/WorldCanon.swift World/StoryAsk.swift World/StoryReplyParse.swift World/StoryReply.swift World/World.swift"
FILES="$APP $WORLD"
sh JebSim/build.sh
SIM=".build/jebsim"
FW="-framework AppKit -framework QuartzCore -framework Metal"
if [ -n "$JEB_UNIVERSAL" ]; then
  for a in arm64 x86_64; do
    swiftc -O $FILES -I "$SIM/$a" -L "$SIM/$a" -lJebSim -target "$a-apple-macos15" -o "$OUT.$a.tmp" $FW -lsqlite3
  done
  lipo -create "$OUT.arm64.tmp" "$OUT.x86_64.tmp" -output "$OUT.tmp"
  rm -f "$OUT.arm64.tmp" "$OUT.x86_64.tmp"
else
  # JEB_DEBUG=1 (dev/run only) builds unoptimized: about 3x faster to compile, slower to run
  OPT=-O; [ -n "$JEB_DEBUG" ] && OPT=-Onone
  DEVFLAG=; [ -n "$JEB_DEV_BUILD" ] && DEVFLAG="-D JEB_DEV_BUILD"
  swiftc $OPT $DEVFLAG $FILES -I "$SIM/native" -L "$SIM/native" -lJebSim -o "$OUT.tmp" $FW -lsqlite3
fi
mv -f "$OUT.tmp" "$OUT" # one rename, so a watcher never sees half a binary
