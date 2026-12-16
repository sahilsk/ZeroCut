import Foundation

// MARK: - Time helpers (hh:mm:ss.mmm, and hh.mm.ss.mmm for file names)

enum TimeFmt {
    /// hh:mm:ss.mmm (or hh.mm.ss.mmm for file names)
    static func format(_ secondsIn: Double, fileNameFriendly: Bool = false, showFraction: Bool = true) -> String {
        let total = secondsIn.isFinite ? max(-1e9, min(1e9, secondsIn)) : 0   // ~31 years: never overflows
        let sign = total < 0 ? "-" : ""
        let unitsPerSec = 1000.0
        let totalUnits = (abs(total) * unitsPerSec).rounded()
        let seconds = Int(floor(totalUnits / unitsPerSec + 1e-9))
        let s = seconds % 60
        let m = (seconds / 60) % 60
        let h = seconds / 3600
        let remainder = max(0, Int(totalUnits) - seconds * 1000)
        let delim = fileNameFriendly ? "." : ":"
        var out = "\(sign)\(pad2(h))\(delim)\(pad2(m))\(delim)\(pad2(s))"
        if showFraction { out += String(format: ".%03d", remainder) }
        return out
    }

    static func short(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, seconds) : 0
        let s = Int(total)
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private static func pad2(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }

    /// Accepts "ss", "ss.mmm", "mm:ss(.mmm)", "hh:mm:ss(.mmm)"; comma or dot as decimal point.
    static func parse(_ text: String) -> Double? {
        let str = text.trimmingCharacters(in: .whitespaces)
        guard !str.isEmpty else { return nil }
        var body = str
        var negative = false
        if body.hasPrefix("-") { negative = true; body.removeFirst() }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 1, parts.count <= 3 else { return nil }
        guard let secs = Double(parts[parts.count - 1].replacingOccurrences(of: ",", with: ".")), secs >= 0 else { return nil }
        var total = secs
        if parts.count >= 2 {
            guard let mins = Int(parts[parts.count - 2]), mins >= 0 else { return nil }
            total += Double(mins) * 60
        }
        if parts.count == 3 {
            guard let hrs = Int(parts[0]), hrs >= 0 else { return nil }
            total += Double(hrs) * 3600
        }
        guard total.isFinite, total < 1e9 else { return nil }
        return negative ? -total : total
    }

    static func ff(_ t: Double) -> String { String(format: "%.6f", t.isFinite ? t : 0) }
}

// MARK: - Media info

struct StreamInfo: Identifiable, Equatable, Hashable {
    let index: Int
    var id: Int { index }
    let codecType: String
    let codecName: String
    let codecTag: String
    let width: Int?
    let height: Int?
    let fps: Double?
    let channels: Int?
    let sampleRate: String?
    let language: String?
    let title: String?
    let isAttachedPic: Bool
    let hasBFrames: Int
    let bitRate: Int?
    var timecode: String? = nil
    var startTime: Double? = nil
    var duration: Double? = nil

    var isRealVideo: Bool { codecType == "video" && !isAttachedPic }
    /// A QuickTime timecode track. ffmpeg can't copy it, but rebuilds it from the timecode value.
    var isTimecode: Bool { codecType == "data" && codecTag == "tmcd" }
    /// A data track of a kind ffmpeg doesn't know (camera/drone metadata such as DJI "djmd").
    /// ffmpeg can copy these into MOV files but not into MP4 or MKV.
    var isUnknownData: Bool {
        codecType == "data" && !isTimecode && (codecName.isEmpty || codecName == "unknown" || codecName == "none")
    }

    var kindLabel: String {
        if isAttachedPic { return "Cover picture" }
        if isTimecode { return "Timecode" }
        switch codecType {
        case "video": return "Video"
        case "audio": return "Audio"
        case "subtitle": return "Subtitles"
        case "data": return "Data"
        case "attachment": return "Attachment"
        default: return codecType.capitalized
        }
    }

    var symbol: String {
        if isAttachedPic { return "photo" }
        switch codecType {
        case "video": return "film"
        case "audio": return "waveform"
        case "subtitle": return "captions.bubble"
        case "attachment": return "paperclip"
        default: return "doc"
        }
    }

