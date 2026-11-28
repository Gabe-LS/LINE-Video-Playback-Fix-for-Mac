#!/bin/sh
# Builds and installs LINE Video Playback Fix (background part) and
# Video Player for LINE, then starts the background part. Re-running it updates
# an existing installation. Requires Xcode (swiftc).
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
NAME="LINE Video Playback Fix"
ID="io.github.gabe-ls.line-video-playback-fix"
APP="$HOME/Library/Application Support/$NAME"
AGENT="$HOME/Library/LaunchAgents/$ID.plist"

mkdir -p "$APP/src/Watcher" "$APP/src/Player" "$HOME/Library/Caches/$NAME" \
         "$HOME/Library/Logs/$NAME" "$HOME/Library/LaunchAgents"
cp "$ROOT/src/Shared.swift" "$ROOT/src/build.sh" "$APP/src/"
cp "$ROOT/src/Watcher/main.swift" "$ROOT/src/Watcher/Info.plist" "$APP/src/Watcher/"
cp "$ROOT/src/Player/main.swift" "$ROOT/src/Player/Info.plist" "$APP/src/Player/"
cp "$HERE/uninstall.sh" "$APP/" && chmod +x "$APP/uninstall.sh"

sh "$APP/src/build.sh" "$APP"

# The plist template uses __HOME__ for the home folder; fill in this user's.
sed "s|__HOME__|$HOME|g" "$HERE/$ID.plist" > "$AGENT"
DOMAIN="gui/$(id -u)"
launchctl bootout "$DOMAIN/$ID" 2>/dev/null || true
# launchd needs a moment to finish removing the old service; registering it
# again too early fails with "Bootstrap failed: 5: Input/output error".
i=0
while launchctl print "$DOMAIN/$ID" >/dev/null 2>&1 && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
for attempt in 1 2 3 4 5; do
  if launchctl bootstrap "$DOMAIN" "$AGENT" 2>/dev/null; then
    echo "Installed. $NAME starts with LINE; log: ~/Library/Logs/$NAME/watcher.log"
    exit 0
  fi
  sleep 1
done
echo "Could not start $NAME; run: launchctl bootstrap $DOMAIN \"$AGENT\"" >&2
exit 1
