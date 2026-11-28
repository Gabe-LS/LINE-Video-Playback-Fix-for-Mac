# LINE Video Playback Fix for Mac

A better video player for LINE on Mac: smooth, instant video playback for
the LINE desktop app on macOS.

When you open a video in a LINE chat, it plays in **Video Player for LINE**, a small
native macOS player, instead of LINE's built-in player, which stutters,
drops frames and judders. LINE keeps working exactly as before: you browse
and pick videos in LINE as usual.

> **Unofficial.** This project is not affiliated with, endorsed by or
> connected to LY Corporation or LINE. "LINE" is a trademark of its owner.
> The tool doesn't modify LINE in any way.

## Why

LINE for Mac starts playing a video while it is still downloading and
decrypting it, and doesn't buffer. Whenever the download falls behind, LINE's
player is handed frames that haven't fully arrived: you see stutter, frozen
pictures and dropped frames. Even fully downloaded videos judder, especially
on ProMotion displays. The video files themselves are fine; QuickTime plays
them smoothly.

Video Player for LINE fixes this by playing the same video with Apple's own video
engine (AVFoundation), which buffers properly and paces frames to the
display.

## Features

- **Smooth playback.** Same video engine as QuickTime and QuickLook, with
  frames timed to the display.
- **Starts fast.** About 0.25 s for videos LINE has already downloaded.
- **Plays while downloading.** New videos start as soon as LINE begins
  downloading them, and playback waits through network hiccups instead of
  stuttering.
- **Native look, nothing in the way.** Standard macOS window with rounded
  corners, sized to 80% of the screen. No title bar, no permanent controls,
  no Dock icon.
- **Brief on-screen display** for time, seeking and volume, which fades
  away by itself.
- **Volume up to 150%,** remembered between videos.
- **Silences LINE's own player,** which never plays alongside.
- **Lightweight.** Nothing runs while LINE is closed. While LINE runs, the
  background launcher uses about 4 MB of memory and well under 1% of a CPU
  core. The player uses about 18 MB while playing.

## Requirements

- macOS 14 or later (tested on macOS 26.7 on Apple silicon)
- LINE for Mac from the Mac App Store (tested with 26.6.0)
- Xcode or the Command Line Tools (`xcode-select --install`) to build

## Install

```sh
git clone <this repository>
cd <repository folder>
install/install.sh
```

This builds the two programs and installs them in
`~/Library/Application Support/line-player/`. It also registers a
LaunchAgent that starts the launcher whenever LINE starts. Run the same
command again to update.

The first time you open a video, macOS may ask whether **Video Player for LINE
Launcher** may access data from other apps. Click **Allow**: it needs to read
the video files LINE has downloaded.

## Usage

Open LINE and click any video. It opens in Video Player for LINE.

| Key / action | Effect |
|---|---|
| Click / Space | play / pause |
| ← / → | back / forward 2 seconds |
| ↑ / ↓ | volume up / down (0–150%) |
| Move the mouse over the video | show elapsed / total time |
| Esc | close the player |

Selecting another video in LINE replaces the one that's playing.

## How it works

The fix consists of two parts:

- **LINE Video Playback Fix** (the background part) runs while LINE is open. When
  you select a video in LINE, it:
  1. freezes LINE's own player straight away;
  2. finds the video file LINE has already decrypted to its cache;
  3. opens that file in the player;
  4. stops LINE's player.
- **Video Player for LINE** (the player) plays the video. For a video that is still downloading, it
  reads the file as LINE writes it.

Details: [architecture](docs/architecture.md).

## Privacy and safety

- **LINE is never modified.** No patching, no code injection, nothing
  installed inside LINE.
- **No network access and no credentials.** The tool doesn't touch your LINE
  account, encryption keys or messages. It only plays video files that LINE
  has already decrypted and saved on your Mac.
- **Everything stays local.** Its only files are in your user Library folder
  and are listed in [operations](docs/operations.md).

## Uninstall

```sh
install/uninstall.sh
```

The same script is also installed next to the app, in
`~/Library/Application Support/line-player/uninstall.sh`. It removes
everything the tool created and leaves no traces:
- the programs and the LaunchAgent;
- settings and macOS permissions;
- its app registration, caches, logs and crash reports.

It only ever touches this tool's own files and processes. LINE goes back
to its built-in player.

## Limitations

- **Depends on LINE's internals.** The tool relies on how LINE for Mac
  currently works internally (its helper processes, video cache and log
  messages). If a LINE update changes them, the tool stops finding videos
  and LINE simply falls back to its own player; nothing breaks.
- **New downloads start a little late.** New videos can only start once LINE
  begins downloading them, typically 1–2.5 s after you click.
- **Quick relaunches.** If you quit LINE and reopen it within about 10
  seconds, Video Player for LINE may take a few seconds to take over again.

## Documentation

- [Architecture](docs/architecture.md): how the launcher and player work, and
  which parts of LINE they rely on
- [Operations](docs/operations.md): installing, testing, logs and
  troubleshooting
- [Technical background](docs/background.md): how the cause of LINE's
  playback problems was found, and approaches that were ruled out
- [CLAUDE.md](CLAUDE.md): notes for developing this project with Claude Code

## Project layout

```
src/      Swift sources (launcher, player) and build script
install/  install.sh, uninstall.sh, LaunchAgent template
tools/    diagnostic tools used during development
docs/     documentation
```

## License

[MIT](LICENSE) © 2026 Gabe-LS