    var details: String {
        var bits: [String] = [codecName.isEmpty ? (codecTag.isEmpty || codecTag.hasPrefix("[") ? "unknown" : codecTag) : codecName]
        if let tc = timecode, isTimecode || codecType == "video" { bits.append("starts at \(tc)") }
        if let w = width, let h = height, w > 0, h > 0 { bits.append("\(w)×\(h)") }
        if let f = fps, f > 0, codecType == "video", !isAttachedPic { bits.append(String(format: "%.3g fps", f)) }
        if let c = channels, c > 0 { bits.append(c == 1 ? "mono" : c == 2 ? "stereo" : "\(c) ch") }
        if let sr = sampleRate, !sr.isEmpty { bits.append("\(sr) Hz") }
        if let b = bitRate, b > 0 { bits.append("\(b / 1000) kb/s") }
        if let l = language, !l.isEmpty, l != "und" { bits.append(l) }
        if let t = title, !t.isEmpty { bits.append("“\(t)”") }
        return bits.joined(separator: " · ")
    }

    /// The person asked to keep all data attached to a video, so every track is kept by default.
    var keepByDefault: Bool { true }

    /// The common choice (video, audio, attachments, most subtitles), for a button in the Tracks tab.
    var keptByBasicRule: Bool {
        switch codecType {
        case "audio", "attachment", "video": return true
        case "subtitle": return codecName != "dvb_teletext"
        case "data": return codecName == "bin_data" && codecTag == "gpmd"
        default: return false
        }
    }
}

struct ChapterInfo: Equatable, Hashable {
    let start: Double
    let end: Double
    let title: String
}

struct MediaInfo: Equatable {
    let path: String
    let formatName: String
    let formatLongName: String
    let duration: Double?
    let size: Int64?
    let bitRate: Int?
    let streams: [StreamInfo]
    let chapters: [ChapterInfo]
    var formatTimecode: String? = nil
    /// The file's own type tag (MP4/MOV `ftyp` major brand, e.g. "isom", "mp42", "qt  ").
    var majorBrand: String? = nil

    var formats: [String] { formatName.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    var firstVideo: StreamInfo? { streams.first { $0.isRealVideo } }
    /// The timecode of the first frame, from a timecode track or the video's tag.
    var startTimecode: String? {
        streams.first { $0.isTimecode && $0.timecode != nil }?.timecode ?? firstVideo?.timecode ?? formatTimecode
    }
    var fps: Double? { firstVideo?.fps }
    var validDuration: Double? {
        guard let d = duration, d.isFinite, d > 0 else { return nil }
        return d
    }
}

enum JSONValue {
    static func str(_ any: Any?) -> String? {
        if let s = any as? String { return s }
        if let i = any as? Int { return String(i) }
        if let d = any as? Double { return String(d) }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }
    static func dbl(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String, let d = Double(s), d.isFinite { return d }
        return nil
    }
    static func int(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String, let d = Int(s) { return d }
        return nil
    }
    static func rate(_ any: Any?) -> Double? {
        guard let s = str(any) else { return nil }
        let p = s.split(separator: "/")
        if p.count == 2, let a = Double(p[0]), let b = Double(p[1]), b != 0 {
            let v = a / b
            return v.isFinite && v > 0 && v < 1000 ? v : nil
        }
        if let v = Double(s), v.isFinite, v > 0, v < 1000 { return v }
        return nil
    }
}

extension MediaInfo {
    static func parse(path: String, json data: Data) -> MediaInfo? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        guard let format = root["format"] as? [String: Any] else { return nil }
        let rawStreams = root["streams"] as? [[String: Any]] ?? []
        let streams: [StreamInfo] = rawStreams.compactMap { s in
            guard let idx = JSONValue.int(s["index"]) else { return nil }
            let tags = s["tags"] as? [String: Any] ?? [:]
            let disp = s["disposition"] as? [String: Any] ?? [:]
            let fps = JSONValue.rate(s["avg_frame_rate"]) ?? JSONValue.rate(s["r_frame_rate"])
            var info = StreamInfo(
                index: idx,
                codecType: JSONValue.str(s["codec_type"]) ?? "",
                codecName: JSONValue.str(s["codec_name"]) ?? "",
                codecTag: JSONValue.str(s["codec_tag_string"]) ?? "",
                width: JSONValue.int(s["width"]),
                height: JSONValue.int(s["height"]),
                fps: fps,
                channels: JSONValue.int(s["channels"]),
                sampleRate: JSONValue.str(s["sample_rate"]),
                language: JSONValue.str(tags["language"]),
                title: JSONValue.str(tags["title"]) ?? JSONValue.str(tags["handler_name"]),
                isAttachedPic: (JSONValue.int(disp["attached_pic"]) ?? 0) == 1,
                hasBFrames: JSONValue.int(s["has_b_frames"]) ?? 0,
                bitRate: JSONValue.int(s["bit_rate"])
            )
            info.timecode = JSONValue.str(tags["timecode"])
            info.startTime = JSONValue.dbl(s["start_time"])
            info.duration = JSONValue.dbl(s["duration"])
            return info
        }
        let rawChapters = root["chapters"] as? [[String: Any]] ?? []
        let chapters: [ChapterInfo] = rawChapters.compactMap { c in
            guard let st = JSONValue.dbl(c["start_time"]), let en = JSONValue.dbl(c["end_time"]) else { return nil }
            let tags = c["tags"] as? [String: Any] ?? [:]
            return ChapterInfo(start: st, end: en, title: JSONValue.str(tags["title"]) ?? "")
        }
        let size: Int64? = JSONValue.str(format["size"]).flatMap { Int64($0) }
        let formatTags = format["tags"] as? [String: Any] ?? [:]
        var media = MediaInfo(
            path: path,
            formatName: JSONValue.str(format["format_name"]) ?? "",
            formatLongName: JSONValue.str(format["format_long_name"]) ?? "",
            duration: JSONValue.dbl(format["duration"]),
            size: size,
            bitRate: JSONValue.int(format["bit_rate"]),
            streams: streams.sorted { $0.index < $1.index },
            chapters: chapters
        )
        media.formatTimecode = JSONValue.str(formatTags["timecode"])
        media.majorBrand = JSONValue.str(formatTags["major_brand"])
        return media
    }
}

