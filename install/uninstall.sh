#!/bin/sh
# Removes LINE Video Playback Fix and Video Player for LINE completely: programs,
# LaunchAgent, settings, macOS permissions, app registration, caches, saved
# state, logs and crash reports.
#
# Safety: everything below targets only this tool. Processes are matched by
# their exact executable path (never by a text search), files by exact paths or
# by this tool's unique names ("LINE Video Playback Fix",
# "io.github.gabe-ls.line-video-playback-fix*"). LINE itself is not modified;
# the only thing done to LINE is killing its player helper if, and only if, it
# is frozen. Only this tool freezes it, and a frozen helper must be killed, not
# resumed (resuming it can crash it).
set -u

if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ] || [ "$HOME" = "/" ]; then
  echo "HOME is not set to a valid home folder; nothing removed." >&2
  exit 1
fi
U=$(id -u)
NAME="LINE Video Playback Fix"
ID="io.github.gabe-ls.line-video-playback-fix"
APP="$HOME/Library/Application Support/$NAME"
LAUNCHER="$APP/$NAME"
PLAYER_APP="$APP/Video Player for LINE.app"
PLAYER="$PLAYER_APP/Contents/MacOS/Video Player for LINE"
LINE_HELPER="/Applications/LINE.app/Contents/XPCServices/LINE.MediaService.xpc/Contents/MacOS/LINE.MediaService"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# kill_exact <executable path> [stopped-only]: SIGKILL processes whose
# executable is exactly that path (optionally only those that are frozen).
kill_exact() {
  ps -axo pid=,stat=,comm= | while read -r pid stat comm; do
    [ "$comm" = "$1" ] || continue
    if [ "${2:-}" = "stopped-only" ]; then
      case "$stat" in T*) ;; *) continue ;; esac
    fi
    kill -KILL "$pid" 2>/dev/null
  done
}

# Stop everything that is running.
launchctl bootout "gui/$U/$ID" 2>/dev/null
kill_exact "$LAUNCHER"
kill_exact "$PLAYER"
kill_exact "$LINE_HELPER" stopped-only

# macOS registrations: app database entry, granted permissions, settings.
[ -d "$PLAYER_APP" ] && "$LSREGISTER" -u "$PLAYER_APP" 2>/dev/null
for id in "$ID" "$ID.player"; do
  tccutil reset All "$id" >/dev/null 2>&1
  defaults delete "$id" >/dev/null 2>&1
  rm -rf "$HOME/Library/Preferences/$id.plist" \
         "$HOME/Library/Caches/$id" \
         "$HOME/Library/HTTPStorages/$id" \
         "$HOME/Library/Saved Application State/$id.savedState"
done

# Files.
rm -f  "$HOME/Library/LaunchAgents/$ID.plist"
rm -rf "$APP" "$HOME/Library/Caches/$NAME" "$HOME/Library/Logs/$NAME"
rm -f  "$HOME/Library/Logs/DiagnosticReports/$NAME-"* \
       "$HOME/Library/Logs/DiagnosticReports/Video Player for LINE-"*
TMP_USER="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)"
[ -n "$TMP_USER" ] && rm -rf "${TMP_USER%/}/line-video-playback-fix-modulecache"
[ -n "${TMPDIR:-}" ] && rm -rf "${TMPDIR%/}/line-video-playback-fix-modulecache"

echo "$NAME removed. LINE will use its own player again."
