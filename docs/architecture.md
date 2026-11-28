# Architecture

Two programs, both Swift, built by `src/build.sh`:

| Program | Source | Role |
|---|---|---|
| **LINE Video Playback Fix** | `src/Watcher/main.swift` + `src/Shared.swift` (+ `src/Watcher/Info.plist` embedded as `__TEXT,__info_plist`, bundle id `io.github.gabe-ls.line-video-playback-fix`) | Runs while LINE runs. Detects video selections in LINE, keeps LINE's own player silent, starts Video Player for LINE. |
| **Video Player for LINE.app** | `src/Player/main.swift` + `src/Shared.swift` + `src/Player/Info.plist` | Plays one video, then exits. A fresh instance is launched per video. |

`Shared.swift` holds `fileSize`, `mp4ExpectedSize` (end of the `mdat` box,
the final size of a file still downloading) and `mp4Complete`.

## LINE internals relied on

If LINE changes any of these, the launcher stops finding videos and LINE just
uses its own player.

| What | Value |
|---|---|
| LINE executable | `/Applications/LINE.app/Contents/MacOS/LINE` |
| Player helper | `…/XPCServices/LINE.MediaService.xpc/Contents/MacOS/LINE.MediaService` |
| Seek-bar helper | `…/XPCServices/LINE.SeekPreviewService.xpc/Contents/MacOS/LINE.SeekPreviewService` |
| Video cache (decrypted MP4s, `moov` first) | `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac/Real/Library/Data/Caches/lmv/` |
| Selection log line (main app) | `activating connection: … name=LINE.SeekPreviewService` |
| Helper request log line | `[ServiceProtocol] create requested` (process `LINE.MediaService`) |
| Startup marker (for launchd) | socket `qtsingleapp-LINE-*` created in `~/Library/Containers/jp.naver.line.mac/Data/tmp` |
| Helper respawn throttle | launchd `minimum runtime = 10` s |

## Launcher

### Lifecycle

- **Start.** launchd starts it (LaunchAgent `io.github.gabe-ls.line-video-playback-fix`) when
  LINE's temp folder changes, which happens when LINE launches, and at
  login. `KeepAlive` is `{SuccessfulExit: false}`, so launchd restarts it
  only after a crash.
- **Waiting for LINE.** It waits up to `STARTUP_GRACE` = 30 s for LINE,
  checking every 1 s, otherwise exits 0.
- **While LINE runs:** it warms access to the cache folder, records which
  files the seek-bar helper already holds (`knownSeekFiles`), then runs
  `/usr/bin/log stream --style ndjson` with this predicate:
  ```
  (process == "LINE" AND eventMessage CONTAINS "activating connection"
   AND eventMessage CONTAINS "name=LINE.SeekPreviewService")
  OR (process == "LINE.MediaService" AND eventMessage CONTAINS "create requested")
  ```
  It checks every `LINE_POLL` = 2 s that LINE still runs, and restarts the
  log stream if it ends.
- **When LINE quits:** it kills any frozen helper, closes the player,
  deletes its hard links and exits 0.
- **SIGTERM/SIGINT/SIGHUP:** the same cleanup, then exit. Signals are
  handled by `DispatchSource` on the main queue; the main loop runs on its
  own thread.

### Selection handling (`onSelect`)

Triggered by the SeekPreviewService log line, de-duplicated within 100 ms.
Each selection gets a session number; a newer selection aborts older loops.

1. `state.selecting = true`. Take a snapshot of the seek-bar helper's open
   cache files. Its PID is cached and re-validated with `proc_pidpath`.
2. **SIGSTOP every `LINE.MediaService`** right away. A frozen helper is
   never resumed.