// MARK: - Output formats

struct OutputFormat: Hashable, Identifiable {
    let id: String   // ffmpeg muxer name
    let label: String
    let ext: String

    static let all: [OutputFormat] = [
        OutputFormat(id: "mp4", label: "MP4", ext: "mp4"),
        OutputFormat(id: "mov", label: "MOV (QuickTime)", ext: "mov"),
        OutputFormat(id: "matroska", label: "MKV (Matroska)", ext: "mkv"),
        OutputFormat(id: "webm", label: "WebM", ext: "webm"),
        OutputFormat(id: "mpegts", label: "MPEG-TS", ext: "ts"),
        OutputFormat(id: "avi", label: "AVI", ext: "avi"),
        OutputFormat(id: "ipod", label: "M4A (audio)", ext: "m4a"),
        OutputFormat(id: "mp3", label: "MP3 (audio)", ext: "mp3"),
        OutputFormat(id: "adts", label: "AAC (audio)", ext: "aac"),
        OutputFormat(id: "flac", label: "FLAC (audio)", ext: "flac"),
        OutputFormat(id: "wav", label: "WAV (audio)", ext: "wav"),
        OutputFormat(id: "ogg", label: "OGG", ext: "ogg"),
        OutputFormat(id: "3gp", label: "3GP", ext: "3gp"),
        OutputFormat(id: "flv", label: "FLV", ext: "flv"),
        OutputFormat(id: "mpeg", label: "MPEG-PS", ext: "mpg"),
    ]

    static func extFor(_ format: String) -> String {
        all.first { $0.id == format }?.ext ?? format
    }
}

enum CutPlanner {
    static let movencFormats: Set<String> = ["3g2", "3gp", "f4v", "ipod", "ismv", "mov", "mp4", "psp"]
    static let matroskaFormats: Set<String> = ["matroska", "webm"]
    static let pcmCodecs: Set<String> = ["pcm_s16le", "pcm_s16be", "pcm_s24le", "pcm_s24be", "pcm_s32le", "pcm_s32be", "pcm_f32le", "pcm_f32be", "pcm_u8", "pcm_bluray", "pcm_dvd"]

