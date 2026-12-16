<p align="center"><img src="assets/logo.png" width="160" alt="ZeroCut logo"></p>

# ZeroCut

**Cut videos without re-encoding.** Inspired by [LosslessCut](https://github.com/mifi/lossless-cut). ZeroCut trims, splits and joins video and audio files by
copying the original data exactly, so the picture and sound quality can't change and every
track (sound, subtitles, timecode, cover picture, camera telemetry) stays with the video.

ZeroCut is a native macOS app with a timeline editor, plus `zerocut-cli`, a command-line tool
that does the same lossless cuts on macOS, Linux and Windows.

![ZeroCut: a drone clip with three parts marked on the timeline, ready to export as one file with the gaps removed](assets/screenshot.png)

## Features

- **Lossless cuts**: every kept packet is copied byte for byte (checked by the tests with
  per-packet MD5s). Cuts start on the keyframe at or before your start point, so the result
  plays everywhere.
- **Timeline editor**: picture strip, parts lane, sound waveform, keyframe marks and a playhead
  with timecode readout. Set start (I), set end (O), split (B), Blade tool, snapping, zoom, undo/redo.
- **Many parts at once**: keep the marked parts or remove them, then export one file with the
  gaps removed or a separate file per part. Joins are gap-free (exact frame rate kept).
- **Keeps everything**: all tracks are kept by default. MP4 timecode is rebuilt with the right
  start time; the original's metadata area (encoder name, maker tags, thumbnails, cover picture),
  track order, handler names, languages and file dates are copied back.
- **Camera telemetry**: data tracks ffmpeg can't write into MP4 (for example DJI "DJI meta" /
  "DJI dbgi") are copied into the new MP4 by ZeroCut itself, sample by sample.
- **Copy edits**: copy the cuts of one video and apply them to many others at once (for example
  its proxies): drop videos or folders into the list, check their lengths, choose "same times" or
  "stretch to fit", and cut them all with one click.
- **Join videos** recorded the same way, packet for packet.
- **Simple export**: keep or remove the marked parts, one file or separate files, a new file or
  replace the original (it goes to the Trash first); everything else is under *More options*
  with safe defaults. The app tells you when the open video changed on disk
  and only reloads when you press Refresh.
- **More**: frame snapshots, chapters from parts, split into N parts / every N seconds, CSV
  import/export of parts, project files, command log, preview copies for formats the macOS
  player can't show (export always uses the original).

## Download

