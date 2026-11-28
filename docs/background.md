# Technical background: why LINE for Mac plays videos badly

This records what was examined, the evidence, and every approach that was
tried, including the ones that failed and why. Dates are 2026-11-28 unless
noted.

## Environment

| | |
|---|---|
| Mac | MacBook Pro, Apple M4 Max, built-in Liquid Retina XDR (ProMotion, up to 120 Hz) |
| macOS | 26.7.3 (25G342) |
| LINE | 26.6.0, Mac App Store build (`_MASReceipt`), bundle id `jp.naver.line.mac`, team `VUTU7AKEUR` |
| LINE internals | Qt 6.6.3 UI; XPC helpers `LINE.MediaService`, `LINE.SeekPreviewService`, `LINE.VideoPreviewService.0/1`, `LINE.AudioService`, `LINE.FFmpegService`; `LINE.MediaService` links FFmpeg 3.4 (`libavformat.57`) |

## 1. Locating evidence

- LINE writes no log files of its own (its `Logs` folders are empty). The
  evidence comes from the macOS unified log.
- `log show --last 3d --predicate 'process BEGINSWITH "LINE"'` gave about
  68,700 lines. Note: in zsh, plain `log` is a shell builtin, so use
  `/usr/bin/log`. It also refuses to run in sandboxed shells.
- Error and fault level messages from the media helpers:
  - **225 × `[VTH264] frame drop status=-12909`** in `LINE.MediaService`.
    `-12909` is `kVTVideoDecoderBadDataErr`: VideoToolbox was given invalid or
    incomplete data.
  - AAC `AudioCodecInitialize failed` / `failed to determine suitable PCM
    converter`. These turned out to be harmless: CoreAudio retries with
    another format and audio plays normally right after.
- All the drops fell in four sessions between 10:24 and 10:27, while videos
  were being played. Drops came in runs of B-frame groups with clean
  stretches in between.

## 2. The files are fine

LINE's decrypted video cache is
`~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac/Real/Library/Data/Caches/lmv/<uuid>/`.
File names are base64 of `r=…&s=sg1&t=d&u=…&i=…`. Six MP4s from the session
were in it:

- **Format:** H.264 High@L4.0, 540×960 (one 960×540), yuv420p, 29.97 fps,
  AAC-LC 44.1 kHz, about 1.9 Mbit/s.
- **Layout:** `ftyp`, then `moov` at offset 28 ("faststart"), then `mdat`.
- **Decoding:** `ffmpeg -f null` in software gave 0 errors on all six. With
  `-hwaccel videotoolbox` (run outside the sandbox) also 0 errors.

So neither the files nor the Mac's hardware decoder is the problem.

## 3. Root cause: playing before the data has arrived

Cache file creation and last-write times, compared with the drop windows:

| Video | Download | Speed (kbit/s) | Frame drops |
|---|---|---|---|
| v1 | 10:24:29 → :36 | ~5,470 | none |
| v2 | 10:25:19 → :24 | ~2,360 | 10:25:20.1 → :24.5 (stops when the download completes) |
| v3 | 10:25:36 → :38 | ~13,000 | none |
| v4 | 10:25:29 → :44 | ~1,700 | 10:25:29.9 → :33.8 |
| v5 | 10:26:11 → :24 | ~1,260 | 10:26:12.2 → :24.1 (stops when the download completes) |
| v6 | 10:26:53 → 10:27:33 | ~990 | 10:26:54.8 → 10:27:21 |

Every drop window lies inside a download window where throughput was at or
below the video bitrate. Videos that downloaded faster never dropped a frame.

**Conclusion:** LINE starts playing while the video is still downloading and
being decrypted, and doesn't buffer. When playback catches up with the
download, it feeds VideoToolbox incomplete frames.