    /// Same container as the input (original: getDefaultOutFormat + mapRecommendedDefaultFormat).
    static func defaultFormat(for info: MediaInfo) -> String {
        let ext = (info.path as NSString).pathExtension.lowercased()
        let formats = info.formats
        guard let first = formats.first else {
            return OutputFormat.all.first { $0.ext == ext }?.id ?? "matroska"
        }
        var fmt = first
        if formats.count > 1 {
            if first == "mov" {
                switch ext {
                case "mp4", "m4v": fmt = "mp4"
                case "m4a": fmt = "ipod"
                case "3gp": fmt = "3gp"
                case "3g2": fmt = "3g2"
                case "mov", "qt": fmt = "mov"
                default:
                    // A renamed file (DJI .LRF/.LRV…): go by its own type tag.
                    let brand = (info.majorBrand ?? "").trimmingCharacters(in: .whitespaces).lowercased()
                    fmt = (brand.isEmpty || brand == "qt") ? "mov" : (brand.hasPrefix("3gp") ? "3gp" : "mp4")
                }
            } else if first == "matroska" {
                fmt = ext == "webm" ? "webm" : "matroska"
            }
        }
        if fmt == "aac" { fmt = "adts" }
        if fmt == "mp4" && info.streams.contains(where: { pcmCodecs.contains($0.codecName) }) { fmt = "mov" }
        return fmt
    }

    /// Original getOutFileExtension: keep the input's extension unless the format changed.
    static func outExtension(inputPath: String, format: String, defaultFormat: String) -> String {
        let inExt = (inputPath as NSString).pathExtension
        if format == defaultFormat && !inExt.isEmpty {
            if !(format == "mov" && inExt.lowercased() != "mov") { return "." + inExt }
        }
        return "." + OutputFormat.extFor(format)
    }

    static func perStreamFlags(stream: StreamInfo, outIndex: Int, outFormat: String) -> [String] {
        let c = "-c:\(outIndex)"
        switch stream.codecType {
        case "subtitle":
            if movencFormats.contains(outFormat) && !["dvb_subtitle", "mov_text"].contains(stream.codecName) { return [c, "mov_text"] }
            if outFormat == "matroska" && stream.codecName == "mov_text" { return [c, "srt"] }
            if outFormat == "webm" && stream.codecName != "webvtt" { return [c, "webvtt"] }
            return [c, "copy"]
        case "audio":
            if stream.codecName == "pcm_bluray" && outFormat != "mpegts" { return [c, "pcm_s24le"] }
            if stream.codecName == "pcm_dvd" && ["matroska", "mov"].contains(outFormat) { return [c, "pcm_s32le"] }
            return [c, "copy"]
        default:
            return [c, "copy"]
        }
    }

    struct CutOptions {
        var keyframeCut = true
        var avoidNegativeTs = "make_zero"
        var keepMetadata = true
        var keepChapters = true
        var fastStart = true
        var outFormat = "mp4"
        var adjustStartFrames = 0
        var adjustEndFrames = 0
        var rotation = 0   // degrees clockwise, metadata only
        /// Timecode of the new file's first frame (already moved forward by the cut start).
        var timecode: String? = nil
        /// Leave cover pictures out of ffmpeg's work: mapping one breaks "start at zero" (the video
        /// would start 9 s late on a DJI file, tested); the cover comes back with the original's
        /// metadata area (MP4Tracks.restoreDetails).
        var skipCover = false
    }