3. Snapshot the cache folder. Log a warning if all this took more than 50 ms.
4. Loop, checking every `FD_POLL` = 5 ms, for up to `ARM_WINDOW` = 8 s:
   - **The seek-bar helper opened a file** (new since the snapshot, or closed
     and reopened) → play it as cached.
   - **The seek-bar helper holds a file not in `knownSeekFiles`** (it opened
     it before the snapshot) → play it as cached.
   - **It still holds only the earlier file, unchanged, after
     `SAME_VIDEO_AFTER` = 0.3 s** → "same video again": play it, but keep
     scanning in case a new download shows up.
   - **A new file appears in the cache folder** (checked about every 25 ms)
     → download path.
5. **Nothing found** → log it, kill the frozen helpers (they can't be
   resumed safely) and leave the selection to LINE.

**Cached path (`playCached`):** play via Video Player for LINE (streamed if the file
is somehow still incomplete), set `killUntil = now + LATE_HELPER_KILL`
(15 s), and SIGKILL all player helpers.

**Download path (`playDownload`):** set `downloading = true`; the helpers
stay frozen. Video Player for LINE streams the growing file. Once the file reaches its
final size, after `MAX_FREEZE` = 60 s, or when a new selection arrives, the
helpers are killed (with `killUntil` set) and `downloading` is cleared.

**`create requested` events** come from a helper that starts after the
selection (launchd delays respawns):
- During a selection or download, it's frozen.
- Otherwise, if within `killUntil`, it's killed.
- Otherwise it's left alone.

### Starting the player (`Viewer.play`)

- **Hard link.** Hard-link the cache file to
  `~/Library/Caches/LINE Video Playback Fix/v<N>.mp4`, which is on the same volume. The
  link grows with the download, and the player never has to read inside
  LINE's container. If linking fails, the cache path is used directly.
- **Launch.** `Video Player for LINE.app/Contents/MacOS/Video Player for LINE <link>
  [--growing] [--replace <previous pid>]`. The player's stderr goes to
  launchd's error log.
- **Fallback close.** If the previous player is still running after 6 s,
  the launcher terminates it. Normally the new player closes it sooner.
- Links from earlier videos are deleted. An open file stays readable after
  its link is unlinked.

### Helper and process utilities (libproc)

- `pids(for:)`: `proc_listallpids` + `proc_pidpath` (about 3 ms for ~1,400
  processes).
- `openCacheFiles(pid)`: `PROC_PIDLISTFDS` + `PROC_PIDFDVNODEPATHINFO`
  (about 0.2 ms).
- `isStopped(pid)`: `PROC_PIDTBSDINFO`, `pbi_status == SSTOP`. The frozen
  state is read from the kernel, so it survives a launcher restart.

## Player

### Startup (optimised for time to first frame)

1. **At process start**, before `NSApplication.run`: build the
   `AVURLAsset` and `AVPlayerItem`, attach them to an `AVPlayer`, and start
   loading the video track's natural size and transform. This overlaps
   AppKit's ~110 ms startup.
2. **`applicationDidFinishLaunching`**: await the video size, then build
   the window:
   - **Size:** fit the video into 80% × 80% of the screen's
     `visibleFrame`, centred.
   - **Style:** `[.titled, .fullSizeContentView]` for the standard rounded
     corners and shadow. The title is hidden, the title bar transparent,
     the traffic-light buttons hidden, and the title-bar container view
     hidden so it can't catch clicks, drags or double-click-to-zoom.
   - The window starts with `alphaValue = 0` and is ordered front
     (invisible).
   - `isRestorable = false`, so no "Saved Application State" is ever
     written.
   - **Content:** a `VideoView` (event handling) containing a layer-hosting
     view with the `AVPlayerLayer`, plus the `OSD` view above it.
3. **Reveal**, when `AVPlayerLayer.isReadyForDisplay` (safety net 5 s):
   alpha 1, make key, `orderFrontRegardless`,
   `NSApp.activate(ignoringOtherApps:)`, play, hide the cursor until the
   mouse moves. With `--replace <pid>`, poll `CGWindowListCopyWindowInfo`
   for its own window every 5 ms and SIGTERM the previous player once the
   window is on screen at alpha 1 (deadline 0.5 s).
4. **Failure:** if the item status is `.failed`, log to stderr and quit.