Ready-made packages are built by GitHub Actions on every change:
[**Latest build**](https://github.com/sahilsk/ZeroCut/releases/tag/latest) —
`ZeroCut-….dmg` (macOS app), `zerocut-cli-…` for macOS, Linux and Windows.
Tagged versions appear under [Releases](https://github.com/sahilsk/ZeroCut/releases).

The macOS app isn't notarized yet: the first time, right-click ZeroCut → **Open** (or run
`xattr -dr com.apple.quarantine /Applications/ZeroCut.app`).

## Requirements

- **ffmpeg and ffprobe** (ZeroCut runs them; it doesn't include them):
  - macOS: `brew install ffmpeg`
  - Linux: `sudo apt install ffmpeg` (or your distribution's package)
  - Windows: `winget install Gyan.FFmpeg` or a build from <https://ffmpeg.org/download.html>, on `PATH`

  ZeroCut looks in Settings → video tools folder, next to the program, Homebrew/MacPorts
  folders and `PATH`.
- **To build**: Swift 5.9 or newer. On macOS install Xcode (or the Command Line Tools) for the app.

## Build

```sh
make            # macOS: builds ZeroCut.app in this folder
make run        # build and open it
make test       # run the tests (lossless checks need ffmpeg)
make cli        # build zerocut-cli (macOS / Linux / Windows)
make dist       # zip the app and the CLI into dist/
make dmg        # dist/ZeroCut-<version>.dmg, drag-to-Applications disk image
make install    # copy ZeroCut.app to /Applications
make help       # all commands
```

Without make: `swift build -c release --product ZeroCut` (app binary) and
`swift build -c release --product zerocut-cli` (CLI). `./build-app.sh` wraps the app binary into
`ZeroCut.app` with its icon.

### Platforms

| Platform | App (window) | zerocut-cli |
|---|---|---|
| macOS 13+ | ✅ | ✅ |
| Linux | — (the window uses SwiftUI/AppKit/AVKit, which are macOS only) | ✅ |
| Windows | — (same reason) | ✅ (built in CI) |

The cutting engine (`Sources/ZeroCutCore`) uses only Foundation, so another front end (for
example a Windows or Linux window) can reuse it.

## Command line

```sh
zerocut-cli info clip.mp4
zerocut-cli cut clip.mp4 --keep 0:05-0:20 --keep 1:10-1:42 -o highlights.mp4   # one file, gaps removed
zerocut-cli cut clip.mp4 --keep 0:05-0:20 --keep 1:10-1:42 --separate           # one file per part
zerocut-cli cut clip.mp4 --remove 0:30-0:45                                     # cut a piece out
zerocut-cli join part1.mp4 part2.mp4 -o whole.mp4
```

Options: `--exact-start`, `--format mov|mp4|matroska…`, `--out-dir DIR`, `--overwrite`,
`--no-details`, `--dates offset`. Run `zerocut-cli --help`.

## How it stays lossless

ZeroCut never decodes or encodes picture or sound. ffmpeg copies the streams (`-c copy`), starting
the cut on a keyframe and shifting timestamps to start at zero (`-avoid_negative_ts make_zero`).
Afterwards ZeroCut edits only the MP4 index: it adds the camera data tracks, restores the
original's metadata area, handler names, languages and track order, and copies the file dates.
[AGENTS.md](AGENTS.md) lists these rules and how the tests check them.

## Keyboard

| Keys | What it does |
|---|---|
| Space | Play / pause |
| I | Set the selected part's start at the playhead |
| O | Set the selected part's end at the playhead |
| B | Split the part at the playhead |
| Shift + B | Blade tool (click a part to cut it there) |
| A | Select tool |
| N | Snapping on / off |
| Shift + = | Add a new part at the playhead |
| Delete | Delete the selected part |
| , / . | One frame back / forward |
| ← / → | 1 second back / forward |
| ⌘ ⇧ ← / ⌘ ⇧ → | 10 seconds back / forward |
| ⌥ ← / ⌥ → | Previous / next keyframe |
| ⇧ ← / ⇧ → | Go to the selected part's start / end |
| ↑ / ↓ | Previous / next part |
| ⌘ ↑ / ⌘ ↓ | Zoom the timeline in / out |
| J / L | Play slower / faster |
| C | Save a picture of the current frame |
| E | Export |
| ⌘ Z / ⇧ ⌘ Z | Undo / redo |
| ⇧ ⌘ C / ⇧ ⌘ V | Copy / paste the cuts (to use them on another video) |
| ? | Show all shortcuts in the app |

## Credits

ZeroCut is inspired by [LosslessCut](https://github.com/mifi/lossless-cut) by Mikael Finstad,
the original lossless video cutter, whose ffmpeg-based approach (stream-copy cuts, keyframe
starts, concat joins) inspired it. ZeroCut is an independent app written from scratch in Swift.

## Reporting a problem

If ZeroCut misbehaves or quits, choose **Help → Save Diagnostic Report…** (or, if the app won't
open, run `sh scripts/collect-diagnostics.sh`). A zip appears on your Desktop with the app and
macOS versions, ffmpeg versions, settings, ZeroCut's logs and any crash reports — no videos.
Attach it to an issue.

## Contributing

See [AGENTS.md](AGENTS.md) for the layout of the code, the rules every change must keep, and how
to test. Pull requests welcome.

## License

[MIT](LICENSE). FFmpeg is a separate program with its own license.
