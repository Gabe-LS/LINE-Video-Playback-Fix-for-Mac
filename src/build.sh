#!/bin/sh
# Builds "LINE Video Playback Fix" and "Video Player for LINE.app" into the given output folder
# (default: ./build). Requires Xcode or the Command Line Tools.
set -eu
SRC="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$SRC/build}"
MC="${TMPDIR:-/tmp}/line-video-playback-fix-modulecache"
APP="$OUT/Video Player for LINE.app"
mkdir -p "$OUT" "$APP/Contents/MacOS"
FLAGS="-O -swift-version 5 -module-cache-path $MC"

# The launcher is a plain executable; its Info.plist is embedded so it has a
# bundle id (io.github.gabe-ls.line-video-playback-fix) that permissions can be reset by.
swiftc $FLAGS "$SRC/Shared.swift" "$SRC/Watcher/main.swift" -o "$OUT/LINE Video Playback Fix" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$SRC/Watcher/Info.plist"
swiftc $FLAGS "$SRC/Shared.swift" "$SRC/Player/main.swift" -o "$APP/Contents/MacOS/Video Player for LINE"
cp "$SRC/Player/Info.plist" "$APP/Contents/Info.plist"

codesign --force --sign - --identifier io.github.gabe-ls.line-video-playback-fix "$OUT/LINE Video Playback Fix"
codesign --force --sign - "$APP"
rm -rf "$MC"                                     # don't leave the compiler cache behind
echo "built: $OUT/LINE Video Playback Fix and $APP"
