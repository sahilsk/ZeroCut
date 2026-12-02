// zerocut-cli: cut videos without re-encoding, from a terminal (macOS, Linux, Windows).
// It uses the same engine as the ZeroCut app (ZeroCutCore) and needs ffmpeg and ffprobe.
import Foundation
@testable import ZeroCutCore

let usage = """
zerocut-cli — cut videos without re-encoding (needs ffmpeg and ffprobe)

USAGE
  zerocut-cli info <video>
  zerocut-cli cut <video> --keep <from>-<to> [--keep <from>-<to> …] [options]
  zerocut-cli cut <video> --remove <from>-<to> [--remove …] [options]
  zerocut-cli join <video> <video> […] -o <output>

TIMES
  seconds (12.5), mm:ss (1:30) or hh:mm:ss.mmm (00:01:30.250)

CUT OPTIONS
  --separate          write one file per part (default: one file, gaps removed)
  -o, --output FILE   output file (one file) — default: <name>-cut.<ext> next to the input
  --out-dir DIR       folder for the new files (default: the input's folder)
  --exact-start       start exactly at <from> instead of the keyframe before it
  --format NAME       ffmpeg muxer to write (mp4, mov, matroska…; default: same as the input)
  --overwrite         replace an existing output file (never the input)
  --no-details        don't copy the original's file details (encoder name, maker tags, thumbnails)
  --dates offset      dates = original's + where the part starts (default: exactly the original's)

Every track is kept and copied exactly. MP4 camera data tracks (for example DJI telemetry) are
copied in after ffmpeg, as ffmpeg can't write them.
"""

struct CLIError: Error, CustomStringConvertible { let description: String }

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8) ?? Data())
    exit(1)
}

func say(_ msg: String) { print(msg); fflush(stdout) }

func probe(_ path: String) throws -> MediaInfo {
    guard let ffprobe = Tools.find("ffprobe") else { throw CLIError(description: AppError.toolsMissing.text) }
    let r = Tools.runBlocking(ffprobe, ["-v", "error", "-of", "json", "-show_chapters", "-show_format", "-show_entries", "stream", "-i", path],
                              cancel: nil, onStdoutLine: nil)
    guard r.ok, let info = MediaInfo.parse(path: path, json: r.stdout) else {
        throw CLIError(description: "Can't read \(path) as a video or audio file.\n\(r.errorSummary)")
    }
    return info
}

func keyframes(_ info: MediaInfo) -> [Double] {
    guard let ffprobe = Tools.find("ffprobe"), let v = info.firstVideo else { return [] }
    let r = Tools.runBlocking(ffprobe, ["-v", "error", "-show_packets", "-select_streams", String(v.index),
                                        "-show_entries", "packet=pts_time,flags", "-of", "csv=print_section=0", info.path],
                              cancel: nil, onStdoutLine: nil)
    return String(decoding: r.stdout, as: UTF8.self).split(separator: "\n").compactMap { line -> Double? in
        let p = line.split(separator: ",", omittingEmptySubsequences: false)
        guard p.count >= 2, p[1].first == "K" else { return nil }
        return Double(p[0])
    }.sorted()
}

func parseRange(_ s: String) throws -> (Double, Double) {
    // "a-b": split on the last "-" that isn't a leading sign
    guard let dash = s.dropFirst().lastIndex(of: "-") else { throw CLIError(description: "A part must look like from-to, e.g. 1:05-2:30 (got \(s))") }
    guard let a = TimeFmt.parse(String(s[..<dash])), let b = TimeFmt.parse(String(s[s.index(after: dash)...])), b > a else {
        throw CLIError(description: "Can't read the part \(s): times must be like 12.5, 1:30 or 00:01:30.250, and from < to")
    }
    return (a, b)
}

func copyDates(from src: String, to dst: String, offset: Double) {
    guard let a = try? FileManager.default.attributesOfItem(atPath: src) else { return }
    var set: [FileAttributeKey: Any] = [:]
    if let m = a[.modificationDate] as? Date { set[.modificationDate] = m.addingTimeInterval(offset) }
    if let c = a[.creationDate] as? Date { set[.creationDate] = c.addingTimeInterval(offset) }
    try? FileManager.default.setAttributes(set, ofItemAtPath: dst)
}

func freePath(_ path: String, overwrite: Bool, input: String) -> String {
    let same = { (a: String, b: String) in (a as NSString).standardizingPath.lowercased() == (b as NSString).standardizingPath.lowercased() }
    if overwrite && !same(path, input) { return path }
    var c = path, n = 2
    let ext = (path as NSString).pathExtension, base = (path as NSString).deletingPathExtension
    while FileManager.default.fileExists(atPath: c) || same(c, input) { c = "\(base)-\(n)" + (ext.isEmpty ? "" : ".\(ext)"); n += 1 }
    return c
}