    /// Moves an "HH:MM:SS:FF" (or ";FF" drop-frame) timecode forward by a number of seconds.
    /// Drop-frame counting isn't modelled: the frame count uses the rounded frame rate.
    static func shiftTimecode(_ tc: String, by seconds: Double, fps: Double) -> String? {
        let sep: Character = tc.contains(";") ? ";" : ":"
        let parts = tc.split(whereSeparator: { $0 == ":" || $0 == ";" || $0 == "." }).compactMap { Int($0) }
        guard parts.count == 4, fps > 0, seconds.isFinite else { return nil }
        let rate = Int(fps.rounded())
        guard rate > 0 else { return nil }
        var frames = ((parts[0] * 60 + parts[1]) * 60 + parts[2]) * rate + parts[3]
        frames += Int((seconds * fps).rounded())
        let day = 24 * 3600 * rate
        frames = ((frames % day) + day) % day
        let f = frames % rate, totalS = frames / rate
        func two(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        return two(totalS / 3600) + ":" + two((totalS / 60) % 60) + ":" + two(totalS % 60) + String(sep) + two(f)
    }

    static func timecodeArgs(_ tc: String?, format: String) -> [String] {
        guard let tc, movencFormats.contains(format) else { return [] }
        return ["-timecode", tc, "-write_tmcd", "on"]
    }

    static func segmentArgs(info: MediaInfo, keep: [Int], from: Double, to: Double, opts: CutOptions, outPath: String) -> [String] {
        let frameDur = 1.0 / (info.fps ?? 30)
        let cuttingStart = from > 0
        let cuttingEnd: Bool = {
            guard let d = info.validDuration else { return true }
            return to < d
        }()
        let fromAdj = max(0, from + Double(opts.adjustStartFrames) * frameDur)
        let toAdj = to + Double(opts.adjustEndFrames) * frameDur
        let cutDuration = max(toAdj - fromAdj, frameDur)
        // Timecode tracks can't be copied; ffmpeg rebuilds them from -timecode below.
        let keptStreams = keep.compactMap { id in info.streams.first { $0.index == id } }.filter { !$0.isTimecode && !(opts.skipCover && $0.isAttachedPic) }

        var seekComp = 0.0
        if opts.keyframeCut && cuttingStart && fromAdj > 0,
           info.formats.contains(where: { matroskaFormats.contains($0) }),
           info.streams.contains(where: { $0.hasBFrames > 0 }) {
            seekComp = 3.0 / 23.0 + 0.001
        }

        var args = ["-hide_banner", "-nostdin", "-progress", "pipe:1", "-nostats"]
        if opts.rotation % 360 != 0 {
            args += ["-display_rotation:v:0", String((360 - (opts.rotation % 360)) % 360)]
        }
        let ss: [String] = cuttingStart ? ["-ss", TimeFmt.ff(fromAdj + seekComp)] : []
        if opts.keyframeCut {
            args += ss
            if seekComp > 0 { args += ["-itsoffset", TimeFmt.ff(seekComp)] }
            args += ["-i", info.path]
        } else {
            args += ["-i", info.path]
            args += ss
        }
        if cuttingEnd { args += ["-t", TimeFmt.ff(cutDuration)] }

        if cuttingStart && opts.keyframeCut && !opts.avoidNegativeTs.isEmpty {
            var ant = opts.avoidNegativeTs
            if (ant == "make_zero" || ant == "make_non_negative") && keptStreams.contains(where: { $0.isAttachedPic }) { ant = "auto" }
            args += ["-avoid_negative_ts", ant]
        }
        if cuttingStart && !opts.keyframeCut && !keptStreams.isEmpty && keptStreams.allSatisfy({ $0.codecType == "audio" || $0.isAttachedPic }) {
            args += ["-copyinkf"]
        }
        for (n, s) in keptStreams.enumerated() {
            args += ["-map", "0:\(s.index)"]
            args += perStreamFlags(stream: s, outIndex: n, outFormat: opts.outFormat)
        }
        args += ["-map_metadata", opts.keepMetadata ? "0" : "-1"]
        if !opts.keepChapters { args += ["-map_chapters", "-1"] }
        if keep.contains(where: { id in info.streams.first { $0.index == id }?.isTimecode == true }) || info.firstVideo?.timecode != nil {
            args += timecodeArgs(opts.timecode, format: opts.outFormat)
        }
        args += containerFlags(format: opts.outFormat, fastStart: opts.fastStart)
        args += ["-ignore_unknown", "-f", opts.outFormat, "-y", outPath]
        return args
    }

    static func containerFlags(format: String, fastStart: Bool) -> [String] {
        if movencFormats.contains(format) { return fastStart ? ["-movflags", "+faststart"] : [] }
        if matroskaFormats.contains(format) { return ["-default_mode", "infer_no_subs"] }
        return []
    }

    static func concatListText(_ paths: [String], durations: [Double?] = []) -> String {
        paths.enumerated().map { i, p in
            let abs = (p as NSString).standardizingPath
            var line = "file 'file:\(abs.replacingOccurrences(of: "'", with: "'\\''"))'"
            if i < durations.count, let d = durations[i], d > 0 { line += "\nduration \(TimeFmt.ff(d))" }
            return line
        }.joined(separator: "\n") + "\n"
    }

    /// How long each part lasts in a join so the picture runs on without a gap. The join tool puts
    /// file i+1 at start(i) + duration(i) (ffmpeg's concat demuxer); a part's video can start
    /// a moment after its sound (0.016 s on a DJI clip), so duration(i) =
    /// video start(i) + video length(i) − video start(i+1). The last part keeps its own length.
    static func seamlessDurations(_ parts: [MediaInfo]) -> [Double?] {
        parts.enumerated().map { i, p in
            guard i + 1 < parts.count, let v = p.firstVideo, let len = v.duration,
                  let next = parts[i + 1].firstVideo else { return nil }
            let d = (v.startTime ?? 0) + len - (next.startTime ?? 0)
            return d > 0 ? d : nil
        }
    }

    static func chaptersText(_ chapters: [ChapterInfo]) -> String {
        var out = ";FFMETADATA1\n"
        for (i, c) in chapters.enumerated() {
            let title = (c.title.isEmpty ? "Chapter \(i + 1)" : c.title)
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "=", with: "\\=")
                .replacingOccurrences(of: ";", with: "\\;")
                .replacingOccurrences(of: "#", with: "\\#")
                .replacingOccurrences(of: "\n", with: " ")
            out += "[CHAPTER]\nTIMEBASE=1/1000\nSTART=\(Int((c.start * 1000).rounded()))\nEND=\(Int((c.end * 1000).rounded()))\ntitle=\(title)\n"
        }
        return out
    }

