#!/bin/sh
# Removes Video Player for LINE and LINE Video Playback Fix completely: programs, LaunchAgent,
# settings, macOS permissions, app registration, caches, saved state, logs and
# crash reports.
#
# Safety: everything below targets only this tool. Processes are matched by
# their exact executable path (never by a text search), files by exact paths or
# by this tool's unique names (line-player, line_player, local.line-player.*).
# LINE itself is not modified; the only thing done to LINE is killing its
# player helper if, and only if, it is frozen. Only this tool freezes it, and a
# frozen helper must be killed, not resumed (resuming it can crash it).
set -u

if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ] || [ "$HOME" = "/" ]; then
  echo "HOME is not set to a valid home folder; nothing removed." >&2
  exit 1
fi
U=$(id -u)
APP="$HOME/Library/Application Support/line-player"
LAUNCHER="$APP/LINE Video Playback Fix"
PLAYER="$APP/Video Player for LINE.app/Contents/MacOS/Video Player for LINE"
# Names used before the programs were renamed (cleaned up too).
OLD_LAUNCHER="$APP/LINE Player Launcher"
OLD_PLAYER_APP="$APP/LINE Player.app"
OLD_PLAYER="$OLD_PLAYER_APP/Contents/MacOS/LINEPlayer"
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
launchctl bootout "gui/$U/local.line-player" 2>/dev/null
kill_exact "$LAUNCHER"
kill_exact "$PLAYER"
kill_exact "$OLD_LAUNCHER"
kill_exact "$OLD_PLAYER"
kill_exact "$LINE_HELPER" stopped-only

# macOS registrations: app database entry, granted permissions, settings.
for app in "$APP/Video Player for LINE.app" "$OLD_PLAYER_APP"; do
  [ -d "$app" ] && "$LSREGISTER" -u "$app" 2>/dev/null
done
for id in local.line-player.launcher local.line-player.viewer; do
  tccutil reset All "$id" >/dev/null 2>&1
  defaults delete "$id" >/dev/null 2>&1
  rm -rf "$HOME/Library/Preferences/$id.plist" \
         "$HOME/Library/Caches/$id" \
         "$HOME/Library/HTTPStorages/$id" \
         "$HOME/Library/Saved Application State/$id.savedState"
done

# Files.
rm -f  "$HOME/Library/LaunchAgents/local.line-player.plist"
rm -rf "$APP" "$HOME/Library/Caches/line-player"
rm -f  "$HOME/Library/Logs/line_player.log" "$HOME/Library/Logs/line_player.log.old" \
       "$HOME/Library/Logs/line_player.err.log"
rm -f  "$HOME/Library/Logs/DiagnosticReports/LINE Video Playback Fix-"* \
       "$HOME/Library/Logs/DiagnosticReports/Video Player for LINE-"* \
       "$HOME/Library/Logs/DiagnosticReports/LINE Player Launcher-"* \
       "$HOME/Library/Logs/DiagnosticReports/LINEPlayer-"*
TMP_USER="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)"
[ -n "$TMP_USER" ] && rm -rf "${TMP_USER%/}/line-player-modulecache"
[ -n "${TMPDIR:-}" ] && rm -rf "${TMPDIR%/}/line-player-modulecache"

echo "LINE Video Playback Fix removed. LINE will use its own player again."
