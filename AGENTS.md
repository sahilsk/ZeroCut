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
7. When you rely on a detail of ffmpeg's behaviour, add it to "How exports work" below with how
   you checked it, and cover it with a test.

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

These switches restore the settings they change; don't run them on the user's own videos.

- `ZEROCUT_TEST_CRASH=1` — crashes on purpose at launch (checks the crash log); macOS then shows a
  crash report and keeps it, so delete `~/Library/Logs/DiagnosticReports/ZeroCut-*.ips` afterwards.
- `ZEROCUT_TEST_DIAG=1` — writes a diagnostic report zip to the Desktop and exits.
- `ZEROCUT_TEST_FUZZ=<steps> [ZEROCUT_TEST_SEED=n] [ZEROCUT_TEST_FUZZ_EXPORT=1] … <test video>` — random
  editing actions (and exports/snapshots into a temp folder) with the window redrawing after each;
  every action is printed first, so the last line names what crashed or froze. Saved settings are
  restored at the end. Use a generated test video, never someone's own footage.

Logs: `~/Library/Logs/ZeroCut/zerocut.log` (everything the command log shows, kept under ~2 MB) and
`crash.log` (signal + call stack, written by `CrashLog` in `main.swift`). Long file work (camera
data, metadata) runs off the main thread (`AppState.offMain`) so the window never freezes.

## How exports work

Each rule below was checked against real files (including a DJI Osmo Action 4 clip) and most are
covered by `Tests/ZeroCutTests`.

- **Cutting a part** (`CutPlanner.segmentArgs`): `-ss <start>` before `-i` (keyframe cut, the
  default) so the part starts on the keyframe at or before the start; `-t <length>` unless the part
  runs to the end; `-avoid_negative_ts make_zero` when the start is cut; every kept stream mapped
  with `-c copy`; `-map_metadata 0`; `-movflags +faststart` for MP4/MOV; `-default_mode
  infer_no_subs` for MKV. Times are written with 6 decimals. For Matroska with B-frames the seek is
  moved by 3/23 + 0.001 s and given back with `-itsoffset`.
- **Timecode tracks** can't be copied by ffmpeg; they are rebuilt with `-timecode <start>
  -write_tmcd on`, where start = the source timecode + where the new file really begins.
- **Cover pictures** kept in the MP4 metadata area are *not* passed to ffmpeg (mapping one made the
  video start late); they come back with the original's metadata area.
- **Joining** uses the concat demuxer with `-auto_convert 0` when all parts share codec headers
  (otherwise ffmpeg rewrites every H.264 keyframe), and a `duration` line per part = video start(i)
  + video length(i) − video start(i+1), so the picture runs on without a gap and the frame rate
  stays exact (`CutPlanner.seamlessDurations`).
- **Camera data tracks** (e.g. DJI "djmd"/"dbgi") are refused by ffmpeg's MP4 writer, so
  `MP4Tracks.embed` copies the original's samples for each part's time window (from the keyframe
  it really starts on, for the video's length) into new tracks with the original's sample
  description, handler and name. MKV can't hold them; the app asks before leaving them out.
- **Original's details** (`MP4Tracks.restoreDetails`): the original's `moov/udta` and moov-level
  `meta` (encoder name, maker tags, thumbnails, cover) are copied back byte for byte; every track
  gets the original's handler and language and the original's track order. Only the index is
  rewritten; the old one becomes a `free` box so no media offsets change.
- **Dates**: the original's creation and modified dates (optionally moved on by the part's start).
- **Names**: `${FILENAME}-${CUT_FROM}-${CUT_TO}${SEG_SUFFIX}${EXT}` for parts and
  `${FILENAME}-cut-merged-${EPOCH_MS}${EXT}` for joined files; times as hh.mm.ss.mmm.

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
4. Update "How exports work" and `README.md` when behaviour changes.