    /// streamIndices: which streams of the parts to keep. metadataFrom: original file to copy global metadata from.
    static func concatArgs(listFile: String, streamIndices: [Int], metadataFrom: String?, chaptersFile: String?, outFormat: String, fastStart: Bool, outPath: String, exactPackets: Bool = false, timecode: String? = nil,
                           cover: (path: String, index: Int)? = nil) -> [String] {
        var args = ["-hide_banner", "-nostdin", "-progress", "pipe:1", "-nostats",
                    "-f", "concat", "-safe", "0", "-protocol_whitelist", "file,pipe,fd"]
        // Parts cut from one file share the same codec headers, so the concat demuxer must not
        // re-insert them into keyframes: that keeps every packet byte-identical to the source.
        if exactPackets { args += ["-auto_convert", "0"] }
        args += ["-i", listFile]
        var nextInput = 1
        var metaIndex: Int?
        if let m = metadataFrom { args += ["-i", m]; metaIndex = nextInput; nextInput += 1 }
        var chapIndex: Int?
        if let c = chaptersFile { args += ["-f", "ffmetadata", "-i", c]; chapIndex = nextInput; nextInput += 1 }
        // The concat demuxer loses the "cover picture" flag, so the cover is taken from the original.
        var coverInput: Int?
        if let c = cover { args += ["-i", c.path]; coverInput = nextInput; nextInput += 1 }
        for (n, idx) in streamIndices.enumerated() {
            args += ["-map", "0:\(idx)", "-c:\(n)", "copy"]
        }
        if let ci = coverInput, let c = cover {
            let n = streamIndices.count
            args += ["-map", "\(ci):\(c.index)", "-c:\(n)", "copy", "-disposition:\(n)", "attached_pic"]
        }
        if let mi = metaIndex { args += ["-map_metadata", String(mi)] }
        if let ci = chapIndex { args += ["-map_chapters", String(ci)] }
        args += timecodeArgs(timecode, format: outFormat)
        args += containerFlags(format: outFormat, fastStart: fastStart)
        args += ["-ignore_unknown", "-f", outFormat, "-y", outPath]
        return args
    }

    /// Fill the original's file-name template variables.
    static func fileName(template: String, inputPath: String, from: Double, to: Double, segSuffix: String,
                         ext: String, segNum: Int, label: String, epochMs: Int64) -> String {
        let base = ((inputPath as NSString).lastPathComponent as NSString).deletingPathExtension
        var out = template
        let vars: [String: String] = [
            "FILENAME": base,
            "CUT_FROM": TimeFmt.format(from, fileNameFriendly: true),
            "CUT_TO": TimeFmt.format(to, fileNameFriendly: true),
            "CUT_DURATION": TimeFmt.format(max(0, to - from), fileNameFriendly: true),
            "SEG_SUFFIX": segSuffix,
            "EXT": ext,
            "SEG_NUM": String(segNum),
            "SEG_LABEL": sanitize(label),
            "EPOCH_MS": String(epochMs),
        ]
        for (k, v) in vars { out = out.replacingOccurrences(of: "${\(k)}", with: v) }
        out = sanitize(out)
        if out.trimmingCharacters(in: .whitespaces).isEmpty { out = "\(base)-cut\(ext)" }
        if !out.lowercased().hasSuffix(ext.lowercased()) && !ext.isEmpty { out += ext }
        return out
    }

