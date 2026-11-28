# Operations: install, test, troubleshoot

## Install / update / remove

```sh
install/install.sh                                         # build + install, or update in place
~/Library/Application\ Support/LINE\ Video\ Playback\ Fix/uninstall.sh    # remove everything
```

`install.sh` copies `src/` to `~/Library/Application Support/LINE Video Playback Fix/src/`
and builds there. It then writes the LaunchAgent with paths adjusted to
`$HOME` and (re)registers it.

- **Bootstrap race.** If the agent is re-registered immediately after
  `bootout`, launchd can fail with `Bootstrap failed: 5: Input/output
  error`. The script waits for the old service to disappear and retries up
  to 5 times.
- **Player-only change.** To update only the player, just rebuild. The
  launcher starts a fresh player per video, so no restart is needed:
  ```sh
  sh ~/Library/Application\ Support/LINE\ Video\ Playback\ Fix/src/build.sh ~/Library/Application\ Support/LINE\ Video\ Playback\ Fix
  ```
- **Launcher change.** Run `install/install.sh`, or `launchctl bootout` the
  agent, rebuild, then `launchctl bootstrap` it again.

### What `uninstall.sh` removes

| Kind | Items |
|---|---|
| Processes | the launcher and any player (exact executable path); LINE's player helper **only if frozen** (killed, never resumed) |
| launchd | the `io.github.gabe-ls.line-video-playback-fix` agent (`bootout`) and `~/Library/LaunchAgents/io.github.gabe-ls.line-video-playback-fix.plist` |
| Programs | `~/Library/Application Support/LINE Video Playback Fix/` |
| macOS registrations | the LaunchServices entry for `Video Player for LINE.app` (`lsregister -u`); permissions for `io.github.gabe-ls.line-video-playback-fix` and `io.github.gabe-ls.line-video-playback-fix.player` (`tccutil reset All <id>`) |
| Settings | defaults domains `io.github.gabe-ls.line-video-playback-fix` / `io.github.gabe-ls.line-video-playback-fix.player` (saved volume) |
| Caches and state | `~/Library/Caches/LINE Video Playback Fix/`, `~/Library/Caches/<id>`, `~/Library/HTTPStorages/<id>`, `~/Library/Saved Application State/<id>.savedState` |
| Logs | `~/Library/Logs/LINE Video Playback Fix/` (`watcher.log`, `.old`, `errors.log`); crash reports `LINE Video Playback Fix-*` and `Video Player for LINE-*` |
| Build leftovers | `line-video-playback-fix-modulecache` in the user temp folder (the build also removes it itself) |

**Safety:**
- **Processes** are matched by exact executable path, never by a text
  search.
- **Files** are removed only by exact path or by the tool's unique names.
- **Invalid `$HOME`:** if it's unset or invalid, the script aborts without
  removing anything.
- **LINE** is not modified.

Verified on 2026-11-28 by uninstalling and scanning for leftovers. Searched:
- `~/Library`
- the defaults domains
- the launchd registration and processes
- the LaunchServices database
- the temp folder

Nothing was found. Not verifiable without admin rights or Full Disk Access:
- the permission database itself (the reset runs and reports no error);
- the "Allow in the Background" list in System Settings, which macOS
  normally updates when the LaunchAgent file is deleted.

### Anything new must be removable

If the tool ever starts creating something new, add it to
`install/uninstall.sh`. That includes files, settings, caches and
permissions.

## Permissions

The binaries are ad-hoc signed, so their code signature changes with every
build. The launcher has a fixed bundle id (`io.github.gabe-ls.line-video-playback-fix`,
embedded Info.plist) so its permissions can be reset by id.
After a rebuild, macOS may ask once whether **LINE Video Playback Fix** may
access data from other apps. It needs that to read LINE's cache folder and
create hard links. If it's denied, the launcher finds no videos and LINE
plays them itself.

## Status checks

```sh
launchctl print gui/$(id -u)/io.github.gabe-ls.line-video-playback-fix | grep -E 'state|pid ='
tail -f ~/Library/Logs/LINE\ Video\ Playback\ Fix/watcher.log
tail ~/Library/Logs/LINE\ Video\ Playback\ Fix/errors.log
ps -axo pid,stat,comm | grep LINE.MediaService     # "T" in STAT = frozen
```