The binary names a function
`FileTransManager::downloadE2EEChunkedMessageWithProgressiveValidation`, and
media properties `IsDecrypting` and `KeyMaterial`. So videos are end-to-end
encrypted and fetched and validated chunk by chunk. That is likely why
throughput varied from about 1 to 13 Mbit/s on a fast connection (an
inference, not measured).

**Confirmation:** fully cached videos played cleanly when replayed.

## 4. Judder even when complete

With the stutter fixed (see §7), LINE's player still looked less
smooth than mpv or QuickLook, with **zero** frame drops logged. The likely
cause is frame pacing. LINE decodes in `LINE.MediaService`, ships frames to
the Qt main process and draws them on its own timer. On a 120 Hz ProMotion
panel, 29.97 fps needs exactly 4 refreshes per frame, and timer jitter gives
3/5 patterns. This is an inference from the architecture, not measured
inside LINE. Forcing a fixed display refresh rate was not accepted as a
workaround.

## 5. Ruled-out approaches

| Approach | Why not |
|---|---|
| LINE setting | 168 `desktop.setting*` keys exist; media-related ones are download folder, file preview, photo resolution and autoplay GIFs. An internal `canAutoDownload` exists but nothing in the UI exposes it. |
| Patch the LINE binary | Signed, sandboxed, hardened runtime, App Store build. Any change breaks the seal; re-signing changes the team id, so LINE loses its keychain access groups and app-group container (login token, E2EE keys). Also redone after every update, plus terms-of-service risk. |
| Inject code (Qt plug-in via `QT_PLUGIN_PATH` / `QT_QPA_GENERIC_PLUGINS`) | Feasible in principle: the main app has `com.apple.security.cs.disable-library-validation` and never overrides plug-in paths. Rejected because it runs foreign code inside the process holding the E2EE keys. `LINE.MediaService` can't be targeted anyway: it has no library-validation exemption and XPC services don't inherit environment variables. Code-page patching is blocked (no `allow-unsigned-executable-memory`). |
| Intercept the network | TLS plus end-to-end encryption, so reading it needs the keys. The decrypted bytes are on disk anyway, and the bottleneck isn't the network. |
| Block the network until downloaded | Contradictory: nothing downloads while blocked. |
| Download videos ourselves | Would need LINE's credentials and E2EE keys. Rejected. |
| UI scripting to open videos | LINE's Qt UI is mostly opaque to Accessibility, would mark messages as read, and would steal focus. |
| Minimize LINE's viewer | Not acceptable as a user experience. |

## 6. Experiments on LINE's player helper (`LINE.MediaService`)

1. **Freeze until downloaded.** SIGSTOP the helper when a video opens, SIGCONT
   once the cache file reaches its final size, which is known from the `mdat`
   box header because `moov` is at the front. Result: **0 frame drops**
   (previously 33–67 per video). The download continues while the helper is
   frozen: the cache file appeared 2.4 s after the click and completed.
2. **Replays.** Replays create no new cache file, so a naive freeze waited
   for one (4 s of loading wheel). Fixed by freezing only when a new file
   appears. In the logs, file creation always preceded the first drop by
   0.2–1.2 s.
3. **Kill the helper.** SIGTERM is ignored; SIGKILL works. LINE logs
   `XPC_ERROR_CONNECTION_INTERRUPTED` and its viewer pauses with a play-button
   overlay: no crash, no sound. Pressing play respawns the helper (the seek bar
   then no longer works). After a kill, the next helper is started by launchd
   on demand.
4. **Respawn throttle.** `launchctl print pid/<LINE>/LINE.MediaService` shows
   `minimum runtime = 10`. A helper killed less than 10 s after it started is
   respawned only once those 10 s are up. Selections made less than 10 s
   apart in LINE's viewer therefore waited 3–5 s (gaps between kill and next
   start: 7.9 s, 9.7 s, 9.8 s).