    static func sanitize(_ s: String) -> String {
        var r = s
        for ch in ["/", ":", "\\", "\0", "\n", "\r", "\t"] { r = r.replacingOccurrences(of: ch, with: "_") }
        while r.hasPrefix(".") { r.removeFirst() }
        return String(r.prefix(200))
    }

    /// Parts of [0, duration] not covered by `ranges` (the "remove marked parts" mode).
    static func invert(_ ranges: [(Double, Double)], duration: Double) -> [(Double, Double)] {
        var cleaned: [(Double, Double)] = []
        for r in ranges {
            let lo: Double = max(0, min(r.0, r.1))
            let hi: Double = min(duration, max(r.0, r.1))
            if hi > lo { cleaned.append((lo, hi)) }
        }
        let sorted = cleaned.sorted { a, b in a.0 < b.0 }
        var merged: [(Double, Double)] = []
        for r in sorted {
            if let last = merged.last, r.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, r.1)
            } else {
                merged.append(r)
            }
        }
        var gaps: [(Double, Double)] = []
        var cursor = 0.0
        for r in merged {
            if r.0 - cursor > 0.01 { gaps.append((cursor, r.0)) }
            cursor = max(cursor, r.1)
        }
        if duration - cursor > 0.01 { gaps.append((cursor, duration)) }
        return gaps
    }
}

// MARK: - Running ffmpeg / ffprobe

final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func attach(_ p: Process) {
        lock.lock(); process = p; let c = cancelled; lock.unlock()
        if c, p.isRunning { p.terminate() }
    }

    func cancel() {
        lock.lock(); cancelled = true; let p = process; lock.unlock()
        if let p = p, p.isRunning { p.terminate() }
    }
}

struct RunResult {
    let exitCode: Int32
    let stdout: Data
    let stderr: String
    let launchError: String?
    var ok: Bool { launchError == nil && exitCode == 0 }

    var errorSummary: String {
        if let e = launchError { return e }
        let lines = stderr.split(separator: "\n").map(String.init)
        let interesting = lines.filter {
            let l = $0.lowercased()
            return l.contains("error") || l.contains("invalid") || l.contains("could not") || l.contains("not supported")
                || l.contains("unable") || l.contains("failed") || l.contains("no such")
        }
        let pick = interesting.isEmpty ? Array(lines.suffix(4)) : Array(interesting.suffix(4))
        return pick.joined(separator: "\n")
    }
}

enum Tools {
    static var customFolder: String {
        UserDefaults.standard.string(forKey: "ffmpegFolder") ?? ""
    }

    static func find(_ baseName: String) -> URL? {
        #if os(Windows)
        let name = baseName.hasSuffix(".exe") ? baseName : baseName + ".exe"
        let pathSeparator: Character = ";"
        #else
        let name = baseName
        let pathSeparator: Character = ":"
        #endif
        var candidates: [String] = []
        let custom = customFolder.trimmingCharacters(in: .whitespaces)
        if !custom.isEmpty { candidates.append((custom as NSString).appendingPathComponent(name)) }
        if let res = Bundle.main.resourcePath { candidates.append((res as NSString).appendingPathComponent(name)) }
        let exeDir = (CommandLine.arguments.first.map { ($0 as NSString).deletingLastPathComponent }) ?? ""
        if !exeDir.isEmpty { candidates.append((exeDir as NSString).appendingPathComponent(name)) }
        candidates += ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/opt/local/bin/\(name)", "/usr/bin/\(name)"]
        let env = ProcessInfo.processInfo.environment
        if let path = env["PATH"] ?? env["Path"] {
            candidates += path.split(separator: pathSeparator).map { ("\($0)" as NSString).appendingPathComponent(name) }
        }
        let fm = FileManager.default
        for c in candidates where fm.isExecutableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        return nil
    }