Typical launcher log for one selection:

```
12:24:35.299 video selected in LINE
12:24:35.320 SIGSTOP player helper pid=… (video selected: keep LINE's player still)
12:24:35.33x cached cj1wdTI0…… -> Video Player for LINE (NN ms after selection, seek-bar helper has it open)
12:24:35.33x SIGKILL player helper pid=… (Video Player for LINE took over)
```

The reason in parentheses tells which path identified the video:
- `seek-bar helper opened it` / `has it open`: the fast path.
- `same video again`: the 300 ms fallback.
- `new download … streaming`: a video that is still downloading.

## Testing

### Offline player tests (no LINE needed)

Build the probe once:

```sh
swiftc -O -swift-version 5 tools/winprobe.swift -o tools/winprobe
```

`tools/winprobe <exe> <seconds> <args…>` launches the player and prints when
its window becomes visible (fully opaque, on screen) and its size. Typical
uses:

```sh
P=~/Library/Application\ Support/LINE\ Video\ Playback\ Fix/Video\ Player\ for\ LINE.app/Contents/MacOS/Video\ Player\ for\ LINE
tools/winprobe "$P" 2 some.mp4 --debug               # cached file: expect ~220-290 ms
tools/winprobe "$P" 25 growing.mp4 --growing --debug # while another process appends to growing.mp4
tools/winprobe "$P" 2 b.mp4 --replace <pid-of-a>     # hand-over between two players
```

**Simulating a download:** write the first ~300 KB of a real MP4, then
append the rest in chunks with pauses. A pause of 5 s or more tests stall
recovery: playback must pause, then resume by itself.

**Checking the drawing:** `--debug` prints `window=<number>`; then
`screencapture -x -o -l<number> out.png`. Screenshots contain private video
frames, so delete them right after checking.

### Live tests with LINE

1. **Cached videos:** select several in LINE's viewer in quick succession.
   The log should show fast-path reasons and tens of ms after selection.
2. **The same video again:** expect `same video again` after about 300 ms.
3. **A new video:** expect `new download … streaming`, then `download
   complete`.
4. **LINE's own player must never be seen or heard.**

To force new downloads, clear LINE's video cache (LINE re-downloads on next
open). Quit nothing; just remove the files:

```sh
rm ~/Library/Group\ Containers/VUTU7AKEUR.jp.naver.line.mac/Real/Library/Data/Caches/lmv/*/*
```

### Watching LINE's helpers (diagnostics)

`tools/monitor_helpers.py` logs when LINE's helpers open or close cache files,
and LINE's connection log lines. It's read-only, but **stop the launcher
first** (`launchctl bootout gui/$(id -u)/io.github.gabe-ls.line-video-playback-fix`), otherwise it
interferes. Run it in a normal, unsandboxed shell (`log stream` refuses to run in a
sandbox):

```sh
python3 -I tools/monitor_helpers.py /tmp/monitor.log
```

## Troubleshooting

| Symptom | Check / fix |
|---|---|
| LINE's own player plays | Is the launcher running (`launchctl print …`)? Was the access prompt denied? Does the log show `video selected` for the click? If not, LINE's log line may have changed. |
| LINE's viewer stuck on a loading wheel | A helper was resumed, or crashed. Kill it: `pkill -KILL -f XPCServices/LINE.MediaService`; LINE starts a new one on the next play. Never `kill -CONT` it. |
| Nothing at all after selecting | The log says `no video found for this selection`, so LINE's internals may have changed. Run the monitor to see what the helpers do now. |
| Switching videos is slow | A slow snapshot is logged as `slow: selection snapshot took …`. A long gap between `video selected` and the result points to identification; check with the monitor. |
| Launcher won't start after an update | `Bootstrap failed: 5` means it was re-registered too fast; re-run `install/install.sh`. |
| Player window doesn't come to the front | It relies on being a freshly launched app; check that nothing else is grabbing focus. |