Activation policy is `.accessory` and `Info.plist` sets `LSUIElement`, so
there's no Dock icon and no menu bar. It still comes to the front because
it's freshly launched (verified: it became the active app over iTerm2).

### Growing files (`--growing`)

- **Custom scheme.** The asset uses the URL scheme `lineplayer:`, which
  routes every read through `GrowingFileLoader` (an
  `AVAssetResourceLoaderDelegate`).
- **Content info.** The content length is the final size from the `mdat`
  header, the type is `public.mpeg-4`, and byte ranges are supported.
- **Serving reads.** Every 40 ms the loader answers pending data requests
  with whatever bytes exist, up to 1 MB per read and 8 MB per pass.
  Requests for bytes that haven't arrived stay pending, so playback waits
  rather than failing.
- **Playback policy.** `automaticallyWaitsToMinimizeStalling = false`, so
  playback starts on the first frames. A 0.25 s timer resumes playback when
  AVFoundation has paused itself for lack of data (`rate == 0`, buffer not
  empty, not at the end, and not paused by the user).

### Volume (0-150 %)

- **Why a tap.** `AVPlayer.volume` stops at 1.0, so volume is applied in an
  `MTAudioProcessingTap` on the audio track (`AVMutableAudioMix`). It
  multiplies float32 samples by `gain` and clips to ±1.
- **Storage.** It's read on the audio thread from a shared `Volume` object.
- **Persistence.** Saved as `volumePercent` in the `io.github.gabe-ls.line-video-playback-fix.player`
  defaults domain.

### On-screen display (`OSD`)

- **Look:** an `NSVisualEffectView` (`.hudWindow`, dark, corner radius
  10), 24 pt above the bottom, centred, at least 180 pt wide. It holds a
  monospaced-digit label and an optional 4 pt progress bar.
- **Timing:** shown immediately, hidden with a 0.3 s fade after 1.5 s.
  Clicks pass through it to the video.
- **When it appears:**
  - **Seek:** `m:ss / m:ss` (`h:mm:ss` past an hour) and the position bar.
    Repeated presses build on the pending seek target.
  - **Volume:** `Volume N%`, bar = N/150.
  - **Play/pause and mouse movement:** the current time and bar. Mouse
    tracking uses `.activeAlways`, so it works when the player isn't
    active.

### Input

| Input | Action |
|---|---|
| Click (single) / Space | play/pause; at the end, restart from 0 |
| ← / → | seek −2 s / +2 s (exact, zero tolerance) |
| ↑ / ↓ | volume +10 / −10 % |
| Esc | quit; the **only** way to close (no menu, so no ⌘Q/⌘W, and q does nothing) |
| mouse move | time OSD |

At the end of a video it pauses on the last frame (`actionAtItemEnd = .pause`).

### Debug mode (`--debug`)

- **Timing marks:** printed to stderr (app launched, video size known,
  first frame ready).
- **Status line every second:** position, rate, stall, window size, volume
  and tap state (float32 format, frames processed).
- **OSD self-test:** a seek at +1 s and a volume change of 0% at +2 s,
  reporting the OSD text, alpha, frame and window number. Used with
  `screencapture -l<window>` to verify the drawing.

## Files at runtime

| Path | Contents |
|---|---|
| `~/Library/Application Support/LINE Video Playback Fix/` | `LINE Video Playback Fix`, `Video Player for LINE.app`, `src/`, `uninstall.sh` |
| `~/Library/LaunchAgents/io.github.gabe-ls.line-video-playback-fix.plist` | LaunchAgent |
| `~/Library/Caches/LINE Video Playback Fix/` | hard link to the video being played |
| `~/Library/Logs/LINE Video Playback Fix/watcher.log` (+ `.old`) | launcher log (rotated at 1 MB) |
| `~/Library/Logs/LINE Video Playback Fix/errors.log` | stderr of the launcher and players |
| defaults `io.github.gabe-ls.line-video-playback-fix.player` | `volumePercent` |