    /// Runs a program to the end. onStdoutLine gets each stdout line as it arrives.
    static func run(_ exe: URL, _ args: [String], cancel: CancelToken? = nil, onStdoutLine: ((String) -> Void)? = nil) async -> RunResult {
        await withCheckedContinuation { (cont: CheckedContinuation<RunResult, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: runBlocking(exe, args, cancel: cancel, onStdoutLine: onStdoutLine))
            }
        }
    }

    static func runBlocking(_ exe: URL, _ args: [String], cancel: CancelToken?, onStdoutLine: ((String) -> Void)?) -> RunResult {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice
        if cancel?.isCancelled == true {
            return RunResult(exitCode: -1, stdout: Data(), stderr: "", launchError: "Cancelled")
        }
        do { try p.run() } catch {
            return RunResult(exitCode: -1, stdout: Data(), stderr: "", launchError: "Could not start \(exe.lastPathComponent): \(error.localizedDescription)")
        }
        cancel?.attach(p)
        let group = DispatchGroup()
        let lock = NSLock()
        var outData = Data()
        var errData = Data()
        let maxErr = 4 * 1024 * 1024
        group.enter()
        DispatchQueue.global().async {
            let h = outPipe.fileHandleForReading
            var pending = Data()
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                lock.lock(); outData.append(chunk); lock.unlock()
                if let cb = onStdoutLine {
                    pending.append(chunk)
                    while let nl = pending.firstIndex(of: 0x0A) {
                        let lineData = pending[pending.startIndex..<nl]
                        pending.removeSubrange(pending.startIndex...nl)
                        if let line = String(data: lineData, encoding: .utf8) { cb(line) }
                    }
                }
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            let h = errPipe.fileHandleForReading
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                lock.lock()
                errData.append(chunk)
                if errData.count > maxErr { errData = errData.suffix(maxErr / 2) }
                lock.unlock()
            }
            group.leave()
        }
        p.waitUntilExit()
        group.wait()
        let cancelled = cancel?.isCancelled == true
        return RunResult(exitCode: p.terminationStatus, stdout: outData,
                         stderr: String(decoding: errData, as: UTF8.self),
                         launchError: cancelled ? "Cancelled" : nil)
    }

    static func commandLine(_ exe: String, _ args: [String]) -> String {
        ([exe] + args).map { a in
            if a.isEmpty { return "''" }
            let safe = a.allSatisfy { $0.isLetter || $0.isNumber || "-_./:=+,%@".contains($0) }
            return safe ? a : "'" + a.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    static func probe(_ path: String) async -> Result<MediaInfo, AppError> {
        guard let ffprobe = find("ffprobe") else { return .failure(.toolsMissing) }
        let r = await run(ffprobe, ["-v", "error", "-of", "json", "-show_chapters", "-show_format", "-show_entries", "stream", "-i", path, "-hide_banner"])
        guard r.ok else { return .failure(.message("This file could not be read as a video or audio file.\n\(r.errorSummary)")) }
        guard let info = MediaInfo.parse(path: path, json: r.stdout) else { return .failure(.message("The file's details could not be understood.")) }
        return .success(info)
    }

    /// MD5 of each stream's codec header ("extradata"), by stream index. Empty string = no header.
    static func headerHashes(_ path: String) async -> [Int: String] {
        guard let ffprobe = find("ffprobe") else { return [:] }
        let r = await run(ffprobe, ["-v", "error", "-show_data_hash", "MD5", "-show_entries", "stream=index,extradata_hash", "-of", "csv=p=0", path])
        var out: [Int: String] = [:]
        for line in String(decoding: r.stdout, as: UTF8.self).split(separator: "\n") {
            let cols = line.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            guard let idx = Int(cols.first ?? "") else { continue }
            out[idx] = cols.count > 1 ? String(cols[1]) : ""
        }
        return out
    }

    /// Keyframe times of one video stream (packets flagged "K").
    static func keyframes(path: String, streamIndex: Int, cancel: CancelToken?) async -> [Double] {
        guard let ffprobe = find("ffprobe") else { return [] }
        let r = await run(ffprobe, ["-v", "error", "-show_packets", "-select_streams", String(streamIndex),
                                    "-show_entries", "packet=pts_time,flags", "-of", "csv=print_section=0", path], cancel: cancel)
        guard r.exitCode == 0 || !r.stdout.isEmpty else { return [] }
        var times: [Double] = []
        let text = String(decoding: r.stdout, as: UTF8.self)
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts[1].first == "K", let t = Double(parts[0]), t.isFinite else { continue }
            times.append(t)
        }
        times.sort()
        return times
    }
}

enum AppError: Error, Equatable {
    case toolsMissing
    case message(String)

    var text: String {
        switch self {
        case .toolsMissing:
            return "The video tools (ffmpeg and ffprobe) were not found. Install them (for example with Homebrew: brew install ffmpeg) or choose their folder in Settings."
        case .message(let m): return m
        }
    }
}