5. **Freeze and resume instead of kill.** Crashed the helper:
   `EXC_BAD_ACCESS (SIGSEGV) at 0x0`, 35 ms after SIGCONT, in LINE's own code
   handling a queued XPC message (report
   `~/Library/Logs/DiagnosticReports/LINE.MediaService-2026-11-28-114429.ips`).
   LINE's viewer then showed a loading wheel forever. **Rule: never resume a
   frozen helper.**
6. **Downloads survive a killed helper.** A download continued after its
   frozen helper was killed (11:52:43 kill, file complete at 11:52:45).

## 7. Finding a fast, reliable selection signal

A passive monitor (`tools/monitor_helpers.py`) logged LINE's XPC connection log
lines and which helper had which cache file open, polled every 5 ms through
libproc:

| Selection | LINE connects | SeekPreviewService opens file | MediaService opens file |
|---|---|---|---|
| 1st (helper not running) | 11:47:01.963 | +156 ms | +475 ms |
| 2nd | 11:47:08.622 | +20 ms | +174 ms |
| 3rd | 11:47:13.500 | +10 ms | +172 ms |
| earlier video reselected | 11:48:37.313 | +74 ms | +213 ms |
| new download | 11:48:42.923 | closes old file only | cache file created +2.4 s, MediaService opens +3.2 s |

On every selection LINE's main app logs `activating connection … name=LINE.SeekPreviewService`
(and `name=LINE.MediaService`), whether or not the helper is alive.
`SeekPreviewService` is long-lived, is never touched, and opens the selected
cached video well before the player helper. That made it the identification
signal.

## 8. Player choice

**mpv** (first implementation, Python launcher):
- **Named pipes failed.** mpv's Blu-ray probe opened the FIFO first, so
  the writer got a broken pipe and mpv hung. Replaced by a hard link to the
  cache file plus mpv's `appending://` for files still downloading
  (`appending://` gives up after about 2 s without new data).
- **Focus.** A pre-started background mpv (`--idle`, accessory policy)
  didn't reliably come to the front, because macOS 14+ cooperative
  activation won't let an app take focus from the active one. A freshly
  launched mpv per video did come to the front. An `ontop` pulse
  workaround was dropped along with the pre-started mpv.
- **Flash.** `--force-window=immediate` caused a flash at startup: an
  empty default-size window, then a resize.
- **Memory:** about 630 MB while playing (default caches plus renderer
  memory).

**Video Player for LINE** (Swift, AVFoundation), the current implementation:
- **Startup.** Launch → window visible took 363–425 ms at first. Starting
  the asset, item and player at process start, so they overlap AppKit's
  ~110 ms startup, cut it to **222–284 ms**. Measured the same way, mpv
  took 358–558 ms. Disabling `automaticallyWaitsToMinimizeStalling` for
  complete files gave no gain and was reverted.
- **Growing files.** An `AVAssetResourceLoader` serves the growing file.
  With AVFoundation's default stall avoidance, a file with 40% present
  waited about 4 s at position 0, so for downloads that's turned off and a
  0.25 s timer resumes playback when data arrives. It survives a simulated
  5 s download stall.
- **Switching gap.** Killing the previous player when asking to show the
  new window left a ~50 ms gap. The new player now waits until the window
  server reports its own window on screen.
- **Memory:** about 18 MB while playing.

## 9. Identification bug found in live use

The first Swift launcher logged "same video again" after about 300 ms for
every selection: the fast path never fired. SeekPreviewService opens the file
10–20 ms after the selection, before the launcher's "before" snapshot (after
a few ms of process scanning), so no change was seen. Separately, one
selection took 5.2 s (cause unknown) and LINE's own player played meanwhile.

Fixes:
- **Freeze at selection.** The player helper is frozen the moment a
  selection is seen.
- **Recognise early opens.** Any file the seek-bar helper holds that isn't
  from an earlier selection counts as the new video.
- **Cache the seek-bar helper's PID.**
- **Log slow snapshots.**
