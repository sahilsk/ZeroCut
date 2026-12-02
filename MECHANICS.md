# Mechanics sheet: lossless video cutter

The original is an Electron app: its rules are JavaScript, so most "addresses" below are
function names and line numbers in its renderer bundle `out/renderer/assets/index-BY3HDE42.js`
(R:) and main bundle `out/main/index.js` (M:) from the extracted app.asar
(evidence ev_7494c771…). The native programs were decompiled too (see "Native code"; Ghidra
couldn't start on this Mac, so the built-in decompiler was used).

## Lossless cut of one segment (R: losslessCutSingle, line 73215)
- cuttingStart = cutFrom > 0 (R: isCuttingStart, 72614)
- cuttingEnd = cutTo < fileDuration, or always when duration unknown (R: isCuttingEnd, 72617)
- frameDuration = 1 / (fps ?? 30) (R: getFrameDuration, 37642)
- cutFrom/cutTo adjusted by N frames × frameDuration; defaults 0 frames
- cutDuration = max(cutTo − cutFrom, frameDuration)
- numbers written with 6 decimals (R: formatFfmpegNumber, 72545)
- Keyframe cut (default ON, M: defaults line 655): `-ss` goes BEFORE `-i`; otherwise after.
- Matroska input with B-frames and keyframe cut: seek compensation 3/23 + 0.001 s, added to
  `-ss` and given as `-itsoffset` (R: getKeyframeCutSeekCompensation, 56714)
- `-avoid_negative_ts make_zero` only when cutting the start with keyframe cut (default
  make_zero, M: 679); becomes `auto` when a cover-picture stream is copied (R: 56709)
- `-copyinkf` when not keyframe-cutting and only audio is copied
- Argument order: -hide_banner, [-ss, -itsoffset], -i in, [-t dur], -avoid_negative_ts,
  -map 0:<id> -c:<n> copy (per stream), -map_metadata 0, (-map_chapters -1 if chapters off),
  -movflags +faststart (mp4/mov family, M: movFastStart default true),
  -default_mode infer_no_subs (matroska/webm), -ignore_unknown, -f <fmt>, -y out
- Per-stream codec (R: getPerStreamFlags, 56604): everything `copy`, except subtitle
  conversions into mp4 (mov_text), mkv (mov_text→srt), webm (webvtt); pcm_bluray→pcm_s24le.
- Default streams kept (R: shouldCopyStreamByDefault, 56677): video, audio, attachment,
  subtitles except dvb_teletext, data only GoPro gpmd.
- After export, output file times = input file times + cutFrom (R: transferTimestamps).

## Merge (R: concatFiles, 73136)
- concat demuxer: `-f concat -safe 0 -i <list>` with lines `file 'file:<path>'` (quotes
  escaped as '\''), `-map 0:<id> -c copy`, movflags/matroska flags, `-ignore_unknown`, `-f fmt`.
- Default file names (R: 137667-137669):
  - cut: `${FILENAME}-${CUT_FROM}-${CUT_TO}${SEG_SUFFIX}${EXT}`
  - cut+merge: `${FILENAME}-cut-merged-${EPOCH_MS}${EXT}`
  - merge files: `${FILENAME}-merged-${EPOCH_MS}${EXT}`
- Time in file names: hh.mm.ss.mmm (R: formatDuration fileNameFriendly, 72012)

## Output format (R: getDefaultOutFormat 72772, mapInputToOutputFormat 72702)
- Same container as the input; aac → adts; mp4 with PCM audio → mov. Extension kept from
  the input unless format is mov with a non-.mov extension.

## Keyframes (R: readFrames, 72627)
- `ffprobe -v error -show_packets -select_streams <v> -show_entries packet=pts_time,flags`
  keyframe when flags starts with "K". Find previous / next / nearest keyframe.

## Defaults (M: defaults, 649)
- keyframeCut true, autoMerge false, autoDeleteMergedSegments true, invertCutSegments false,
  preserveChapters true, preserveMetadata "default" (-map_metadata 0), movFastStart true,
  avoidNegativeTs make_zero, enableOverwriteOutput true (we never overwrite the INPUT),
  captureFormat jpeg, captureFrameQuality 0.95, playbackVolume 0.3,
  keyboardNormalSeekSpeed 1 s, keyboardSeekSpeed2 10 s, keyboardSeekSpeed3 60 s.

## Keys (M: defaultKeyBindings, 580)
Space play/pause, K play, J/L slower/faster, , and . frame back/forward, ←/→ seek 1 s,
Alt+←/→ previous/next keyframe, Shift+←/→ jump to cut start/end, I set start, O set end,
B split segment, Shift+= add segment, Backspace remove cutpoint, Enter label segment,
↑/↓ previous/next segment, Cmd+↑/↓ zoom timeline, C snapshot, E export, Cmd+Z undo,
Cmd+Shift+Z redo, G go to timecode, M mute, Alt+↑/↓ volume, Shift+/ shortcuts.

## Native code (decompiled)
Main program `LosslessCut.app/Contents/MacOS/LosslessCut` (sha256 a53de808…, 10 functions,
evidence ev_1ce63497…, ev_0e91244d…): `entry` 0x100000460 calls `sub_1000004c0` 0x1000004c0
(reopens closed stdin/stdout/stderr on /dev/null), then `ElectronMain`, or Node mode when the
RunAsNode fuse is on and ELECTRON_RUN_AS_NODE is set. It has no cutting logic: none of the
words ffmpeg/cut/segment/keyframe/export are in it (ev_16867282…). All the app's rules are in its
JavaScript (above).

Bundled `Resources/ffmpeg` 8.1.3 (sha256 5b818b0c…), the program that does the cutting:
- **Join, open each file** — `sub_10032302c` (ev_061e3d96…): file 0 starts at 0; file i starts at
  start(i-1) + duration(i-1). duration = the `duration` directive, else outpoint − inpoint, else
  the container's duration − (inpoint − its start time), else last dts − inpoint. So a joined
  file's length = sum of the parts' REAL lengths. The rebuild now checks a joined file against
  the sum of the probed part lengths, not the marked lengths.
- **Join, auto_convert** — `sub_100323328` (ev_c66d2948…): when auto_convert is on, for each
  stream with codec id 0x1b (27 = H.264) and a non-empty header: header shorter than 3 bytes →
  convert; starts 00 00 01 → leave; exactly 3 bytes → convert; starts 00 00 00 01 → leave;
  otherwise (normal MP4 "avcC" header) insert `h264_mp4toannexb`, which rewrites every packet
  and puts the parameter sets into keyframes. Only H.264 is affected (no HEVC rule here).
  Without auto_convert, streams are matched in order and their parameters copied
  (`sub_100323730`); with stream match mode 1 by id ("Match slave stream…").
  Rebuild: parts of one file → `-auto_convert 0` (same headers). Joining whole files → the app
  compares each stream's header MD5 (`ffprobe -show_data_hash MD5`); identical → `-auto_convert 0`
  (packet-exact), different → keep auto_convert on so the result plays, and say so.
- **avoid_negative_ts** — muxer `sub_1003e9908` (ev_c64e8ad7…): on the first packets, finds the
  earliest dts (or pts) across all queued streams (av_compare_ts), minus each stream's start;
  if negative → shift every stream by −min; if non-zero and mode == 2 (make_zero) → shift so it
  starts at 0. Shift rescaled per stream time base with rounding mode 3 (up). Adds
  output_ts_offset first. Same shift for every stream, so sync is kept; packet bytes untouched.
- **Fast start** — mov muxer trailer `sub_1003bdb8c` (ev_0a5efe88…): with movflag bit 0x80
  (faststart), logs "Starting second pass: moving the moov atom…" and rewrites the file with the
  index first; the media data is copied unchanged (only its position moves).
- Option names `auto_convert`, `avoid_negative_ts`, `make_zero`, `copyinkf`, `faststart`,
  `infer_no_subs`, `ignore_unknown`, `itsoffset`, `use_metadata_tags` exist in its option tables
  (ev_320e75d1…), so every argument the rebuild passes is supported by the original's ffmpeg.

## Where this rebuild deliberately differs (to "change nothing else")
- Joining parts of one file adds `-auto_convert 0` to the concat input. With the original's
  default (auto_convert on) ffmpeg re-inserted ~40 bytes of codec headers into every keyframe
  packet: pictures decode identically but packets are not byte-identical. Measured with
  framemd5 on a test clip: 7 differing packets with it on, 0 with it off
  (test LosslessTests.testMergeIsBitExact). Joining *different* files keeps auto_convert on,
  because their headers can differ.
- Joining copies the global tags from the original file (original default
  preserveMetadataOnMerge = false).
- Part names: when a part has a name it becomes `-<name>`, else `-seg<N>` when there is more
  than one part, else nothing (R: getSegSuffix, line 137769). Same as the original.
- "Add part" (R: addSegment, line 77258): start at the playhead, end = min(start + 10 s, file
  end); when the only part is the untouched whole-file part, it is replaced.

## Verified by tests (Tests/ZeroCutTests)
- A cut MP4 and a cut MKV contain a contiguous, byte-identical run of the source's video and
  audio packets (framemd5 with -c copy); codecs, size and title tag are unchanged.
- The joined file's packets equal part 1 + part 2 exactly.

## Added in this rebuild (not in the original's defaults)
- Never writes over the input file; checks each output with ffprobe after export
  (same stream count and codecs, duration close to the segment length).
- Split into N equal parts / every X seconds; snap cut points to keyframes;
  project save/load (JSON) and segment import/export (CSV); command log.
- Preview copy for files the built-in player cannot show (preview only; export always
  uses the original file).

## Added on request (round 2)
- Every track is kept by default (the user asked to keep all data attached to the video). The
  original kept only video, audio, attachments, most subtitles and GoPro data
  (R: shouldCopyStreamByDefault, 56677); "Like the original app" in Tracks restores that choice.
- Timecode tracks (data, tag `tmcd`) can't be copied by ffmpeg ("Could not find tag for codec
  none"), tested. They are rebuilt with `-timecode <start> -write_tmcd on` (MP4/MOV). <start> =
  the source timecode + where the new file really begins (the keyframe at or before the cut start
  when cutting on keyframes). Tested: a cut at 13.333 s that starts on the 12 s keyframe gets
  01:00:12:00. Drop-frame counting is not modelled (estimated).
- Camera/drone data tracks of an unknown kind (e.g. DJI "djmd"/"dbgi") can only be copied into
  MOV (MP4 and MKV refuse them, tested with a timecode track of the same kind). Before an export
  the app asks: save as MOV and keep them (MOV can't hold the cover picture, tested), or leave
  those tracks out. Not tested with a real DJI file (none available).
- Joining loses the cover picture's "attached_pic" flag in the concat demuxer (tested), so the
  cover is copied from the original file with `-disposition attached_pic`.
- Saving: folder + file name (or a Save dialog); when the name is taken → replace it or keep both
  (numbered). "Replace the original": written to a hidden temp file beside it, checked, the
  original moved to the Trash, the new file renamed into place, then its creation and
  modification dates, permissions and extended attributes (Finder tags…) are copied back.
  Tested: dates, permissions and a custom tag were preserved.
- Copy / paste edits: the parts, keep/remove mode, layout and rotation are copied; pasted onto
  another video, or applied to chosen files (e.g. proxies). If the length differs by more than
  max(0.5 s, 0.5 %) the user chooses same times or stretch to fit. Tested on a 320-pixel proxy.
- Timeline tools: Select (A) / Blade (Shift+B, click a part to cut it there), snapping (N) to the
  playhead, part edges and keyframes within 8 px, a sound lane (peaks of the first audio track at
  2000 samples/s, 400 for files over an hour), and the timecode at the playhead (HH:MM:SS:FF).

## Round 3
- Export layout: one joined file (gaps removed) is the default; "Separate files" is the other
  choice, shown as two cards at the top of Export and as a switch under the parts list.
- Camera/drone data in MP4 (`MP4Tracks.swift`): ffmpeg cuts picture/sound/timecode/cover, then the
  app reads the original's data tracks (n-th `trak` = ffprobe stream n), picks the samples whose
  time is in [real start, real start + new file's length) for each piece (real start = the
  keyframe at/before the cut start), and adds them to the new MP4 as tracks with the original's
  sample description (`stsd`), handler and name copied exactly, plus new `stts/stsc/stsz/co64`.
  Sample data goes in a new `mdat` at the end; the old index becomes a `free` box (no other
  offset changes) and the new index is written after it (so the moov is at the end of the file).
  Tested on a real DJI Osmo Action 4 file: DJI meta and DJI dbgi kept; 1097 of 1097 expected
  samples per track, byte-identical to the original's run starting at the 73.07 s keyframe.
- MKV and other formats still can't hold these tracks (the app asks: keep the format or MOV).
- "Apply these cuts to another video…" under the parts list, in the Edits menu and File menu.

## Round 4
- "If a file with that name already exists → Replace it" now also covers a name that points at
  the original: the new file is written beside it, the original goes to the Trash, and the new
  file takes its name, dates, permissions and tags (same as "Replace the original file"). With
  several separate parts, the swap happens after every part is cut (the original is still read
  until then); a second part can't share that name, so it is numbered. Tested both ways.
- D-Log: the log look is in the 10-bit HEVC picture itself plus its colour tags; both are copied
  untouched (checked on a DJI Osmo Action 4 file: Main 10, yuv420p10le, same colour tags).

## Round 5 (matching the original's container details)
- Original's metadata area copied back: after ffmpeg (and the camera-data step), `moov/udta` and the
  moov-level `meta` of the original replace ffmpeg's, byte for byte (DJI: ©dji, dbcm, meta/ilst with
  ©too "DJI OsmoAction4", covr cover, snal/tnal thumbnails, Xtra). Boxes only ffmpeg wrote (chpl
  chapters) are kept. `MP4Tracks.restoreDetails`.
- Cover picture: not passed through ffmpeg when the original keeps it in udta/meta/ilst/covr —
  mapping it made `-avoid_negative_ts make_zero` fail and the video start at 9.009 s (tested on the
  DJI file); it returns with the metadata area instead.
- Timecode track handler: the original's `mdia/hdlr` ("TimeCodeHandler") replaces ffmpeg's.
- Track order: each original track (handler type + sample format) takes the matching new track,
  in the original's order; leftovers (chapter text) go after. Track IDs unchanged.
- Joins: each part gets a `duration` line in the concat list = video start(i) + video length(i) −
  video start(i+1) (concat places file i+1 at start(i) + duration(i), sub_10032302c); without it the
  sound's extra length left a gap (29.92 fps average, measured); with it 30000/1001 exactly.
- Camera data samples: windows use the new file's video length, so samples = video frames
  (1097/1097, 2193/2193 on the DJI file).
- `-copy_unknown` (suggested) was tested: ffmpeg 9.1 still refuses DJI tracks in MP4.
- Dates: "Exactly the original's" (default, like `touch -r`) or "moved on by where the part starts".
