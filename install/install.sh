#!/bin/sh
# Builds and installs Video Player for LINE + LINE Video Playback Fix, then starts the launcher.
# Re-running it updates an existing installation. Requires Xcode or the
# Command Line Tools (swiftc).
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
APP="$HOME/Library/Application Support/line-player"
AGENT="$HOME/Library/LaunchAgents/local.line-player.plist"

mkdir -p "$APP/src/Watcher" "$APP/src/Player" "$HOME/Library/Caches/line-player" "$HOME/Library/LaunchAgents"
cp "$ROOT/src/Shared.swift" "$ROOT/src/build.sh" "$APP/src/"
cp "$ROOT/src/Watcher/main.swift" "$ROOT/src/Watcher/Info.plist" "$APP/src/Watcher/"
cp "$ROOT/src/Player/main.swift" "$ROOT/src/Player/Info.plist" "$APP/src/Player/"
cp "$HERE/uninstall.sh" "$APP/" && chmod +x "$APP/uninstall.sh"

sh "$APP/src/build.sh" "$APP"

# Remove the programs under their previous names ("LINE Player Launcher",
# "LINE Player.app"), from before the rename.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ -d "$APP/LINE Player.app" ]; then
  "$LSREGISTER" -u "$APP/LINE Player.app" 2>/dev/null || true
  rm -rf "$APP/LINE Player.app"
fi
rm -f "$APP/LINE Player Launcher"

# The plist template uses __HOME__ for the home folder; fill in this user's.
sed "s|__HOME__|$HOME|g" "$HERE/local.line-player.plist" > "$AGENT"
DOMAIN="gui/$(id -u)"
launchctl bootout "$DOMAIN/local.line-player" 2>/dev/null || true
# launchd needs a moment to finish removing the old service; registering it
# again too early fails with "Bootstrap failed: 5: Input/output error".
i=0
while launchctl print "$DOMAIN/local.line-player" >/dev/null 2>&1 && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
for attempt in 1 2 3 4 5; do
  if launchctl bootstrap "$DOMAIN" "$AGENT" 2>/dev/null; then
    echo "Installed. LINE Video Playback Fix starts with LINE; log: ~/Library/Logs/line_player.log"
    exit 0
  fi
  sleep 1
done
echo "Could not start the launcher; run: launchctl bootstrap $DOMAIN \"$AGENT\"" >&2
exit 1