func runFF(_ args: [String]) throws {
    guard let ffmpeg = Tools.find("ffmpeg") else { throw CLIError(description: AppError.toolsMissing.text) }
    let r = Tools.runBlocking(ffmpeg, args, cancel: nil, onStdoutLine: nil)
    if !r.ok { throw CLIError(description: "ffmpeg failed: \(r.errorSummary)") }
}

func info(_ path: String) throws {
    let i = try probe(path)
    say("\((path as NSString).lastPathComponent): \(i.formatLongName.isEmpty ? i.formatName : i.formatLongName), \(TimeFmt.format(i.validDuration ?? 0))")
    if let tc = i.startTimecode { say("timecode at the start: \(tc)") }
    for s in i.streams { say("  track \(s.index) \(s.kindLabel): \(s.details)") }
    let k = keyframes(i)
    if !k.isEmpty { say("keyframes: \(k.count), first ones at " + k.prefix(8).map { String(format: "%.3f", $0) }.joined(separator: ", ")) }
}

func cut(_ args: [String]) throws {
    var input: String?
    var keep: [(Double, Double)] = [], remove: [(Double, Double)] = []
    var separate = false, exactStart = false, overwrite = false, details = true, offsetDates = false
    var output: String?, outDir: String?, format: String?
    var it = args.makeIterator()
    while let a = it.next() {
        switch a {
        case "--keep": guard let v = it.next() else { throw CLIError(description: "--keep needs from-to") }; keep.append(try parseRange(v))
        case "--remove": guard let v = it.next() else { throw CLIError(description: "--remove needs from-to") }; remove.append(try parseRange(v))
        case "--separate": separate = true
        case "--exact-start": exactStart = true
        case "--overwrite": overwrite = true
        case "--no-details": details = false
        case "--dates": offsetDates = (it.next() == "offset")
        case "-o", "--output": output = it.next()
        case "--out-dir": outDir = it.next()
        case "--format": format = it.next()
        default:
            if a.hasPrefix("-") { throw CLIError(description: "Unknown option \(a)\n\n\(usage)") }
            input = a
        }
    }
    guard let inPath = input else { throw CLIError(description: usage) }
    let info = try probe(inPath)
    let dur = info.validDuration ?? 0
    var ranges = keep
    if !remove.isEmpty { ranges = CutPlanner.invert(remove, duration: dur) }
    ranges = ranges.map { (max(0, $0.0), dur > 0 ? min(dur, $0.1) : $0.1) }.filter { $0.1 - $0.0 > 0.001 }
    guard !ranges.isEmpty else { throw CLIError(description: "Nothing to write: give --keep or --remove parts inside the video (\(TimeFmt.format(dur)) long).") }

    let fmt = format ?? CutPlanner.defaultFormat(for: info)
    let ext = CutPlanner.outExtension(inputPath: inPath, format: fmt, defaultFormat: CutPlanner.defaultFormat(for: info))
    let dir = outDir ?? (inPath as NSString).deletingLastPathComponent
    let movFamily = CutPlanner.movencFormats.contains(fmt)
    let restore = details && movFamily && info.formats.contains("mov")
    let dataTracks = (movFamily && fmt != "mov") ? info.streams.filter { $0.isUnknownData }.map { $0.index } : []
    let dropped = (!movFamily) ? info.streams.filter { $0.isUnknownData }.count : 0
    let streams = info.streams.filter { !(dataTracks.contains($0.index)) && !(!movFamily && $0.isUnknownData) }.map { $0.index }
    let keys = exactStart ? [] : keyframes(info)
    let realStart: (Double) -> Double = { f in f <= 0 ? 0 : (exactStart ? f : (keys.last { $0 <= f + 1e-6 } ?? f)) }

    var opts = CutPlanner.CutOptions()
    opts.keyframeCut = !exactStart
    opts.outFormat = fmt
    opts.skipCover = restore && MP4Tracks.hasCoverInMetadata(inPath)
    let base = ((inPath as NSString).lastPathComponent as NSString).deletingPathExtension
    let join = !separate && ranges.count > 1
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zerocut-cli-\(UUID().uuidString)")
    if join { try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true) }
    defer { if join { try? FileManager.default.removeItem(at: tmp) } }

    var parts: [String] = [], pieces: [(start: Double, length: Double)] = [], partInfos: [MediaInfo] = []
    for (i, r) in ranges.enumerated() {
        let name: String
        if !join && ranges.count == 1, let o = output { name = o }
        else { name = (dir as NSString).appendingPathComponent("\(base)-\(TimeFmt.format(r.0, fileNameFriendly: true))-\(TimeFmt.format(r.1, fileNameFriendly: true))\(ext)") }
        let out = join ? tmp.appendingPathComponent("part\(i)\(ext)").path : freePath(name, overwrite: overwrite, input: inPath)
        var o = opts
        o.timecode = info.startTimecode.flatMap { CutPlanner.shiftTimecode($0, by: realStart(r.0), fps: info.fps ?? 30) }
        say("cutting \(TimeFmt.format(r.0)) → \(TimeFmt.format(r.1))…")
        try runFF(CutPlanner.segmentArgs(info: info, keep: streams, from: r.0, to: r.1, opts: o, outPath: out))
        let pi = try probe(out)
        let len = pi.firstVideo?.duration ?? pi.validDuration ?? (r.1 - r.0)
        pieces.append((realStart(r.0), len)); partInfos.append(pi); parts.append(out)
        if !join {
            if !dataTracks.isEmpty { try MP4Tracks.embed(from: inPath, ordinals: dataTracks, pieces: [(realStart(r.0), len)], into: out) }
            if restore { try MP4Tracks.restoreDetails(from: inPath, into: out) }
            copyDates(from: inPath, to: out, offset: offsetDates ? r.0 : 0)
            say("wrote \(out)")
        }
    }
    if join {
        let target = freePath(output ?? (dir as NSString).appendingPathComponent("\(base)-cut\(ext)"), overwrite: overwrite, input: inPath)
        let list = tmp.appendingPathComponent("list.txt")
        try CutPlanner.concatListText(parts, durations: CutPlanner.seamlessDurations(partInfos)).write(to: list, atomically: true, encoding: .utf8)
        let idx = (partInfos.first?.streams ?? []).filter { !$0.isTimecode && !$0.isAttachedPic }.map { $0.index }
        let cover = opts.skipCover ? nil : info.streams.first { $0.isAttachedPic }.map { (path: inPath, index: $0.index) }
        say("joining \(parts.count) parts…")
        try runFF(CutPlanner.concatArgs(listFile: list.path, streamIndices: idx, metadataFrom: inPath, chaptersFile: nil, outFormat: fmt,
                                        fastStart: true, outPath: target, exactPackets: true,
                                        timecode: info.startTimecode.flatMap { CutPlanner.shiftTimecode($0, by: pieces.first?.start ?? 0, fps: info.fps ?? 30) },
                                        cover: cover))
        if !dataTracks.isEmpty { try MP4Tracks.embed(from: inPath, ordinals: dataTracks, pieces: pieces, into: target) }
        if restore { try MP4Tracks.restoreDetails(from: inPath, into: target) }
        copyDates(from: inPath, to: target, offset: offsetDates ? ranges[0].0 : 0)
        say("wrote \(target)")
    }
    if dropped > 0 { say("note: \(dropped) camera data track(s) left out — \(fmt) can't hold them (MP4 and MOV can)") }
}

