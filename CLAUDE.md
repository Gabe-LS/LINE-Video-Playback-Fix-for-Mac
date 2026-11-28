# LINE Video Playback Fix for Mac: notes for Claude

A macOS tool that makes LINE for Mac's chat videos play in our own player.
**LINE Video Playback Fix** watches LINE and, when the user opens a video, keeps
LINE's own player silent and starts **Video Player for LINE** (AVFoundation) with the
video. Read `README.md` for the overview, `docs/background.md` for why,
`docs/architecture.md` for how, and `docs/operations.md` for install, test and
troubleshooting.

## Layout

```
src/Shared.swift          MP4 size helpers (used by both programs)
src/Watcher/main.swift    LINE Video Playback Fix (the "watcher")
src/Watcher/Info.plist    embedded into the launcher binary (bundle id io.github.gabe-ls.line-video-playback-fix)
src/Player/main.swift     Video Player for LINE
src/Player/Info.plist     app bundle plist (LSUIElement, bundle id io.github.gabe-ls.line-video-playback-fix.player)
src/build.sh              swiftc build, ad-hoc codesign
install/install.sh        build + install + (re)start the LaunchAgent
install/uninstall.sh      complete removal (also copied into the install folder)
install/io.github.gabe-ls.line-video-playback-fix.plist   LaunchAgent (paths rewritten to $HOME by install.sh)
tools/                    diagnostics: winprobe.swift, monitor_helpers.py, procfds.py
docs/                     background, architecture, operations
```

**This folder is the source of truth.** The installed copy lives in
`~/Library/Application Support/LINE Video Playback Fix/` and is overwritten by
`install/install.sh`. Edit here, then reinstall.

## Commands

```sh
install/install.sh                       # build + install/update + restart launcher
sh src/build.sh                          # build only, into src/build/
launchctl print gui/$(id -u)/io.github.gabe-ls.line-video-playback-fix | grep -E 'state|pid ='
tail -f ~/Library/Logs/LINE\ Video\ Playback\ Fix/watcher.log   # launcher log; stderr: errors.log
```

**Player-only changes:** rebuild into the install folder; no launcher restart
is needed, because a fresh player is launched per video.

**Testing the player without LINE:** build `tools/winprobe.swift`, then
`tools/winprobe <player executable> <secs> <file> [--growing] [--replace pid]
--debug`. `--debug` prints timing marks, a status line every second and an
OSD self-test with the window number; `screencapture -x -o -l<num>` verifies
the drawing. See `docs/operations.md` for simulating downloads and stalls.

Always verify a change before reporting it done:
- Build with zero warnings.
- Run the relevant offline test.
- For launcher changes, check the log after the user tries LINE.
- Say plainly what couldn't be tested (e.g. keyboard or mouse input, live
  LINE behaviour).

## Rules that must not be broken

- **Never resume (SIGCONT) a frozen `LINE.MediaService`.** It crashed with
  `EXC_BAD_ACCESS` in LINE's code and left LINE's viewer stuck on a loading
  wheel. Frozen helpers are only ever killed (SIGKILL; SIGTERM is ignored).
  This applies to cleanup and uninstall too.
- **Don't make mpv/the player wait on `LINE.MediaService`.** launchd won't
  respawn it within 10 s of its last start (`minimum runtime = 10`). Videos
  are identified through `LINE.SeekPreviewService`'s open files or a new
  cache file.
- **Freeze the helper the moment a selection is seen**
  (`activating connection … name=LINE.SeekPreviewService`). It's safe for
  downloads: LINE keeps downloading with its helper frozen or killed.
- **Don't modify LINE, inject code into it, read its keys/credentials or
  intercept its traffic.** All of these were considered and rejected. Reading
  its decrypted cache files and its log, and signalling its player helper,
  is the agreed boundary.
- **Uninstall must stay safe and complete.**
  - Match processes by exact executable path, never by text search.
  - Remove files only by exact path or by the tool's unique names
    (`LINE Video Playback Fix`, `io.github.gabe-ls.line-video-playback-fix*`).
  - Abort if `$HOME` is invalid.
  - Anything new the tool creates (settings, caches, files, permissions,
    registrations) must be added to `install/uninstall.sh`.
- **Privacy:** the user's chat videos are private. Delete screenshots or video
  copies made for testing right after use; never publish or upload them.

## User's decisions about the player (keep unless asked)

- **Names.** The project is "LINE Video Playback Fix for Mac" (repo
  `LINE-Video-Playback-Fix-for-Mac`). The background part is **LINE Video
  Playback Fix**, which is what Login Items and Activity Monitor show. The
  player is **Video Player for LINE**. Internal names follow the project too:
  - folders `LINE Video Playback Fix` in `~/Library/Application Support`,
    `Caches` and `Logs`
  - LaunchAgent label and launcher bundle id
    `io.github.gabe-ls.line-video-playback-fix`; the player's is `….player`

  There are no other installs to migrate, so the scripts don't handle older
  names. The project is unofficial, so don't name things in a way that
  implies it comes from LINE.

- **Window:** fits the video in 80% of the screen, centred, standard rounded
  corners, no title bar, no Dock icon, no menu.
- **No permanent controls.** An OSD (bottom centre, ~1.5 s then fade)
  appears only for:
  - seek: elapsed / total, plus progress bar
  - volume: `Volume N%`, plus bar
  - play/pause: the time only, **no ▶/❚❚ icons**
  - mouse movement over the video: the time
- **Keys:**
  - click / Space: play/pause
  - ← →: seek **2 s**
  - ↑ ↓: volume ±10%, range **0–150%**, remembered
  - **Esc is the only way to close** (no q, no ⌘Q/⌘W)
- **A fresh player process per video.** A newly launched app reliably comes
  to the front; a pre-started one didn't. The new player closes the old one
  only once its own window is on screen.
- **Swift + AVFoundation, not mpv** (memory 18 MB vs 630 MB, faster start,
  waits through download stalls). Not Python.
- **Nothing runs while LINE is closed.** The LaunchAgent starts the launcher
  via WatchPaths on LINE's temp folder, and the launcher exits when LINE
  quits.

## Environment gotchas (Claude Code sandbox)

- **Needs to run outside the sandbox:** `/usr/bin/log`, `launchctl`,
  signalling or inspecting LINE's processes, `screencapture`, opening GUI
  windows, `system_profiler`, and writing to `~/Library`.
- **Use `/usr/bin/log`:** in zsh, `log` is a shell builtin.
- **`$TMPDIR` differs** between sandboxed and unsandboxed commands. Use
  absolute paths for files shared between them.
- **Unix socket paths are limited to 104 characters,** so the scratchpad
  path is too long for them.
- **`launchctl bootstrap` right after `bootout`** can fail with
  `Bootstrap failed: 5: Input/output error`. `install.sh` waits and retries.
- **The user's global rules** (`~/.claude/CLAUDE.md`) apply: verify before
  reporting, keep changes focused, run the formatter only on touched files
  (there is no Swift formatter configured here).
