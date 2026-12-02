# AGENTS.md — working on ZeroCut

Guidance for coding agents (and people) extending ZeroCut. Read this before changing code.

## What ZeroCut is

A lossless video cutter: it trims, splits and joins videos by **copying** the original packets
(ffmpeg `-c copy`), never re-encoding. A macOS app (SwiftUI + AppKit + AVKit) and a cross-platform
command-line tool share one engine.

## Rules every change must keep

1. **Never re-encode** picture or sound for an export. No filters, no encoders, no `-c:v libx264`
   in an export path. (The only encode in the code base is the *preview copy* for playback of
   formats AVFoundation can't show; exports always read the original.)
2. **Keep every track by default** and keep their data byte for byte. If a container can't hold
   a track, ask the person (see `AppState.exportWithChecks`) — never drop it silently.
3. **Nothing hard-coded about a camera or a file.** Languages, handler names, encoder tags, sample
   descriptions and metadata are always copied from the original (`MP4Tracks.restoreDetails`,
   `MP4Tracks.embed`). Four-character codes are only used to *recognise* track kinds.
4. **Never overwrite the input** except through the explicit replace flow
   (`AppState.putInPlaceOfOriginal`: write beside it, verify, move the original to the Trash,
   copy dates/permissions/xattrs). Don't reload the open video on your own after it changes on
   disk — show the "changed on disk" bar (`AppState.markChangedOnDisk`).
5. **Don't crash**: no force unwraps on file or ffmpeg results, no `fatalError`; report problems
   in plain words (`alertMessage`, results list).
6. **The window must not resize itself** (`NSHostingView.sizingOptions = []` in `main.swift`).
7. Write every rule you take from ffmpeg's or another program's behaviour into `MECHANICS.md`
   with how it was checked.

## Layout

| Path | What's there |
|---|---|
| `Sources/ZeroCutCore/Engine.swift` | Time formatting/parsing, `MediaInfo`/`StreamInfo` (ffprobe JSON), `CutPlanner` (all ffmpeg arguments: segment cut, concat join, timecode, container flags, file names, inverting ranges, gap-free join durations), `Tools` (finding and running ffmpeg/ffprobe, keyframes, header hashes). Foundation only. |
| `Sources/ZeroCutCore/MP4Tracks.swift` | MP4 box reader/writer: copying camera data tracks into an MP4 (`embed`), restoring the original's metadata area, handlers, languages and track order (`restoreDetails`). Only the index (`moov`) is rewritten; media data is appended, never changed. |
| `Sources/ZeroCut/AppState.swift` | The app's model: open/probe/play, parts (segments) with undo/redo, keyframes, waveform, thumbnails, autosave, export (separate / joined / replace original), join videos, copy/apply edits, disk-change watching, keyboard shortcuts. |
| `Sources/ZeroCut/MainViews.swift` | Window layout: top bar, video area, edit bar and tools (Select/Blade/Snap), timeline (Canvas), transport, status bar, "changed on disk" bar. |
| `Sources/ZeroCut/PanelViews.swift` | Side panel (Parts / Tracks / File) and sheets: Export, Results, Join videos, Shortcuts, Log, Settings. |
| `Sources/ZeroCut/main.swift` | App start, menus, `--screenshot` mode, hidden test switches, settings migration. |
| `Sources/zerocut-cli/main.swift` | The command-line tool (`info`, `cut`, `join`). |
| `Tests/ZeroCutTests` | Planner unit tests; real-ffmpeg tests proving cuts/joins are packet-identical; camera-data copy tests. |
| `MECHANICS.md` | Every cutting rule, where it comes from, and how it was verified. |
| `build-app.sh`, `scripts/make-icon.sh` | Wrap the binary into `ZeroCut.app` with its icon. |

## Build and test

```sh
make            # ZeroCut.app (macOS)
make test       # swift test --disable-sandbox (needs ffmpeg for the lossless tests; they skip otherwise)
make cli        # zerocut-cli
```

Useful switches of the app binary (`ZeroCut.app/Contents/MacOS/ZeroCut`):

- `--screenshot out.png [video]` — opens without taking focus, draws ~120 frames, saves the window, exits.
- `--auto-export <dir> <video>` — splits into 3 parts, exports separate and joined, prints results.
- `ZEROCUT_TEST_SAMENAME=1 … <video>` — joins two parts and saves them under the original's own name
  with "Replace it" (add `ZEROCUT_TEST_SEPARATE=1` for separate parts). Use a copy of a test video:
  it replaces that file (the old one goes to the Trash).

These switches restore the settings they change; don't run them on the person's own videos.

## Verifying losslessness

For any change to the export path, check with ffprobe that packets are unchanged:

```sh
ffprobe -v error -select_streams v:0 -show_entries packet=data_hash -show_data_hash MD5 -of csv=p=0 in.mp4
```

The output's packet hashes must be a contiguous run of the input's (see `LosslessTests`). For
joins also check the frame rate (`avg_frame_rate`) and that every stream's dts increases.

## Adding a feature

1. Put format rules in `ZeroCutCore` (testable, cross-platform); keep UI in `Sources/ZeroCut`.
2. Add a unit test in `Tests/ZeroCutTests`; for export changes, a real-ffmpeg test.
3. Keep labels plain (the app is for people who don't know video jargon).
4. Update `MECHANICS.md` and `README.md` when behaviour changes.