func joinFiles(_ args: [String]) throws {
    var files: [String] = [], output: String?
    var it = args.makeIterator()
    while let a = it.next() { if a == "-o" || a == "--output" { output = it.next() } else { files.append(a) } }
    guard files.count >= 2, let out = output else { throw CLIError(description: "join needs at least two videos and -o <output>") }
    let infos = try files.map(probe)
    let first = infos[0]
    let fmt = CutPlanner.defaultFormat(for: first)
    let restore = CutPlanner.movencFormats.contains(fmt) && first.formats.contains("mov")
    let keep = first.streams.filter { !$0.isTimecode && !$0.isAttachedPic && !($0.isUnknownData && fmt != "mov") }.map { $0.index }
    let list = FileManager.default.temporaryDirectory.appendingPathComponent("zerocut-cli-join-\(UUID().uuidString).txt")
    defer { try? FileManager.default.removeItem(at: list) }
    try CutPlanner.concatListText(files, durations: CutPlanner.seamlessDurations(infos)).write(to: list, atomically: true, encoding: .utf8)
    let cover = (restore && MP4Tracks.hasCoverInMetadata(first.path)) ? nil : first.streams.first { $0.isAttachedPic }.map { (path: first.path, index: $0.index) }
    try runFF(CutPlanner.concatArgs(listFile: list.path, streamIndices: keep, metadataFrom: first.path, chaptersFile: nil, outFormat: fmt,
                                    fastStart: true, outPath: out, timecode: first.startTimecode, cover: cover))
    if restore { try MP4Tracks.restoreDetails(from: first.path, into: out) }
    say("wrote \(out)")
}

var argv = Array(CommandLine.arguments.dropFirst())
guard let command = argv.first else { print(usage); exit(0) }
argv.removeFirst()
do {
    switch command {
    case "info": guard let f = argv.first else { fail(usage) }; try info(f)
    case "cut": try cut(argv)
    case "join": try joinFiles(argv)
    case "-h", "--help", "help": print(usage)
    default: fail("Unknown command \(command)\n\n\(usage)")
    }
} catch {
    fail("\(error)")
}
