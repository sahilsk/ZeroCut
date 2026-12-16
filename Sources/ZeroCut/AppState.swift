#if os(macOS)
@testable import ZeroCutCore
import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct Segment: Identifiable, Codable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var label: String = ""
    var include: Bool = true
    var colorIndex: Int = 0

    var length: Double { max(0, end - start) }
}

struct SavedProject: Codable {
    var version = 1
    var mediaPath: String
    var segments: [Segment]
    var keptStreams: [Int]?
}

/// A copy of the cut operations, to apply to another video (for example a proxy of the same one).
struct EditRecipe: Codable {
    var segments: [Segment]
    var mode: String
    var layout: String
    var rotation: Int
    var sourceName: String
    var sourceDuration: Double
}

struct ExportResult: Identifiable {
    let id = UUID()
    let path: String
    let ok: Bool
    let note: String
}

enum PreviewState: Equatable {
    case none
    case original
    case making(Double)
    case proxy
    case failed(String)
}

enum ExportMode: String, CaseIterable, Identifiable {
    case keep, remove
    var id: String { rawValue }
    var label: String { self == .keep ? "Keep the marked parts" : "Remove the marked parts" }
}

enum OutputLayout: String, CaseIterable, Identifiable {
    case separate, merged
    var id: String { rawValue }
    var label: String { self == .separate ? "A separate file for each part" : "One file, parts joined (gaps removed)" }
}

let segmentPalette: [Color] = [
    Color(red: 0.36, green: 0.62, blue: 0.98), Color(red: 0.98, green: 0.62, blue: 0.27),
    Color(red: 0.45, green: 0.82, blue: 0.47), Color(red: 0.89, green: 0.42, blue: 0.75),
    Color(red: 0.98, green: 0.84, blue: 0.30), Color(red: 0.42, green: 0.86, blue: 0.86),
    Color(red: 0.96, green: 0.45, blue: 0.45), Color(red: 0.70, green: 0.56, blue: 0.98),
]

func segColor(_ i: Int) -> Color { segmentPalette[((i % segmentPalette.count) + segmentPalette.count) % segmentPalette.count] }

private let defaults = UserDefaults.standard

@MainActor
final class AppState: ObservableObject {
    // File
    @Published var fileURL: URL?
    @Published var info: MediaInfo?
    @Published var loading = false
    @Published var loadMessage = ""
    @Published var alertMessage: String? { didSet { if let m = alertMessage { addLog("Message shown: " + m.replacingOccurrences(of: "\n", with: " ")) } } }
    @Published var toast: String?
    @Published var toolsFound = true

    // Player
    let player = AVPlayer()
    @Published var currentTime: Double = 0
    @Published var isPlaying = false
    @Published var playbackRate: Float = 1
    @Published var volume: Float = Float(defaults.object(forKey: "volume") as? Double ?? 0.3) { didSet { player.volume = volume; defaults.set(Double(volume), forKey: "volume") } }
    @Published var muted = false { didSet { player.isMuted = muted } }
    @Published var preview: PreviewState = .none
    @Published var playerDuration: Double = 0

    // Segments
    @Published var segments: [Segment] = [] { didSet { autosave() } }
    @Published var currentID: UUID?
    private var undoStack: [[Segment]] = []
    private var redoStack: [[Segment]] = []
    @Published var canUndo = false
    @Published var canRedo = false

    // Tracks
    @Published var keptStreams: Set<Int> = [] { didSet { autosave() } }

    // Keyframes and thumbnails
    @Published var keyframes: [Double] = []
    @Published var keyframesLoading = false
    @Published var thumbnails: [(Double, NSImage)] = []

    // Timeline tools (Resolve-style)
    enum EditTool: String { case select, blade }
    @Published var tool: EditTool = .select
    @Published var snapping: Bool = defaults.object(forKey: "snapping") as? Bool ?? true { didSet { defaults.set(snapping, forKey: "snapping") } }
    /// Peak level per bucket for the first audio track (0…1), for the sound lane.
    @Published var waveform: [Float] = []

    // Timeline view
    @Published var zoom: Double = 1
    @Published var viewStart: Double = 0

    // Export settings
    @Published var outDir: String = defaults.string(forKey: "outDir") ?? "" { didSet { defaults.set(outDir, forKey: "outDir") } }
    @Published var outFormat: String = ""
    @Published var mode: ExportMode = ExportMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .keep { didSet { defaults.set(mode.rawValue, forKey: "mode") } }
    /// One joined file (gaps removed) is the default; the person didn't want a file per part.
    @Published var layout: OutputLayout = OutputLayout(rawValue: defaults.string(forKey: "layout2") ?? "") ?? .merged { didSet { defaults.set(layout.rawValue, forKey: "layout2") } }
    @Published var keyframeCut: Bool = defaults.object(forKey: "keyframeCut") as? Bool ?? true { didSet { defaults.set(keyframeCut, forKey: "keyframeCut") } }
    @Published var keepMetadata: Bool = defaults.object(forKey: "keepMetadata") as? Bool ?? true { didSet { defaults.set(keepMetadata, forKey: "keepMetadata") } }
    @Published var keepChapters: Bool = defaults.object(forKey: "keepChapters") as? Bool ?? true { didSet { defaults.set(keepChapters, forKey: "keepChapters") } }
    @Published var fastStart: Bool = defaults.object(forKey: "fastStart") as? Bool ?? true { didSet { defaults.set(fastStart, forKey: "fastStart") } }
    @Published var segmentsToChapters: Bool = defaults.object(forKey: "segmentsToChapters") as? Bool ?? false { didSet { defaults.set(segmentsToChapters, forKey: "segmentsToChapters") } }
    @Published var deletePartsAfterMerge: Bool = defaults.object(forKey: "deleteParts") as? Bool ?? true { didSet { defaults.set(deletePartsAfterMerge, forKey: "deleteParts") } }
    @Published var checkOutputs: Bool = defaults.object(forKey: "checkOutputs") as? Bool ?? true { didSet { defaults.set(checkOutputs, forKey: "checkOutputs") } }
    @Published var keepFileDates: Bool = defaults.object(forKey: "keepFileDates") as? Bool ?? true { didSet { defaults.set(keepFileDates, forKey: "keepFileDates") } }
    /// "same": the original's creation and modified dates exactly (like `touch -r`);
    /// "offset": the original's dates moved on by where the part starts.
    @Published var dateMode: String = defaults.string(forKey: "dateMode") ?? "same" { didSet { defaults.set(dateMode, forKey: "dateMode") } }
    /// Put the original's own file details back (encoder name, maker tags, thumbnails, track order).
    @Published var keepOriginalDetails: Bool = defaults.object(forKey: "keepOriginalDetails") as? Bool ?? true { didSet { defaults.set(keepOriginalDetails, forKey: "keepOriginalDetails") } }
    @Published var cutTemplate: String = defaults.string(forKey: "cutTemplate") ?? AppState.defaultCutTemplate { didSet { defaults.set(cutTemplate, forKey: "cutTemplate") } }
    @Published var mergedTemplate: String = defaults.string(forKey: "mergedTemplate") ?? AppState.defaultMergedTemplate { didSet { defaults.set(mergedTemplate, forKey: "mergedTemplate") } }
    @Published var rotation = 0
    @Published var adjustStartFrames = 0
    @Published var adjustEndFrames = 0
    @Published var seekStep: Double = defaults.object(forKey: "seekStep") as? Double ?? 1 { didSet { defaults.set(seekStep, forKey: "seekStep") } }
    @Published var bigSeekStep: Double = defaults.object(forKey: "bigSeekStep") as? Double ?? 10 { didSet { defaults.set(bigSeekStep, forKey: "bigSeekStep") } }
    @Published var ffmpegFolder: String = defaults.string(forKey: "ffmpegFolder") ?? "" { didSet { defaults.set(ffmpegFolder, forKey: "ffmpegFolder"); toolsFound = Tools.find("ffmpeg") != nil && Tools.find("ffprobe") != nil } }

    enum ExistingFile: String, CaseIterable, Identifiable {
        case replace, keepBoth
        var id: String { rawValue }
        var label: String { self == .replace ? "Replace it" : "Keep both (add a number)" }
    }
    @Published var existingPolicy: ExistingFile = ExistingFile(rawValue: defaults.string(forKey: "existingPolicy") ?? "") ?? .keepBoth { didSet { defaults.set(existingPolicy.rawValue, forKey: "existingPolicy") } }
    /// The name typed for a single output file (empty = use the name pattern).
    @Published var saveName = ""
    /// Write the result over the original file (it goes to the Trash first).
    @Published var replaceOriginal = false

    static let defaultCutTemplate = "${FILENAME}-${CUT_FROM}-${CUT_TO}${SEG_SUFFIX}${EXT}"
    static let defaultMergedTemplate = "${FILENAME}-cut-merged-${EPOCH_MS}${EXT}"

    // Export progress
    @Published var exporting = false
    @Published var exportProgress: Double = 0
    @Published var exportStatus = ""
    @Published var exportResults: [ExportResult] = []
    @Published var showExportSheet = false
    @Published var showResults = false
    @Published var showShortcuts = false
    @Published var showLog = false
    @Published var showJoin = false
    @Published var showApplySheet = false
    @Published var showSettings = false
    private var exportCancel: CancelToken?

    // Copied edits
    @Published var copiedEdits: EditRecipe? = {
        guard let d = defaults.data(forKey: "copiedEdits") else { return nil }
        return try? JSONDecoder().decode(EditRecipe.self, from: d)
    }() { didSet { if let c = copiedEdits, let d = try? JSONEncoder().encode(c) { defaults.set(d, forKey: "copiedEdits") } } }

    // Log
    @Published var log: [String] = []

    /// The open video was changed (or moved) on disk after it was opened; the timeline is the old one.
    @Published var changedOnDisk = false
    @Published var changedOnDiskReason = ""
    private var fileStamp: [FileAttributeKey: AnyHashable] = [:]
    private var diskTimer: Timer?

    private static func stamp(_ path: String) -> [FileAttributeKey: AnyHashable] {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return [:] }
        var out: [FileAttributeKey: AnyHashable] = [:]
        for k in [FileAttributeKey.size, .modificationDate, .systemFileNumber] { if let v = a[k] as? AnyHashable { out[k] = v } }
        return out
    }

    func markChangedOnDisk(_ reason: String) {
        changedOnDisk = true
        changedOnDiskReason = reason
    }

    private func checkDisk() {
        guard let path = fileURL?.path, !changedOnDisk, !loading, !exporting, !fileStamp.isEmpty else { return }
        if !FileManager.default.fileExists(atPath: path) {
            markChangedOnDisk("This video was moved or deleted on disk.")
        } else if Self.stamp(path) != fileStamp {
            markChangedOnDisk("This video was changed on disk by another app or an export.")
        }
    }

    /// Reads the video again from disk and starts a fresh timeline for it (only when the person asks).
    func refreshFromDisk() {
        guard let url = fileURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            alertMessage = "The video isn't at \(url.path) any more. Open it from where it is now."
            return
        }
        // The saved cut points belong to the old version of the file.
        try? FileManager.default.removeItem(at: Self.autosaveURL(for: url.path))
        changedOnDisk = false
        changedOnDiskReason = ""
        open(url)
    }

    /// Stops actions that would read the changed file with the old cut points.
    private func blockedByDiskChange() -> Bool {
        guard changedOnDisk else { return false }
        alertMessage = "\(changedOnDiskReason)\n\nThe timeline still shows the old version, so its cut points may not match the file any more. Press Refresh (in the orange bar) to load the video from disk first."
        return true
    }

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var bgCancel: CancelToken?
    private var proxyURL: URL?
    private var loadGeneration = 0
    private var suppressAutosave = false

    init() {
        player.volume = volume
        toolsFound = Tools.find("ffmpeg") != nil && Tools.find("ffprobe") != nil
        diskTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDisk() }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                let s = t.seconds
                if s.isFinite { self.currentTime = max(0, s) }
                self.isPlaying = self.player.rate != 0
                self.followPlayhead()
            }
        }
    }

    // MARK: Derived

    var duration: Double {
        if let d = info?.validDuration { return d }
        return playerDuration > 0 ? playerDuration : 0
    }
    var hasFile: Bool { info != nil }
    var frameDuration: Double { 1.0 / (info?.fps ?? 30) }
    var currentIndex: Int? { segments.firstIndex { $0.id == currentID } }
    var fileName: String { fileURL?.lastPathComponent ?? "" }
    var defaultFormat: String { info.map { CutPlanner.defaultFormat(for: $0) } ?? "mp4" }
    var effectiveFormat: String { outFormat.isEmpty ? defaultFormat : outFormat }

    func note(_ text: String) {
        toast = text
        let stamp = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated { if self.toast == text, Date().timeIntervalSince(stamp) >= 2.9 { self.toast = nil } }
        }
    }

    func addLog(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        log.append("[\(f.string(from: Date()))] \(s)")
        if log.count > 400 { log.removeFirst(log.count - 400) }
        Self.appendToLogFile(s)
    }

    /// Everything the app reports also goes to ~/Library/Logs/ZeroCut/zerocut.log (kept under ~2 MB),
    /// so a diagnostic report shows what happened before a problem.
    nonisolated static func appendToLogFile(_ text: String) {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = lib.appendingPathComponent("Logs/ZeroCut", isDirectory: true)
        let file = dir.appendingPathComponent("zerocut.log")
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size > 2_000_000 {
            let old = dir.appendingPathComponent("zerocut.old.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: file, to: old)
        }
        let f = ISO8601DateFormatter()
        let line = "\(f.string(from: Date())) \(text)\n"
        if let h = FileHandle(forWritingAtPath: file.path) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8) ?? Data()); try? h.close()
        } else {
            try? line.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Opening

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a video or audio file to cut"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { alertMessage = "That file doesn't exist any more."; return }
        guard Tools.find("ffprobe") != nil, Tools.find("ffmpeg") != nil else {
            toolsFound = false
            alertMessage = AppError.toolsMissing.text
            return
        }
        loadGeneration += 1
        let gen = loadGeneration
        bgCancel?.cancel()
        bgCancel = CancelToken()
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
        cleanupProxy()
        loading = true
        loadMessage = "Reading \(url.lastPathComponent)…"
        Task {
            let res = await Tools.probe(url.path)
            guard gen == self.loadGeneration else { return }
            switch res {
            case .failure(let e):
                self.loading = false
                self.alertMessage = e.text
            case .success(let info):
                self.finishOpen(url: url, info: info, gen: gen)
            }
        }
    }

    private func finishOpen(url: URL, info: MediaInfo, gen: Int) {
        suppressAutosave = true
        fileURL = url
        self.info = info
        outFormat = ""
        saveName = ""
        replaceOriginal = false
        keyframes = []
        thumbnails = []
        waveform = []
        zoom = 1
        viewStart = 0
        currentTime = 0
        rotation = 0
        playerDuration = 0
        undoStack = []; redoStack = []; updateUndoFlags()
        let restored = loadAutosave(for: url.path, info: info)
        if !restored {
            keptStreams = Set(info.streams.filter { $0.keepByDefault }.map { $0.index })
            if keptStreams.isEmpty { keptStreams = Set(info.streams.map { $0.index }) }
            let d = info.validDuration ?? 0
            segments = d > 0 ? [Segment(start: 0, end: d, colorIndex: 0)] : []
        }
        currentID = segments.first?.id
        suppressAutosave = false
        loading = false
        addLog("Opened \(url.path) — \(info.formatName), \(TimeFmt.format(info.validDuration ?? 0)), \(info.streams.count) tracks")
        if restored { note("Restored your earlier cut points for this file") }
        fileStamp = Self.stamp(url.path)
        changedOnDisk = false
        changedOnDiskReason = ""
        setupPlayer(url: url, gen: gen)
        if let v = info.firstVideo { loadKeyframes(path: url.path, stream: v.index, gen: gen) }
        if info.streams.contains(where: { $0.codecType == "audio" }) { loadWaveform(path: url.path, duration: info.validDuration ?? 0, gen: gen) }
    }

    private func setupPlayer(url: URL, gen: Int) {
        // The built-in player goes by the file's extension; tell it what renamed MP4/MOV files
        // (DJI .LRF/.LRV proxies…) really are.
        var options: [String: Any] = [:]
        let known = UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .audiovisualContent) ?? false
        if !known, let fmt = info?.formats.first, fmt == "mov" {
            let mime = info?.majorBrand == "qt  " ? "video/quicktime" : "video/mp4"
            if #available(macOS 14.0, *) { options[AVURLAssetOverrideMIMETypeKey] = mime }
            else { options["AVURLAssetOutOfBandMIMETypeKey"] = mime }
        }
        let asset = AVURLAsset(url: url, options: options)
        preview = .none
        Task {
            var playable = false
            do {
                playable = try await asset.load(.isPlayable)
                if playable, info?.firstVideo != nil {
                    let tracks = try await asset.loadTracks(withMediaType: .video)
                    if tracks.isEmpty { playable = false }
                }
            } catch { playable = false }
            guard gen == self.loadGeneration else { return }
            if playable {
                self.attach(asset: asset, isProxy: false, gen: gen)
            } else {
                self.makePreviewCopy(url: url, gen: gen)
            }
        }
    }

    private func attach(asset: AVURLAsset, isProxy: Bool, gen: Int) {
        let item = AVPlayerItem(asset: asset)
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                MainActor.assumeIsolated {
                    guard gen == self.loadGeneration else { return }
                    if item.status == .failed {
                        if !isProxy, let url = self.fileURL { self.makePreviewCopy(url: url, gen: gen) }
                        else { self.preview = .failed(item.error?.localizedDescription ?? "The preview couldn't be played.") }
                    } else if item.status == .readyToPlay {
                        let d = item.duration.seconds
                        if d.isFinite, d > 0 { self.playerDuration = d }
                        if self.segments.isEmpty, self.duration > 0 {
                            self.segments = [Segment(start: 0, end: self.duration)]
                            self.currentID = self.segments.first?.id
                        }
                    }
                }
            }
        }
        player.replaceCurrentItem(with: item)
        player.volume = volume
        player.isMuted = muted
        preview = isProxy ? .proxy : .original
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isPlaying = false }
        }
        makeThumbnails(asset: asset, gen: gen)
    }

    /// Files the built-in player can't show get a small preview copy. Export always uses the original file.
    private func makePreviewCopy(url: URL, gen: Int) {
        guard let ffmpeg = Tools.find("ffmpeg") else { preview = .failed("ffmpeg not found"); return }
        guard info?.firstVideo != nil || info?.streams.contains(where: { $0.codecType == "audio" }) == true else {
            preview = .failed("Nothing to preview in this file."); return
        }
        preview = .making(0)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zerocut-preview-\(UUID().uuidString).mp4")
        let dur = info?.validDuration ?? 0
        let token = bgCancel
        Task {
            let encoders: [[String]] = [
                ["-c:v", "h264_videotoolbox", "-b:v", "3M"],
                ["-c:v", "libx264", "-preset", "veryfast", "-crf", "26"],
                ["-c:v", "mpeg4", "-q:v", "5"],
            ]
            var lastErr = ""
            for enc in encoders {
                var args = ["-hide_banner", "-nostdin", "-progress", "pipe:1", "-nostats", "-i", url.path,
                            "-map", "0:v:0?", "-map", "0:a:0?", "-sn", "-dn"]
                if self.info?.firstVideo != nil { args += ["-vf", "scale=-2:'min(720,ih)'", "-pix_fmt", "yuv420p"] + enc }
                args += ["-c:a", "aac", "-b:a", "160k", "-ac", "2", "-movflags", "+faststart", "-f", "mp4", "-y", tmp.path]
                let r = await Tools.run(ffmpeg, args, cancel: token) { line in
                    guard line.hasPrefix("out_time_us="), dur > 0, let us = Double(line.dropFirst(12)) else { return }
                    let p = min(1, max(0, us / 1_000_000 / dur))
                    DispatchQueue.main.async { MainActor.assumeIsolated { if gen == self.loadGeneration { self.preview = .making(p) } } }
                }
                guard gen == self.loadGeneration else { try? FileManager.default.removeItem(at: tmp); return }
                if r.ok {
                    self.proxyURL = tmp
                    self.addLog("Made a preview copy for playback (export still uses the original file)")
                    self.attach(asset: AVURLAsset(url: tmp), isProxy: true, gen: gen)
                    return
                }
                if token?.isCancelled == true { return }
                lastErr = r.errorSummary
            }
            self.preview = .failed("A preview couldn't be made. You can still cut and export.\n\(lastErr)")
        }
    }

    private func cleanupProxy() {
        if let p = proxyURL { try? FileManager.default.removeItem(at: p) }
        proxyURL = nil
    }

    func shutdown() {
        bgCancel?.cancel()
        exportCancel?.cancel()
        cleanupProxy()
    }

    private func loadKeyframes(path: String, stream: Int, gen: Int) {
        keyframesLoading = true
        let token = bgCancel
        Task {
            let k = await Tools.keyframes(path: path, streamIndex: stream, cancel: token)
            guard gen == self.loadGeneration else { return }
            self.keyframes = k
            self.keyframesLoading = false
        }
    }

    /// Reads the first audio track as a low-rate mono signal and keeps one peak per bucket.
    private func loadWaveform(path: String, duration: Double, gen: Int) {
        guard let ffmpeg = Tools.find("ffmpeg"), duration > 0 else { return }
        let rate = duration > 3600 ? 400 : 2000
        let token = bgCancel
        Task {
            let r = await Tools.run(ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-i", path, "-map", "0:a:0", "-vn", "-sn", "-dn",
                                             "-ac", "1", "-ar", String(rate), "-f", "s16le", "-"], cancel: token)
            guard gen == self.loadGeneration, r.stdout.count >= 2 else { return }
            let buckets = 4000
            let peaks: [Float] = r.stdout.withUnsafeBytes { raw -> [Float] in
                let samples = raw.bindMemory(to: Int16.self)
                let n = samples.count
                guard n > 0 else { return [] }
                let per = max(1, n / buckets)
                var out: [Float] = []
                out.reserveCapacity(n / per + 1)
                var i = 0
                while i < n {
                    var m: Int32 = 0
                    let end = min(n, i + per)
                    for j in i..<end { m = max(m, abs(Int32(Int16(littleEndian: samples[j])))) }
                    out.append(Float(m) / 32768)
                    i = end
                }
                return out
            }
            let top = max(peaks.max() ?? 1, 0.05)
            self.waveform = peaks.map { min(1, $0 / top) }
        }
    }

    /// Snap a time to the playhead, part edges or keyframes when it's within `px` pixels.
    func snapped(_ t: Double, pixelsPerSecond: Double, px: Double = 8, excluding: UUID? = nil, includePlayhead: Bool = true) -> Double {
        guard snapping, pixelsPerSecond > 0 else { return t }
        let tol = px / pixelsPerSecond
        var best = t, bestD = tol
        func consider(_ c: Double) { let d = abs(c - t); if d < bestD { bestD = d; best = c } }
        consider(0); consider(duration)
        if includePlayhead { consider(currentTime) }
        for s in segments where s.id != excluding { consider(s.start); consider(s.end) }
        let i = keyframes.firstIndex { $0 >= t - tol } ?? keyframes.count
        var j = i
        while j < keyframes.count && keyframes[j] <= t + tol { consider(keyframes[j]); j += 1 }
        return best
    }

    /// Blade tool: split the part under a time.
    func blade(at t: Double) {
        guard let i = segments.lastIndex(where: { t > $0.start + 0.01 && t < $0.end - 0.01 }) else { return }
        pushUndo()
        var second = segments[i]
        second.id = UUID()
        second.start = t
        second.colorIndex = nextColor()
        segments[i].end = t
        segments.insert(second, at: i + 1)
        currentID = second.id
    }

    /// The source timecode at the playhead (HH:MM:SS:FF), like an editing suite's big readout.
    var playheadTimecode: String {
        let fps = info?.fps ?? 30
        return CutPlanner.shiftTimecode(info?.startTimecode ?? "00:00:00:00", by: currentTime, fps: fps) ?? TimeFmt.format(currentTime)
    }

    private func makeThumbnails(asset: AVURLAsset, gen: Int) {
        guard info?.firstVideo != nil else { return }
        let d = duration
        guard d > 0 else { return }
        let gen2 = AVAssetImageGenerator(asset: asset)
        gen2.appliesPreferredTrackTransform = true
        gen2.maximumSize = CGSize(width: 192, height: 108)
        gen2.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        gen2.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        let count = 24
        let times = (0..<count).map { i in NSValue(time: CMTime(seconds: d * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)) }
        thumbnails = []
        gen2.generateCGImagesAsynchronously(forTimes: times) { [weak self] requested, image, _, _, _ in
            guard let image else { return }
            let t = requested.seconds
            let ns = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            DispatchQueue.main.async {
                guard let self else { return }
                MainActor.assumeIsolated {
                    guard gen == self.loadGeneration else { return }
                    self.thumbnails.append((t, ns))
                    self.thumbnails.sort { $0.0 < $1.0 }
                }
            }
        }
    }

    // MARK: Playback

    func togglePlay() {
        guard player.currentItem != nil else { return }
        if player.rate != 0 { player.pause(); isPlaying = false }
        else {
            if duration > 0, currentTime >= duration - 0.05 { seek(0) }
            player.rate = playbackRate
            isPlaying = true
        }
    }

    func play() { guard player.currentItem != nil else { return }; player.rate = playbackRate; isPlaying = true }

    func changeRate(faster: Bool, more: Bool = false) {
        let factor: Float = more ? 2 : 1.25
        var r = faster ? playbackRate * factor : playbackRate / factor
        r = min(16, max(0.1, r))
        playbackRate = r
        if isPlaying { player.rate = r }
        note(String(format: "Speed %.2g×", r))
    }

    func seek(_ t: Double) {
        let d = duration
        let target = d > 0 ? min(max(0, t), d) : max(0, t)
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero)
        followPlayhead()
    }

    func seekBy(_ dt: Double) { seek(currentTime + dt) }

    func stepFrame(_ dir: Int) {
        if isPlaying { player.pause(); isPlaying = false }
        seek(currentTime + Double(dir) * frameDuration)
    }

    func seekKeyframe(_ dir: Int) {
        guard !keyframes.isEmpty else {
            note(keyframesLoading ? "Still finding keyframes…" : "No keyframes found in this file")
            return
        }
        let t = currentTime
        if dir < 0 {
            if let k = keyframes.last(where: { $0 < t - 0.001 }) { seek(k) }
        } else {
            if let k = keyframes.first(where: { $0 > t + 0.001 }) { seek(k) }
        }
    }

    func nearestKeyframe(before t: Double) -> Double? { keyframes.last { $0 <= t + 1e-6 } }

    // MARK: Timeline view

    var visibleLength: Double { duration > 0 ? duration / max(1, zoom) : 1 }

    func setZoom(_ z: Double, anchor: Double? = nil) {
        let newZoom = min(max(1, z), 2000)
        let a = anchor ?? currentTime
        let oldLen = visibleLength
        let rel = oldLen > 0 ? (a - viewStart) / oldLen : 0.5
        zoom = newZoom
        viewStart = clampViewStart(a - rel * visibleLength)
    }

    func clampViewStart(_ v: Double) -> Double { min(max(0, v), max(0, duration - visibleLength)) }

    private func followPlayhead() {
        guard zoom > 1 else { viewStart = 0; return }
        let len = visibleLength
        if currentTime < viewStart || currentTime > viewStart + len {
            viewStart = clampViewStart(currentTime - len * 0.1)
        }
    }

    // MARK: Segments

    private func pushUndo() {
        undoStack.append(segments)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        updateUndoFlags()
    }

    private func updateUndoFlags() { canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty }

    func undo() {
        guard let prev = undoStack.popLast() else { note("Nothing to undo"); return }
        redoStack.append(segments)
        segments = prev
        if currentIndex == nil { currentID = segments.first?.id }
        updateUndoFlags()
    }

    func redo() {
        guard let next = redoStack.popLast() else { note("Nothing to redo"); return }
        undoStack.append(segments)
        segments = next
        if currentIndex == nil { currentID = segments.first?.id }
        updateUndoFlags()
    }

    private func nextColor() -> Int { (segments.map { $0.colorIndex }.max() ?? -1) + 1 }

    func segmentAt(_ t: Double) -> Segment? { segments.last { t >= $0.start && t <= $0.end } }

    func selectSegment(_ id: UUID?) { currentID = id }

    func setStart() {
        guard hasFile else { return }
        let t = currentTime
        guard let i = currentIndex else { addSegment(); return }
        if t >= segments[i].end - 0.001 {
            note("The start must be before the end of the part (\(TimeFmt.format(segments[i].end)))")
            return
        }
        pushUndo()
        segments[i].start = t
    }

    func setEnd() {
        guard hasFile else { return }
        let t = currentTime
        guard let i = currentIndex else {
            pushUndo()
            let s = Segment(start: 0, end: max(t, frameDuration), colorIndex: nextColor())
            segments.append(s); currentID = s.id
            return
        }
        if t <= segments[i].start + 0.001 {
            note("The end must be after the start of the part (\(TimeFmt.format(segments[i].start)))")
            return
        }
        pushUndo()
        segments[i].end = min(t, duration > 0 ? duration : t)
    }

    func addSegment() {
        guard hasFile, duration > 0 else { return }
        let t = min(currentTime, max(0, duration - frameDuration))
        // A new part runs 10 s from the playhead; the untouched starting whole-file part is
        // replaced instead of kept.
        let end = max(min(t + 10, duration), t + frameDuration)
        let initial = segments.count == 1 && segments[0].start == 0 && abs(segments[0].end - duration) < 0.001 && segments[0].label.isEmpty
        pushUndo()
        let s = Segment(start: t, end: min(end, duration), colorIndex: initial ? 0 : nextColor())
        if initial { segments = [s] } else { segments.append(s) }
        currentID = s.id
    }

    func splitAtPlayhead() {
        let t = currentTime
        guard let i = segments.lastIndex(where: { t > $0.start + 0.01 && t < $0.end - 0.01 }) else {
            note("Move the playhead inside a part to split it")
            return
        }
        pushUndo()
        var second = segments[i]
        second.id = UUID()
        second.start = t
        second.colorIndex = nextColor()
        if !second.label.isEmpty { second.label += " (2)" }
        segments[i].end = t
        segments.insert(second, at: i + 1)
        currentID = second.id
    }

    func removeSegment(_ id: UUID? = nil) {
        guard let target = id ?? currentID, let i = segments.firstIndex(where: { $0.id == target }) else { return }
        pushUndo()
        segments.remove(at: i)
        if segments.isEmpty { currentID = nil } else { currentID = segments[min(i, segments.count - 1)].id }
    }

    func duplicateSegment(_ id: UUID) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        var c = segments[i]; c.id = UUID(); c.colorIndex = nextColor()
        segments.insert(c, at: i + 1)
        currentID = c.id
    }

    func moveSegment(_ id: UUID, by delta: Int) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard j >= 0, j < segments.count else { return }
        pushUndo()
        segments.swapAt(i, j)
    }

    func sortSegments() { pushUndo(); segments.sort { $0.start < $1.start } }

    func setInclude(_ id: UUID, _ v: Bool) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        pushUndo(); segments[i].include = v
    }

    func setAllIncluded(_ v: Bool) { pushUndo(); for i in segments.indices { segments[i].include = v } }

    func setLabel(_ id: UUID, _ text: String) {
        guard let i = segments.firstIndex(where: { $0.id == id }), segments[i].label != text else { return }
        pushUndo(); segments[i].label = text
    }

    /// Returns an error text, or nil when the change was applied.
    @discardableResult
    func setTimes(_ id: UUID, start: Double?, end: Double?) -> String? {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return nil }
        let s = start ?? segments[i].start
        let e = end ?? segments[i].end
        let d = duration
        if s < 0 { return "Times can't be negative" }
        if d > 0, e > d + 0.001 { return "The end can't be past the end of the file (\(TimeFmt.format(d)))" }
        if e <= s { return "The start must be before the end" }
        if s == segments[i].start, e == segments[i].end { return nil }
        pushUndo()
        segments[i].start = s
        segments[i].end = min(e, d > 0 ? d : e)
        return nil
    }

    /// Live dragging on the timeline (one undo step for the whole drag).
    func beginDrag() { pushUndo() }
    func dragEdge(_ id: UUID, isStart: Bool, to t: Double) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        let minLen = frameDuration
        if isStart { segments[i].start = min(max(0, t), segments[i].end - minLen) }
        else { segments[i].end = max(min(duration, t), segments[i].start + minLen) }
    }

    func resetSegments() {
        guard duration > 0 else { return }
        pushUndo()
        let s = Segment(start: 0, end: duration)
        segments = [s]; currentID = s.id
    }

    func splitEvenly(_ n: Int) {
        guard duration > 0, n >= 1, n <= 1000 else { note("Choose between 1 and 1000 parts"); return }
        pushUndo()
        let len = duration / Double(n)
        var parts: [Segment] = []
        for i in 0..<n {
            let start: Double = Double(i) * len
            let end: Double = (i == n - 1) ? duration : Double(i + 1) * len
            parts.append(Segment(start: start, end: end, colorIndex: i))
        }
        segments = parts
        currentID = segments.first?.id
    }

    func splitEvery(_ seconds: Double) {
        guard duration > 0, seconds >= 0.1 else { note("Choose a length of at least 0.1 second"); return }
        let n = Int(ceil(duration / seconds))
        guard n <= 2000 else { note("That would make more than 2000 parts"); return }
        pushUndo()
        var parts: [Segment] = []
        for i in 0..<n {
            let start: Double = Double(i) * seconds
            let end: Double = min(duration, Double(i + 1) * seconds)
            if end - start > 0.01 { parts.append(Segment(start: start, end: end, colorIndex: i)) }
        }
        segments = parts
        currentID = segments.first?.id
    }

    func segmentsFromChapters() {
        guard let ch = info?.chapters, !ch.isEmpty else { note("This file has no chapters"); return }
        pushUndo()
        var parts: [Segment] = []
        for (i, c) in ch.enumerated() {
            let limit: Double = duration > 0 ? duration : c.end
            let s = Segment(start: max(0, c.start), end: min(limit, c.end), label: c.title, colorIndex: i)
            if s.length > 0 { parts.append(s) }
        }
        segments = parts
        currentID = segments.first?.id
    }

    func snapStartsToKeyframes() {
        guard !keyframes.isEmpty else { note("Keyframes aren't known yet"); return }
        pushUndo()
        for i in segments.indices {
            if let k = nearestKeyframe(before: segments[i].start), k < segments[i].end { segments[i].start = k }
        }
        note("Part starts moved to the keyframe at or before them")
    }

    func jumpSegment(_ dir: Int) {
        guard !segments.isEmpty else { return }
        let i = currentIndex ?? -1
        let j = min(max(0, i + dir), segments.count - 1)
        currentID = segments[j].id
        seek(segments[j].start)
    }

    func jumpCutStart() { if let i = currentIndex { seek(segments[i].start) } }
    func jumpCutEnd() { if let i = currentIndex { seek(segments[i].end) } }

    func selectSegmentAtPlayhead() {
        if let s = segmentAt(currentTime) { currentID = s.id }
    }

    // MARK: Project files

    private static var autosaveDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("ZeroCut/Projects", isDirectory: true)
    }

    static func autosaveURL(for path: String) -> URL {
        var h: UInt64 = 1469598103934665603
        for b in path.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return autosaveDir.appendingPathComponent(String(format: "%016llx.json", h))
    }

    private func autosave() {
        guard !suppressAutosave, let path = fileURL?.path, info != nil else { return }
        let proj = SavedProject(mediaPath: path, segments: segments, keptStreams: Array(keptStreams).sorted())
        do {
            try FileManager.default.createDirectory(at: Self.autosaveDir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(proj)
            try data.write(to: Self.autosaveURL(for: path), options: .atomic)
        } catch { /* autosave is best effort */ }
    }

    private func loadAutosave(for path: String, info: MediaInfo) -> Bool {
        guard let data = try? Data(contentsOf: Self.autosaveURL(for: path)),
              let proj = try? JSONDecoder().decode(SavedProject.self, from: data),
              proj.mediaPath == path else { return false }
        let d = info.validDuration ?? .infinity
        let segs = proj.segments.filter { $0.start >= 0 && $0.end > $0.start && $0.start < d }
            .map { s -> Segment in var c = s; c.end = min(c.end, d); return c }
        guard !segs.isEmpty else { return false }
        // Don't restore a plain "whole file" segment: that's the same as a fresh start.
        if segs.count == 1, segs[0].start == 0, abs(segs[0].end - d) < 0.01, segs[0].label.isEmpty {
            return false
        }
        segments = segs
        let ids = Set(info.streams.map { $0.index })
        let kept = Set(proj.keptStreams ?? []).intersection(ids)
        keptStreams = kept.isEmpty ? Set(info.streams.filter { $0.keepByDefault }.map { $0.index }) : kept
        return true
    }

    func saveProject() {
        guard let url = fileURL else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (url.deletingPathExtension().lastPathComponent) + "-project.json"
        panel.allowedContentTypes = [.json]
        panel.directoryURL = url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let out = panel.url else { return }
        do {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(SavedProject(mediaPath: url.path, segments: segments, keptStreams: Array(keptStreams).sorted())).write(to: out, options: .atomic)
            note("Project saved")
        } catch { alertMessage = "The project couldn't be saved: \(error.localizedDescription)" }
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), let proj = try? JSONDecoder().decode(SavedProject.self, from: data) else {
            alertMessage = "That file isn't a saved project."; return
        }
        if proj.mediaPath != fileURL?.path {
            guard FileManager.default.fileExists(atPath: proj.mediaPath) else {
                alertMessage = "The video this project belongs to is missing:\n\(proj.mediaPath)"; return
            }
            // Store it as the autosave so it is picked up when the file opens.
            try? FileManager.default.createDirectory(at: Self.autosaveDir, withIntermediateDirectories: true)
            try? data.write(to: Self.autosaveURL(for: proj.mediaPath), options: .atomic)
            open(URL(fileURLWithPath: proj.mediaPath))
            return
        }
        pushUndo()
        segments = proj.segments.filter { $0.end > $0.start }
        currentID = segments.first?.id
        note("Project loaded")
    }

    func exportCSV() {
        guard let url = fileURL else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + "-parts.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let out = panel.url else { return }
        let text = segments.map { s in
            let l = s.label.replacingOccurrences(of: "\"", with: "\"\"")
            return "\(TimeFmt.ff(s.start)),\(TimeFmt.ff(s.end)),\"\(l)\""
        }.joined(separator: "\n") + "\n"
        do { try text.write(to: out, atomically: true, encoding: .utf8); note("Parts saved as a spreadsheet file") }
        catch { alertMessage = "Couldn't save: \(error.localizedDescription)" }
    }

    func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var segs: [Segment] = []
        for (n, line) in text.split(whereSeparator: \.isNewline).enumerated() {
            let cols = line.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard cols.count >= 2, let s = TimeFmt.parse(cols[0]) ?? (cols[0].isEmpty ? 0 : nil) else { continue }
            let e = TimeFmt.parse(cols[1]) ?? duration
            var label = cols.count > 2 ? cols[2] : ""
            if label.hasPrefix("\""), label.hasSuffix("\""), label.count >= 2 { label = String(label.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"") }
            let end = duration > 0 ? min(e, duration) : e
            if end > s { segs.append(Segment(start: s, end: end, label: label, colorIndex: n)) }
        }
        guard !segs.isEmpty else { alertMessage = "No parts were found in that file. Each line should be: start,end,label"; return }
        pushUndo()
        segments = segs
        currentID = segs.first?.id
        note("Loaded \(segs.count) parts")
    }

    // MARK: Snapshot

    func snapshot() {
        guard let info, let ffmpeg = Tools.find("ffmpeg") else { return }
        if blockedByDiskChange() { return }
        guard info.firstVideo != nil else { note("This file has no picture to capture"); return }
        let t = currentTime
        let dir = outputDirectory()
        let base = (info.path as NSString).lastPathComponent
        let out = (dir as NSString).appendingPathComponent(CutPlanner.sanitize("\(base)-\(TimeFmt.format(t, fileNameFriendly: true)).jpg"))
        let args = ["-hide_banner", "-nostdin", "-ss", TimeFmt.ff(t), "-i", info.path, "-frames:v", "1", "-q:v", "2", "-y", out]
        addLog(Tools.commandLine("ffmpeg", args))
        Task {
            let r = await Tools.run(ffmpeg, args)
            if r.ok, FileManager.default.fileExists(atPath: out) { self.note("Picture saved: \((out as NSString).lastPathComponent)") }
            else { self.alertMessage = "The picture couldn't be saved.\n\(r.errorSummary)" }
        }
    }

    // MARK: Export

    func outputDirectory() -> String {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !outDir.isEmpty, fm.fileExists(atPath: outDir, isDirectory: &isDir), isDir.boolValue, fm.isWritableFile(atPath: outDir) {
            return outDir
        }
        if let parent = fileURL?.deletingLastPathComponent().path, fm.isWritableFile(atPath: parent) { return parent }
        return fm.urls(for: .moviesDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
    }

    func chooseOutDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use this folder"
        if panel.runModal() == .OK, let url = panel.url { outDir = url.path }
    }

    /// The ranges that will be written, in order.
    func plannedRanges() -> [(start: Double, end: Double, label: String)] {
        let chosen = segments.filter { $0.include && $0.length > 0 }
        if mode == .keep {
            return chosen.map { (max(0, $0.start), duration > 0 ? min($0.end, duration) : $0.end, $0.label) }
        }
        guard duration > 0 else { return [] }
        return CutPlanner.invert(chosen.map { ($0.start, $0.end) }, duration: duration).map { ($0.0, $0.1, "") }
    }

    var keptStreamList: [Int] { (info?.streams ?? []).map { $0.index }.filter { keptStreams.contains($0) } }

    func plannedNames() -> [String] {
        guard let info else { return [] }
        let ranges = plannedRanges()
        let ext = CutPlanner.outExtension(inputPath: info.path, format: effectiveFormat, defaultFormat: defaultFormat)
        let pad = String(ranges.count).count
        let epoch = Int64(Date().timeIntervalSince1970 * 1000)
        return ranges.enumerated().map { i, r in
            let num = String(i + 1)
            let padded = String(repeating: "0", count: max(0, pad - num.count)) + num
            let suffix = !r.label.isEmpty ? "-" + CutPlanner.sanitize(r.label) : (ranges.count > 1 ? "-seg\(padded)" : "")
            return CutPlanner.fileName(template: cutTemplate, inputPath: info.path, from: r.start, to: r.end, segSuffix: suffix,
                                       ext: ext, segNum: i + 1, label: r.label, epochMs: epoch)
        }
    }

    /// Puts every advanced export setting back to the safe default.
    func useRecommendedExportSettings() {
        outFormat = ""
        keyframeCut = true
        keepMetadata = true
        keepOriginalDetails = true
        keepChapters = true
        segmentsToChapters = false
        deletePartsAfterMerge = true
        checkOutputs = true
        fastStart = true
        keepFileDates = true
        dateMode = "same"
        adjustStartFrames = 0
        adjustEndFrames = 0
        cutTemplate = Self.defaultCutTemplate
        mergedTemplate = Self.defaultMergedTemplate
        note("Export settings set to the recommended ones")
    }

    /// True when the export writes exactly one file (one part, or several joined).
    var singleOutput: Bool { let n = plannedRanges().count; return n == 1 || (layout == .merged && n > 1) }

    /// The name the single output gets unless the person typed another.
    func defaultSingleName() -> String {
        guard let info else { return "" }
        let ranges = plannedRanges()
        if layout == .merged && ranges.count > 1 {
            let ext = CutPlanner.outExtension(inputPath: info.path, format: effectiveFormat, defaultFormat: defaultFormat)
            return CutPlanner.fileName(template: mergedTemplate, inputPath: info.path, from: ranges.first?.start ?? 0, to: ranges.last?.end ?? 0,
                                       segSuffix: "", ext: ext, segNum: 1, label: "", epochMs: Int64(Date().timeIntervalSince1970 * 1000))
        }
        return plannedNames().first ?? ""
    }

    /// The typed name, cleaned, with the right extension.
    func chosenSingleName() -> String {
        guard let info else { return "" }
        let typed = CutPlanner.sanitize(saveName.trimmingCharacters(in: .whitespaces))
        if typed.isEmpty { return defaultSingleName() }
        let ext = CutPlanner.outExtension(inputPath: info.path, format: effectiveFormat, defaultFormat: defaultFormat)
        return (typed as NSString).pathExtension.isEmpty ? typed + ext : typed
    }

    func chooseSaveLocation() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: outputDirectory())
        panel.nameFieldStringValue = singleOutput ? chosenSingleName() : (plannedNames().first ?? "")
        panel.message = singleOutput ? "Choose where to save the new file and its name" : "Choose the folder for the parts (the name pattern names each part)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        outDir = url.deletingLastPathComponent().path
        if singleOutput { saveName = url.lastPathComponent }
        replaceOriginal = (url.path == fileURL?.path)
    }

    /// Tracks ffmpeg can't copy into the chosen format (camera/drone data in MP4 or MKV).
    func unwritableTracks(format: String) -> [StreamInfo] {
        guard !CutPlanner.movencFormats.contains(format) else { return [] }  // MP4/MOV: copied in (MP4Tracks)
        return (info?.streams ?? []).filter { keptStreams.contains($0.index) && $0.isUnknownData }
    }

    /// Asks what to do about data tracks the format can't hold, then exports.
    /// What to do about camera data tracks MP4/MKV can't hold: "" = ask, "drop" = keep the format
    /// and leave them out, "mov" = save that export as MOV to keep them.
    @Published var dataTrackChoice: String = defaults.string(forKey: "dataTrackChoice") ?? "" { didSet { defaults.set(dataTrackChoice, forKey: "dataTrackChoice") } }

    func exportWithChecks() {
        if blockedByDiskChange() { return }
        let bad = unwritableTracks(format: effectiveFormat)
        guard !bad.isEmpty else { startExport(); return }
        let fmt = OutputFormat.extFor(effectiveFormat).uppercased()
        var choice = dataTrackChoice
        if choice.isEmpty {
            let names = bad.map { "Track \($0.index)\($0.title.map { " “\($0)”" } ?? "")" }.joined(separator: ", ")
            let hasCover = (info?.streams ?? []).contains { keptStreams.contains($0.index) && $0.isAttachedPic }
            let a = NSAlert()
            a.messageText = "Keep this video as \(fmt)?"
            a.informativeText = "\(names) \(bad.count == 1 ? "is" : "are") extra camera data (not picture or sound). "
                + "ffmpeg, the tool that copies video without re-encoding, can't put this kind of track into \(fmt) — only into MOV.\n\n"
                + "• Keep \(fmt): the picture, sound\(hasCover ? ", cover picture" : "") and every other track are copied exactly; only the camera data is left out.\n"
                + "• Save as MOV: the camera data is kept too, but the file becomes .mov\(hasCover ? " and the cover picture can't be kept" : "")."
            a.addButton(withTitle: "Keep \(fmt) (leave camera data out)")
            a.addButton(withTitle: "Save as MOV (keep camera data)")
            a.addButton(withTitle: "Cancel")
            a.showsSuppressionButton = true
            a.suppressionButton?.title = "Do the same next time (change it in Settings)"
            let r = a.runModal()
            switch r {
            case .alertFirstButtonReturn: choice = "drop"
            case .alertSecondButtonReturn: choice = "mov"
            default: return
            }
            if a.suppressionButton?.state == .on { dataTrackChoice = choice }
        }
        if choice == "mov" {
            // Only this export is saved as MOV; the format setting stays as it was.
            let previous = outFormat
            outFormat = "mov"
            startExport()
            outFormat = previous
        } else {
            startExport(skipping: Set(bad.map { $0.index }))
        }
    }

    func cancelExport() { exportCancel?.cancel(); exportStatus = "Stopping…" }

    func startExport(skipping: Set<Int> = [], confirmed: Bool = false) {
        guard let info, !exporting else { return }
        if blockedByDiskChange() { return }
        guard let ffmpeg = Tools.find("ffmpeg") else { alertMessage = AppError.toolsMissing.text; return }
        let ranges = plannedRanges()
        guard !ranges.isEmpty else {
            alertMessage = mode == .keep ? "There are no parts to export. Tick at least one part in the list." : "Removing the marked parts would leave nothing."
            return
        }
        let streams = keptStreamList.filter { !skipping.contains($0) }
        guard !streams.isEmpty else { alertMessage = "Choose at least one track to keep (Tracks tab)."; return }
        // Camera data tracks: ffmpeg can't write them into MP4, so they are copied in afterwards.
        let fmtNow = effectiveFormat
        let dataTracks: [Int] = (CutPlanner.movencFormats.contains(fmtNow) && fmtNow != "mov")
            ? streams.filter { id in info.streams.first { $0.index == id }?.isUnknownData == true } : []
        let ffStreams = streams.filter { !dataTracks.contains($0) }
        // MP4/MOV from an MP4/MOV original: put the original's file details back afterwards.
        let restore = keepOriginalDetails && CutPlanner.movencFormats.contains(fmtNow) && info.formats.contains("mov")
        let skipCover = restore && MP4Tracks.hasCoverInMetadata(info.path)
        let single = singleOutput
        let singleName = chosenSingleName()
        let dir = outputDirectory()
        // "Replace it" with a name that points at the original also replaces the original (safely).
        let namesNow = plannedNames()
        let singleHitsOriginal = single && Self.samePath((dir as NSString).appendingPathComponent(singleName), info.path)
        let partHitsOriginal = !single && namesNow.contains { Self.samePath((dir as NSString).appendingPathComponent($0), info.path) }
        let replacing = single && (replaceOriginal || (existingPolicy == .replace && singleHitsOriginal))
        let replacingLater = existingPolicy == .replace && partHitsOriginal
        if (replacing || replacingLater) && !confirmed {
            let a = NSAlert()
            a.messageText = "Replace the original file?"
            a.informativeText = "\(info.path)\n\nThe new version will take its place, with the same name, dates and tags. The original is moved to the Trash first, so you can still get it back."
            a.addButton(withTitle: "Replace")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        deferredOriginal = nil
        guard FileManager.default.isWritableFile(atPath: dir) else { alertMessage = "The output folder can't be written to:\n\(dir)"; return }

        let format = effectiveFormat
        let names = plannedNames()
        let merge = layout == .merged && ranges.count > 1
        let token = CancelToken()
        exportCancel = token
        exporting = true
        exportedThisRun = []
        exportProgress = 0
        exportResults = []
        showExportSheet = false
        exportStatus = "Starting…"

        var opts = CutPlanner.CutOptions()
        opts.keyframeCut = keyframeCut
        opts.keepMetadata = keepMetadata
        opts.keepChapters = keepChapters
        opts.fastStart = fastStart
        opts.outFormat = format
        opts.adjustStartFrames = adjustStartFrames
        opts.adjustEndFrames = adjustEndFrames
        opts.rotation = rotation
        opts.skipCover = skipCover
        let inputPath = info.path
        let total = ranges.count + (merge ? 1 : 0)
        let fps = info.fps ?? 30
        let sourceTC = info.startTimecode
        // Timecode of the first frame each output really starts at (a keyframe cut starts at the keyframe before).
        let startTC: (Double) -> String? = { from in
            guard let tc = sourceTC else { return nil }
            let real = from <= 0 ? 0 : (self.keyframeCut ? (self.nearestKeyframe(before: from) ?? from) : from)
            return CutPlanner.shiftTimecode(tc, by: real, fps: fps)
        }

        Task {
            var results: [ExportResult] = []
            var partPaths: [String] = []
            var pieces: [(Double, Double)] = []
            var partInfos: [MediaInfo] = []
            var realPartLength = 0.0  // what the joined file will really be (each part may start a little earlier, on a keyframe)
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("zerocut-\(UUID().uuidString)")
            if merge { try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true) }
            defer { if merge { try? FileManager.default.removeItem(at: tmpDir) } }

            for (i, r) in ranges.enumerated() {
                if token.isCancelled { break }
                var outPath: String
                if merge {
                    outPath = tmpDir.appendingPathComponent("part\(i)" + CutPlanner.outExtension(inputPath: inputPath, format: format, defaultFormat: self.defaultFormat)).path
                } else {
                    let name = (single ? singleName : names[i])
                    outPath = self.targetPath((dir as NSString).appendingPathComponent(name), input: inputPath, replacing: replacing)
                }
                self.exportStatus = "Cutting part \(i + 1) of \(ranges.count)…"
                var partOpts = opts
                partOpts.timecode = startTC(r.start)
                let args = CutPlanner.segmentArgs(info: info, keep: ffStreams, from: r.start, to: r.end, opts: partOpts, outPath: outPath)
                self.addLog(Tools.commandLine("ffmpeg", args))
                let segLen = max(0.001, r.end - r.start)
                let res = await Tools.run(ffmpeg, args, cancel: token) { line in
                    guard line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
                    let p = min(1, max(0, us / 1_000_000 / segLen))
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.exportProgress = (Double(i) + p) / Double(total) } }
                }
                if token.isCancelled { try? FileManager.default.removeItem(atPath: outPath); break }
                if !res.ok {
                    self.addLog("Failed: \(res.errorSummary)")
                    try? FileManager.default.removeItem(atPath: outPath)
                    results.append(ExportResult(path: merge ? "Part \(i + 1)" : outPath, ok: false, note: Self.friendlyError(res.errorSummary, format: format)))
                    if merge { break }
                    continue
                }
                var noteText = "\(TimeFmt.format(r.start)) → \(TimeFmt.format(r.end))"
                let realStart = r.start <= 0 ? 0 : (self.keyframeCut ? (self.nearestKeyframe(before: r.start) ?? r.start) : r.start)
                var partLen = segLen
                if case .success(let pi) = await Tools.probe(outPath) {
                    partLen = pi.firstVideo?.duration ?? pi.validDuration ?? segLen  // video length, so camera data matches the frames
                    partInfos.append(pi)
                }
                pieces.append((realStart, partLen))
                if !merge, !dataTracks.isEmpty {
                    noteText += await " — " + Self.embedCameraDataAsync(source: inputPath, ordinals: dataTracks, pieces: [(realStart, partLen)], out: outPath)
                }
                if !merge, restore { noteText += await Self.restoreDetailsNoteAsync(source: inputPath, out: outPath) }
                if self.checkOutputs {
                    let check = await self.verify(outPath: outPath, expectedStreams: streams.count, sourceInfo: info, keep: streams, expectedLength: segLen)
                    if !check.isEmpty { noteText += " — " + check }
                }
                if !merge, replacing {
                    let finished = self.putInPlaceOfOriginal(newFile: outPath, original: inputPath)
                    if let err = finished { results.append(ExportResult(path: outPath, ok: true, note: noteText + " — ⚠︎ " + err)); continue }
                    outPath = inputPath
                    noteText += " — replaced the original (it is in the Trash)"
                } else { self.applyDates(from: inputPath, to: outPath, start: r.start) }
                realPartLength += partLen
                partPaths.append(outPath)
                if !merge { results.append(ExportResult(path: outPath, ok: true, note: noteText)) }
                self.exportProgress = Double(i + 1) / Double(total)
            }

            if merge, !token.isCancelled, partPaths.count == ranges.count {
                self.exportStatus = "Joining \(partPaths.count) parts…"
                let ext = CutPlanner.outExtension(inputPath: inputPath, format: format, defaultFormat: self.defaultFormat)
                let mergedName = CutPlanner.fileName(template: self.mergedTemplate, inputPath: inputPath, from: ranges.first?.start ?? 0,
                                                     to: ranges.last?.end ?? 0, segSuffix: "", ext: ext, segNum: 1, label: "",
                                                     epochMs: Int64(Date().timeIntervalSince1970 * 1000))
                _ = mergedName
                var mergedPath = self.targetPath((dir as NSString).appendingPathComponent(singleName), input: inputPath, replacing: replacing)
                let listFile = tmpDir.appendingPathComponent("list.txt")
                var chaptersFile: String?
                do {
                    let seamless = partInfos.count == partPaths.count ? CutPlanner.seamlessDurations(partInfos) : []
                    try CutPlanner.concatListText(partPaths, durations: seamless).write(to: listFile, atomically: true, encoding: .utf8)
                    if self.segmentsToChapters {
                        var t = 0.0
                        var chs: [ChapterInfo] = []
                        for (n, r) in ranges.enumerated() {
                            let len = r.end - r.start
                            chs.append(ChapterInfo(start: t, end: t + len, title: r.label.isEmpty ? "Part \(n + 1)" : r.label))
                            t += len
                        }
                        let cf = tmpDir.appendingPathComponent("chapters.txt")
                        try CutPlanner.chaptersText(chs).write(to: cf, atomically: true, encoding: .utf8)
                        chaptersFile = cf.path
                    }
                } catch {
                    results.append(ExportResult(path: mergedPath, ok: false, note: "Couldn't write a temporary file: \(error.localizedDescription)"))
                }
                if FileManager.default.fileExists(atPath: listFile.path) {
                    // Parts carry a rebuilt timecode track; copy every other track and rebuild timecode once more.
                    var outIdx = Array(0..<streams.count)
                    if let first = partPaths.first, case .success(let partInfo) = await Tools.probe(first) {
                        outIdx = partInfo.streams.filter { !$0.isTimecode && !$0.isAttachedPic }.map { $0.index }
                    }
                    let coverIdx = streams.first { id in info.streams.first { $0.index == id }?.isAttachedPic == true }
                    let args = CutPlanner.concatArgs(listFile: listFile.path, streamIndices: outIdx,
                                                     metadataFrom: self.keepMetadata ? inputPath : nil, chaptersFile: chaptersFile,
                                                     outFormat: format, fastStart: self.fastStart, outPath: mergedPath, exactPackets: true,
                                                     timecode: startTC(ranges.first?.start ?? 0),
                                                     cover: skipCover ? nil : coverIdx.map { (inputPath, $0) })
                    self.addLog(Tools.commandLine("ffmpeg", args))
                    let totalLen = ranges.reduce(0) { $0 + ($1.end - $1.start) }
                    let res = await Tools.run(ffmpeg, args, cancel: token) { line in
                        guard line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)), totalLen > 0 else { return }
                        let p = min(1, max(0, us / 1_000_000 / totalLen))
                        DispatchQueue.main.async { MainActor.assumeIsolated { self.exportProgress = (Double(total - 1) + p) / Double(total) } }
                    }
                    if res.ok, !token.isCancelled {
                        var noteText = "\(ranges.count) parts joined, \(TimeFmt.format(totalLen)) long"
                        if !dataTracks.isEmpty {
                            noteText += await " — " + Self.embedCameraDataAsync(source: inputPath, ordinals: dataTracks, pieces: pieces, out: mergedPath)
                        }
                        if restore { noteText += await Self.restoreDetailsNoteAsync(source: inputPath, out: mergedPath) }
                        if self.checkOutputs {
                            let check = await self.verify(outPath: mergedPath, expectedStreams: streams.count, sourceInfo: info, keep: streams, expectedLength: realPartLength > 0 ? realPartLength : totalLen)
                            if !check.isEmpty { noteText += " — " + check }
                        }
                        if replacing {
                            if let err = self.putInPlaceOfOriginal(newFile: mergedPath, original: inputPath) { noteText += " — ⚠︎ " + err }
                            else { mergedPath = inputPath; noteText += " — replaced the original (it is in the Trash)" }
                        } else { self.applyDates(from: inputPath, to: mergedPath, start: ranges.first?.start ?? 0) }
                        results.append(ExportResult(path: mergedPath, ok: true, note: noteText))
                        if !self.deletePartsAfterMerge {
                            for (n, p) in partPaths.enumerated() where n < names.count {
                                let keepPath = self.safeOutPath((dir as NSString).appendingPathComponent(names[n]), input: inputPath)
                                if (try? FileManager.default.moveItem(atPath: p, toPath: keepPath)) != nil {
                                    results.append(ExportResult(path: keepPath, ok: true, note: "Part \(n + 1)"))
                                }
                            }
                        }
                    } else {
                        try? FileManager.default.removeItem(atPath: mergedPath)
                        if !token.isCancelled {
                            results.append(ExportResult(path: mergedPath, ok: false, note: Self.friendlyError(res.errorSummary, format: format)))
                        }
                    }
                }
            }

            self.exporting = false
            self.exportProgress = 1
            if token.isCancelled {
                results.append(ExportResult(path: "", ok: false, note: "Export stopped. Unfinished files were removed."))
            }
            self.exportResults = results
            self.showResults = true
            self.exportStatus = ""
            if let tmp = self.deferredOriginal, FileManager.default.fileExists(atPath: tmp) {
                if token.isCancelled {
                    try? FileManager.default.removeItem(atPath: tmp)
                } else if let i = results.firstIndex(where: { $0.path == tmp }) {
                    if let err = self.putInPlaceOfOriginal(newFile: tmp, original: inputPath) {
                        results[i] = ExportResult(path: tmp, ok: true, note: results[i].note + " — ⚠︎ " + err)
                    } else {
                        results[i] = ExportResult(path: inputPath, ok: true, note: results[i].note + " — replaced the original (it is in the Trash)")
                    }
                }
                self.exportResults = results
            }
            self.deferredOriginal = nil
            let okCount = results.filter { $0.ok }.count
            self.addLog("Export finished: \(okCount) file(s) written")
            if replacing || replacingLater, results.contains(where: { $0.ok && $0.path == inputPath }) {
                // Never reload on our own: the timeline stays as it was until the person refreshes.
                self.markChangedOnDisk("Your export replaced this video on disk.")
            }
        }
    }

    /// Runs file work on a background thread so the window keeps answering.
    nonisolated static func offMain<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) }
        }
    }

    nonisolated static func restoreDetailsNoteAsync(source: String, out: String) async -> String {
        await offMain { restoreDetailsNote(source: source, out: out) }
    }

    nonisolated static func embedCameraDataAsync(source: String, ordinals: [Int], pieces: [(Double, Double)], out: String) async -> String {
        await offMain { embedCameraData(source: source, ordinals: ordinals, pieces: pieces, out: out) }
    }

    nonisolated static func restoreDetailsNote(source: String, out: String) -> String {
        do { try MP4Tracks.restoreDetails(from: source, into: out); return " — original's file details kept" }
        catch { return " — ⚠︎ the original's file details couldn't be copied: \(error)" }
    }

    /// Copies camera data tracks into an MP4 that ffmpeg wrote; returns a note for the results list.
    nonisolated static func embedCameraData(source: String, ordinals: [Int], pieces: [(Double, Double)], out: String) -> String {
        do {
            let counts = try MP4Tracks.embed(from: source, ordinals: ordinals, pieces: pieces.map { (start: $0.0, length: $0.1) }, into: out)
            return "camera data copied in (\(counts.count) track\(counts.count == 1 ? "" : "s"), \(counts.reduce(0, +)) samples)"
        } catch {
            return "⚠︎ the camera data couldn't be copied in: \(error)"
        }
    }

    static func friendlyError(_ raw: String, format: String) -> String {
        let l = raw.lowercased()
        if l.contains("could not find tag for codec") || l.contains("codec not currently supported in container") || l.contains("not supported") {
            return "A track can't be stored in the \(format.uppercased()) format without changing it. Try another output format (MKV holds almost everything) or untick that track.\n\(raw)"
        }
        if l.contains("permission denied") { return "No permission to write there. Choose another output folder.\n\(raw)" }
        if l.contains("no space left") { return "The disk is full.\n\(raw)" }
        return raw.isEmpty ? "ffmpeg stopped with an error." : raw
    }

    /// Never write over the source file; avoid clobbering other files from this same run.
    private func safeOutPath(_ path: String, input: String) -> String {
        let fm = FileManager.default
        let inStd = (input as NSString).resolvingSymlinksInPath
        var candidate = path
        var n = 2
        while (candidate as NSString).resolvingSymlinksInPath == inStd || candidate.caseInsensitiveCompare(input) == .orderedSame
                || (fm.fileExists(atPath: candidate) && exportedThisRun.contains(candidate)) {
            let ext = (path as NSString).pathExtension
            let base = (path as NSString).deletingPathExtension
            candidate = "\(base)-\(n)" + (ext.isEmpty ? "" : ".\(ext)")
            n += 1
        }
        exportedThisRun.insert(candidate)
        return candidate
    }
    private var exportedThisRun: Set<String> = []

    func applyDates(from input: String, to output: String, start: Double) {
        guard keepFileDates else { return }
        Self.copyDates(from: input, to: output, offset: dateMode == "offset" ? start : 0)
    }

    private static func copyDates(from input: String, to output: String, offset: Double) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: input) else { return }
        var set: [FileAttributeKey: Any] = [:]
        if let m = attrs[.modificationDate] as? Date { set[.modificationDate] = m.addingTimeInterval(offset) }
        if let c = attrs[.creationDate] as? Date { set[.creationDate] = c.addingTimeInterval(offset) }
        try? FileManager.default.setAttributes(set, ofItemAtPath: output)
    }

    /// Where an output goes: a temporary name beside the original when replacing it, the exact
    /// path when replacing an existing file is allowed, otherwise a free numbered name.
    /// Set while a part will take the original's place at the end of an export.
    private var deferredOriginal: String?

    static func samePath(_ a: String, _ b: String) -> Bool {
        let x = (a as NSString).resolvingSymlinksInPath, y = (b as NSString).resolvingSymlinksInPath
        return x == y || x.caseInsensitiveCompare(y) == .orderedSame
    }

    private func targetPath(_ path: String, input: String, replacing: Bool, allowDefer: Bool = true) -> String {
        if replacing {
            let dir = (input as NSString).deletingLastPathComponent
            let ext = (input as NSString).pathExtension
            return (dir as NSString).appendingPathComponent(".zerocut-\(UUID().uuidString)" + (ext.isEmpty ? "" : ".\(ext)"))
        }
        let isInput = Self.samePath(path, input)
        if allowDefer && existingPolicy == .replace && isInput && deferredOriginal == nil {
            // Written beside the original and swapped in after every part is done (the original is still being read).
            let dir = (input as NSString).deletingLastPathComponent
            let ext = (input as NSString).pathExtension
            let tmp = (dir as NSString).appendingPathComponent(".zerocut-\(UUID().uuidString)" + (ext.isEmpty ? "" : ".\(ext)"))
            deferredOriginal = tmp
            return tmp
        }
        if existingPolicy == .replace && !isInput && !exportedThisRun.contains(path) {
            exportedThisRun.insert(path)
            return path
        }
        if existingPolicy == .keepBoth && !isInput && !FileManager.default.fileExists(atPath: path) && !exportedThisRun.contains(path) {
            exportedThisRun.insert(path)
            return path
        }
        var candidate = path
        var n = 2
        let ext = (path as NSString).pathExtension
        let base = (path as NSString).deletingPathExtension
        while FileManager.default.fileExists(atPath: candidate) || exportedThisRun.contains(candidate)
                || (candidate as NSString).resolvingSymlinksInPath == (input as NSString).resolvingSymlinksInPath {
            candidate = "\(base)-\(n)" + (ext.isEmpty ? "" : ".\(ext)")
            n += 1
        }
        exportedThisRun.insert(candidate)
        return candidate
    }

    /// Puts a finished file in place of the original: the original goes to the Trash, the new file
    /// takes its name, and gets its dates, permissions, Finder tags and other extended attributes.
    /// Returns an error text, or nil on success.
    private func putInPlaceOfOriginal(newFile: String, original: String) -> String? {
        let fm = FileManager.default
        let attrs = (try? fm.attributesOfItem(atPath: original)) ?? [:]
        let xattrs = Self.readXattrs(original)
        let origURL = URL(fileURLWithPath: original)
        do {
            try fm.trashItem(at: origURL, resultingItemURL: nil)
        } catch {
            return "the original couldn't be moved to the Trash (\(error.localizedDescription)); the new file was kept as \((newFile as NSString).lastPathComponent)"
        }
        do {
            try fm.moveItem(atPath: newFile, toPath: original)
        } catch {
            return "the new file couldn't take the original's name (\(error.localizedDescription)); the original is in the Trash and the new file is \((newFile as NSString).lastPathComponent)"
        }
        var set: [FileAttributeKey: Any] = [:]
        for k in [FileAttributeKey.creationDate, .modificationDate, .posixPermissions] { if let v = attrs[k] { set[k] = v } }
        try? fm.setAttributes(set, ofItemAtPath: original)
        Self.writeXattrs(xattrs, to: original)
        return nil
    }

    static func readXattrs(_ path: String) -> [String: Data] {
        var out: [String: Data] = [:]
        let size = listxattr(path, nil, 0, 0)
        guard size > 0 else { return out }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(path, &names, size, 0) == size else { return out }
        let all = names.split(separator: 0).map { String(cString: Array($0) + [0]) }
        for name in all where name != "com.apple.quarantine" {
            let len = getxattr(path, name, nil, 0, 0, 0)
            guard len >= 0 else { continue }
            var buf = [UInt8](repeating: 0, count: max(len, 1))
            let got = getxattr(path, name, &buf, len, 0, 0)
            if got >= 0 { out[name] = Data(buf.prefix(got)) }
        }
        return out
    }

    static func writeXattrs(_ x: [String: Data], to path: String) {
        for (name, data) in x {
            _ = data.withUnsafeBytes { raw in setxattr(path, name, raw.baseAddress, data.count, 0, 0) }
        }
    }

    /// Checks that the written file has the same tracks with the same codecs, and a sensible length.
    private func verify(outPath: String, expectedStreams: Int, sourceInfo: MediaInfo, keep: [Int], expectedLength: Double) async -> String {
        guard case .success(let probed) = await Tools.probe(outPath) else { return "⚠︎ the written file couldn't be read back" }
        var issues: [String] = []
        let expectedStreams = keep.compactMap { id in sourceInfo.streams.first { $0.index == id } }.filter { !$0.isTimecode }.count
        let hadTimecode = keep.contains { id in sourceInfo.streams.first { $0.index == id }?.isTimecode == true }
        if hadTimecode, CutPlanner.movencFormats.contains(effectiveFormat), !probed.streams.contains(where: { $0.isTimecode }) {
            issues.append("⚠︎ the timecode track is missing")
        }
        let out = MediaInfo(path: probed.path, formatName: probed.formatName, formatLongName: probed.formatLongName, duration: probed.duration,
                            size: probed.size, bitRate: probed.bitRate, streams: probed.streams.filter { !$0.isTimecode }, chapters: probed.chapters)
        // MP4/MOV store chapters as an extra text/data track; don't count it as one of ours.
        let isChapterTrack: (StreamInfo) -> Bool = { st in
            if st.codecType == "data" && st.codecName == "bin_data" { return true }
            return st.codecName == "mov_text" && st.title == "SubtitleHandler"
        }
        let chapterTracks: Int = out.chapters.isEmpty ? 0 : out.streams.filter(isChapterTrack).count
        let written = out.streams.count - (out.streams.count > expectedStreams ? min(chapterTracks, out.streams.count - expectedStreams) : 0)
        if written != expectedStreams {
            issues.append("⚠︎ \(written) of \(expectedStreams) tracks were written")
        }
        let srcCodecs = keep.compactMap { id in sourceInfo.streams.first { $0.index == id } }.filter { $0.codecType != "subtitle" && !$0.isTimecode }.map { $0.codecName }
        let outCodecs = out.streams.filter { $0.codecType != "subtitle" && !(out.chapters.isEmpty ? false : isChapterTrack($0)) }.map { $0.codecName }
        if !srcCodecs.isEmpty, srcCodecs.sorted() != outCodecs.sorted() {
            issues.append("⚠︎ track formats differ (\(outCodecs.joined(separator: ", ")))")
        }
        if let d = out.validDuration {
            let diff = d - expectedLength
            if abs(diff) > max(2.0, expectedLength * 0.1) {
                if diff > 0 {
                    issues.append(String(format: "length is %@ (+%.1f s): a lossless cut has to start on the keyframe before your start point", TimeFmt.format(d), diff))
                } else {
                    issues.append(String(format: "⚠︎ length is only %@ (%.1f s shorter than marked): the original may be damaged or end early there", TimeFmt.format(d), diff))
                }
            }
        }
        return issues.isEmpty ? "checked ✓ same tracks, untouched" : issues.joined(separator: "; ")
    }

    // MARK: Joining separate files

    func joinFiles(_ urls: [URL]) {
        guard urls.count >= 2, !exporting else { alertMessage = "Choose at least two files to join."; return }
        guard let ffmpeg = Tools.find("ffmpeg") else { alertMessage = AppError.toolsMissing.text; return }
        let token = CancelToken()
        exportCancel = token
        exporting = true
        exportProgress = 0
        exportStatus = "Checking the files…"
        showJoin = false
        Task {
            var infos: [MediaInfo] = []
            for u in urls {
                if case .success(let i) = await Tools.probe(u.path) { infos.append(i) }
                else {
                    self.exporting = false
                    self.alertMessage = "\(u.lastPathComponent) couldn't be read."
                    return
                }
            }
            guard let first = infos.first else { self.exporting = false; return }
            let joinFormat = CutPlanner.defaultFormat(for: first)
            let keep = first.streams.filter { !$0.isTimecode && !$0.isAttachedPic && !($0.isUnknownData && joinFormat != "mov") }.map { $0.index }
            let joinRestore = self.keepOriginalDetails && CutPlanner.movencFormats.contains(joinFormat) && first.formats.contains("mov")
            let joinCover = (joinRestore && MP4Tracks.hasCoverInMetadata(first.path)) ? nil : first.streams.first { $0.isAttachedPic }.map { (first.path, $0.index) }
            let sig: (MediaInfo) -> [String] = { info in info.streams.filter { $0.keepByDefault }.map { "\($0.codecType):\($0.codecName)" } }
            let mismatched = infos.filter { sig($0) != sig(first) }.map { ($0.path as NSString).lastPathComponent }
            if !mismatched.isEmpty {
                self.addLog("Track formats differ in: \(mismatched.joined(separator: ", "))")
            }
            let format = CutPlanner.defaultFormat(for: first)
            let ext = CutPlanner.outExtension(inputPath: first.path, format: format, defaultFormat: format)
            let dir: String = {
                if !self.outDir.isEmpty, FileManager.default.isWritableFile(atPath: self.outDir) { return self.outDir }
                return (first.path as NSString).deletingLastPathComponent
            }()
            let name = CutPlanner.fileName(template: "${FILENAME}-merged-${EPOCH_MS}${EXT}", inputPath: first.path, from: 0, to: 0,
                                           segSuffix: "", ext: ext, segNum: 1, label: "", epochMs: Int64(Date().timeIntervalSince1970 * 1000))
            let outPath = self.safeOutPath((dir as NSString).appendingPathComponent(name), input: first.path)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zerocut-join-\(UUID().uuidString).txt")
            do { try CutPlanner.concatListText(infos.map { $0.path }, durations: CutPlanner.seamlessDurations(infos)).write(to: tmp, atomically: true, encoding: .utf8) }
            catch { self.exporting = false; self.alertMessage = "Couldn't write a temporary file."; return }
            defer { try? FileManager.default.removeItem(at: tmp) }
            // ffmpeg only needs to rewrite H.264 packets (auto_convert) when the files' codec headers
            // differ; when they match, the join keeps every packet byte-identical.
            var headers: [[Int: String]] = []
            for i in infos { headers.append(await Tools.headerHashes(i.path)) }
            let firstHeaders = keep.map { headers.first?[$0] ?? "?" }
            let sameHeaders = !headers.isEmpty && headers.allSatisfy { h in keep.map { h[$0] ?? "?" } == firstHeaders } && !firstHeaders.contains("?")
            self.addLog(sameHeaders ? "All files share the same codec headers: joining packet-for-packet"
                                    : "Codec headers differ between files: ffmpeg will adjust H.264 keyframe headers so they play")
            let args = CutPlanner.concatArgs(listFile: tmp.path, streamIndices: keep, metadataFrom: first.path, chaptersFile: nil,
                                             outFormat: format, fastStart: self.fastStart, outPath: outPath, exactPackets: sameHeaders,
                                             timecode: first.startTimecode, cover: joinCover)
            self.addLog(Tools.commandLine("ffmpeg", args))
            let total = infos.reduce(0) { $0 + ($1.validDuration ?? 0) }
            self.exportStatus = "Joining \(infos.count) files…"
            let res = await Tools.run(ffmpeg, args, cancel: token) { line in
                guard line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)), total > 0 else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self.exportProgress = min(1, us / 1_000_000 / total) } }
            }
            self.exporting = false
            if res.ok, !token.isCancelled {
                var n = "\(infos.count) files joined, \(TimeFmt.format(total)) long"
                n += sameHeaders ? " — every packet copied exactly" : " — picture and sound copied; codec headers were added to keyframes because the files were encoded differently"
                if joinRestore { n += await Self.restoreDetailsNoteAsync(source: first.path, out: outPath) }
                if !mismatched.isEmpty { n += " — ⚠︎ these files have different track formats and may not play smoothly: \(mismatched.joined(separator: ", "))" }
                self.exportResults = [ExportResult(path: outPath, ok: true, note: n)]
            } else {
                try? FileManager.default.removeItem(atPath: outPath)
                self.exportResults = [ExportResult(path: outPath, ok: false, note: token.isCancelled ? "Stopped." : Self.friendlyError(res.errorSummary, format: format))]
            }
            self.showResults = true
        }
    }

    // MARK: Copy and apply edits

    func copyEdits() {
        guard hasFile, !segments.isEmpty else { note("Mark some parts first"); return }
        copiedEdits = EditRecipe(segments: segments, mode: mode.rawValue, layout: layout.rawValue, rotation: rotation,
                                 sourceName: fileName, sourceDuration: duration)
        note("Copied \(segments.count) part\(segments.count == 1 ? "" : "s"). Paste them onto another video, or apply them to other files.")
    }

    /// The copied parts placed on a video of a given length: same times, or stretched to fit.
    static func place(_ r: EditRecipe, onDuration d: Double, stretch: Bool) -> [Segment] {
        let k = stretch && r.sourceDuration > 0 && d > 0 ? d / r.sourceDuration : 1
        return r.segments.compactMap { s in
            var c = s
            c.id = UUID()
            c.start = max(0, s.start * k)
            c.end = d > 0 ? min(d, s.end * k) : s.end * k
            return c.end - c.start > 0.001 ? c : nil
        }
    }

    /// Asks "same times or stretch?" when the lengths differ by more than half a percent (or 0.5 s).
    static func askStretch(_ r: EditRecipe, target: Double, name: String) -> Bool? {
        guard r.sourceDuration > 0, target > 0, abs(target - r.sourceDuration) > max(0.5, r.sourceDuration * 0.005) else { return false }
        let a = NSAlert()
        a.messageText = "The lengths are different"
        a.informativeText = "The parts were marked on “\(r.sourceName)” (\(TimeFmt.format(r.sourceDuration))). “\(name)” is \(TimeFmt.format(target)).\n\nKeep the same times, or stretch the parts so they line up with the new length?"
        a.addButton(withTitle: "Keep the same times")
        a.addButton(withTitle: "Stretch to fit")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: return false
        case .alertSecondButtonReturn: return true
        default: return nil
        }
    }

    func pasteEdits() {
        guard let r = copiedEdits else { note("Copy edits from a video first"); return }
        guard hasFile, duration > 0 else { note("Open the video to paste the parts onto"); return }
        guard let stretch = Self.askStretch(r, target: duration, name: fileName) else { return }
        let segs = Self.place(r, onDuration: duration, stretch: stretch)
        guard !segs.isEmpty else { alertMessage = "None of the copied parts fall inside this video."; return }
        pushUndo()
        segments = segs
        currentID = segs.first?.id
        mode = ExportMode(rawValue: r.mode) ?? mode
        rotation = r.rotation
        note("Pasted \(segs.count) part\(segs.count == 1 ? "" : "s") from \(r.sourceName)")
    }

    /// One step: copy the current cuts and pick the videos to apply them to.
    func applyCurrentCutsToOtherVideos() {
        guard hasFile, !segments.isEmpty else { note("Mark some parts first"); return }
        copyEdits()
        showApplySheet = true
    }

    /// Opens the window where videos are dropped or added to get the copied cuts.
    func chooseFilesForEdits() {
        guard copiedEdits != nil else { note("Copy edits from a video first"); return }
        showApplySheet = true
    }

    /// What was dropped or picked: every file as it is (ffprobe decides whether it's a video, so
    /// renamed videos such as DJI .LRF proxies work), folders opened one level deep, keeping the
    /// files that look like video by their contents or name.
    static func videoFiles(in urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let items = (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                out += items.filter { looksLikeVideo($0) }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else {
                out.append(u)
            }
        }
        return out
    }

    /// A video by its first bytes (MP4/MOV family incl. .LRF/.LRV, Matroska/WebM, MPEG-TS, AVI,
    /// MPEG-PS, FLV) or, failing that, by a known video name ending.
    static func looksLikeVideo(_ u: URL) -> Bool {
        if let h = FileHandle(forReadingAtPath: u.path) {
            defer { try? h.close() }
            if let d = try? h.read(upToCount: 12), d.count >= 8 {
                let b = [UInt8](d)
                let box = String(bytes: b[4..<8], encoding: .ascii) ?? ""
                if ["ftyp", "moov", "mdat", "wide", "free", "skip"].contains(box) { return true }      // MP4 / MOV / LRF / LRV
                if b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3 { return true }        // Matroska / WebM
                if b[0] == 0x47, ["ts", "mts", "m2ts", "m2t", "tod"].contains(u.pathExtension.lowercased()) { return true } // MPEG-TS
                if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46, d.count >= 12,
                   String(bytes: b[8..<12], encoding: .ascii) == "AVI " { return true }                 // AVI
                if b[0] == 0x00 && b[1] == 0x00 && b[2] == 0x01 && b[3] == 0xBA { return true }        // MPEG-PS
                if b[0] == 0x46 && b[1] == 0x4C && b[2] == 0x56 { return true }                        // FLV
            }
        }
        if let t = UTType(filenameExtension: u.pathExtension.lowercased()), t.conforms(to: .movie) { return true }
        return ["mkv", "webm", "ts", "mts", "m2ts", "lrv", "lrf", "insv", "360"].contains(u.pathExtension.lowercased())
    }

    static func isVideoFile(_ u: URL) -> Bool { looksLikeVideo(u) }

    /// `stretch`: true = stretch the parts to each video's length when it differs, false = same times,
    /// nil = ask for each video whose length differs.
    func applyEdits(_ r: EditRecipe, to urls: [URL], stretch stretchChoice: Bool? = nil) {
        guard !exporting else { return }
        guard let ffmpeg = Tools.find("ffmpeg") else { alertMessage = AppError.toolsMissing.text; return }
        let token = CancelToken()
        exportCancel = token
        exporting = true
        exportedThisRun = []
        exportProgress = 0
        exportStatus = "Reading the files…"
        let recipeMode = ExportMode(rawValue: r.mode) ?? .keep
        let recipeLayout = OutputLayout(rawValue: r.layout) ?? .separate
        Task {
            var plans: [(MediaInfo, [Segment])] = []
            var results: [ExportResult] = []
            for u in urls {
                guard case .success(let info) = await Tools.probe(u.path), let d = info.validDuration else {
                    results.append(ExportResult(path: u.path, ok: false, note: "This file couldn't be read as a video."))
                    continue
                }
                let differs = r.sourceDuration > 0 && abs(d - r.sourceDuration) > max(0.5, r.sourceDuration * 0.005)
                let stretch: Bool
                if let c = stretchChoice { stretch = c && differs }
                else if let asked = Self.askStretch(r, target: d, name: u.lastPathComponent) { stretch = asked }
                else { continue }
                plans.append((info, Self.place(r, onDuration: d, stretch: stretch)))
            }
            for (fi, plan) in plans.enumerated() {
                if token.isCancelled { break }
                let (info, segs) = plan
                let d = info.validDuration ?? 0
                let chosen = segs.filter { $0.include }
                var ranges: [(Double, Double, String)] = recipeMode == .keep ? chosen.map { ($0.start, $0.end, $0.label) }
                    : CutPlanner.invert(chosen.map { ($0.start, $0.end) }, duration: d).map { ($0.0, $0.1, "") }
                ranges = ranges.filter { $0.1 - $0.0 > 0.001 }
                let fname = (info.path as NSString).lastPathComponent
                guard !ranges.isEmpty else { results.append(ExportResult(path: info.path, ok: false, note: "No parts fall inside this file.")); continue }
                let format = CutPlanner.defaultFormat(for: info)
                let canEmbed = CutPlanner.movencFormats.contains(format) && format != "mov"
                let dataOrd = canEmbed ? info.streams.filter { $0.isUnknownData }.map { $0.index } : []
                let streams = info.streams.filter { !($0.isUnknownData && format != "mov") }.map { $0.index }
                let dropped = canEmbed ? 0 : info.streams.filter { $0.isUnknownData && format != "mov" }.count
                let fileKeyframes: [Double] = (!dataOrd.isEmpty && self.keyframeCut)
                    ? await Tools.keyframes(path: info.path, streamIndex: info.firstVideo?.index ?? 0, cancel: token) : []
                var applyPieces: [(Double, Double)] = []
                var applyInfos: [MediaInfo] = []
                let restoreA = self.keepOriginalDetails && CutPlanner.movencFormats.contains(format) && info.formats.contains("mov")
                let skipCoverA = restoreA && MP4Tracks.hasCoverInMetadata(info.path)
                var opts = CutPlanner.CutOptions()
                opts.keyframeCut = self.keyframeCut; opts.keepMetadata = self.keepMetadata; opts.keepChapters = self.keepChapters
                opts.fastStart = self.fastStart; opts.outFormat = format; opts.rotation = r.rotation
                opts.skipCover = self.keepOriginalDetails && CutPlanner.movencFormats.contains(format) && info.formats.contains("mov") && MP4Tracks.hasCoverInMetadata(info.path)
                let ext = CutPlanner.outExtension(inputPath: info.path, format: format, defaultFormat: format)
                let dir: String = {
                    var isDir: ObjCBool = false
                    if !self.outDir.isEmpty, FileManager.default.fileExists(atPath: self.outDir, isDirectory: &isDir), isDir.boolValue,
                       FileManager.default.isWritableFile(atPath: self.outDir) { return self.outDir }
                    return (info.path as NSString).deletingLastPathComponent
                }()
                let merge = recipeLayout == .merged && ranges.count > 1
                let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("zerocut-apply-\(UUID().uuidString)")
                if merge { try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true) }
                var parts: [String] = []
                var failed = false
                let pad = String(ranges.count).count
                for (i, rg) in ranges.enumerated() {
                    if token.isCancelled { break }
                    self.exportStatus = "\(fname): part \(i + 1) of \(ranges.count) (file \(fi + 1) of \(plans.count))"
                    let num = String(i + 1)
                    let suffix = !rg.2.isEmpty ? "-" + CutPlanner.sanitize(rg.2) : (ranges.count > 1 ? "-seg" + String(repeating: "0", count: max(0, pad - num.count)) + num : "")
                    let name = CutPlanner.fileName(template: self.cutTemplate, inputPath: info.path, from: rg.0, to: rg.1, segSuffix: suffix,
                                                   ext: ext, segNum: i + 1, label: rg.2, epochMs: Int64(Date().timeIntervalSince1970 * 1000))
                    let out = merge ? tmpDir.appendingPathComponent("part\(i)\(ext)").path
                        : self.targetPath((dir as NSString).appendingPathComponent(name), input: info.path, replacing: false, allowDefer: false)
                    var o = opts
                    o.timecode = info.startTimecode.flatMap { CutPlanner.shiftTimecode($0, by: rg.0, fps: info.fps ?? 30) }
                    let args = CutPlanner.segmentArgs(info: info, keep: streams.filter { !dataOrd.contains($0) }, from: rg.0, to: rg.1, opts: o, outPath: out)
                    self.addLog(Tools.commandLine("ffmpeg", args))
                    let res = await Tools.run(ffmpeg, args, cancel: token)
                    if !res.ok {
                        try? FileManager.default.removeItem(atPath: out)
                        if !token.isCancelled { results.append(ExportResult(path: info.path, ok: false, note: Self.friendlyError(res.errorSummary, format: format))) }
                        failed = true
                        if merge { break } else { continue }
                    }
                    let realStart = rg.0 <= 0 ? 0 : (fileKeyframes.last { $0 <= rg.0 + 1e-6 } ?? rg.0)
                    var plen = rg.1 - rg.0
                    if case .success(let oi) = await Tools.probe(out) { plen = oi.firstVideo?.duration ?? oi.validDuration ?? plen; applyInfos.append(oi) }
                    applyPieces.append((realStart, plen))
                    var extra = dropped > 0 ? " — \(dropped) camera data track(s) left out (this format can't hold them)" : ""
                    if !merge && !dataOrd.isEmpty { extra += await " — " + Self.embedCameraDataAsync(source: info.path, ordinals: dataOrd, pieces: [(realStart, plen)], out: out) }
                    if !merge && restoreA { extra += await Self.restoreDetailsNoteAsync(source: info.path, out: out) }
                    self.applyDates(from: info.path, to: out, start: rg.0)
                    parts.append(out)
                    if !merge {
                        results.append(ExportResult(path: out, ok: true, note: "from \(fname): \(TimeFmt.format(rg.0)) → \(TimeFmt.format(rg.1))" + extra))
                    }
                    self.exportProgress = (Double(fi) + Double(i + 1) / Double(ranges.count)) / Double(max(1, plans.count))
                }
                if merge, !failed, !token.isCancelled, parts.count == ranges.count {
                    let list = tmpDir.appendingPathComponent("list.txt")
                    try? CutPlanner.concatListText(parts, durations: applyInfos.count == parts.count ? CutPlanner.seamlessDurations(applyInfos) : []).write(to: list, atomically: true, encoding: .utf8)
                    var idx = Array(0..<streams.count)
                    if let first = parts.first, case .success(let pi) = await Tools.probe(first) { idx = pi.streams.filter { !$0.isTimecode && !$0.isAttachedPic }.map { $0.index } }
                    let coverIdx = streams.first { id in info.streams.first { $0.index == id }?.isAttachedPic == true }
                    let mname = CutPlanner.fileName(template: self.mergedTemplate, inputPath: info.path, from: ranges.first?.0 ?? 0, to: ranges.last?.1 ?? 0,
                                                    segSuffix: "", ext: ext, segNum: 1, label: "", epochMs: Int64(Date().timeIntervalSince1970 * 1000))
                    let mpath = self.targetPath((dir as NSString).appendingPathComponent(mname), input: info.path, replacing: false, allowDefer: false)
                    let args = CutPlanner.concatArgs(listFile: list.path, streamIndices: idx, metadataFrom: self.keepMetadata ? info.path : nil,
                                                     chaptersFile: nil, outFormat: format, fastStart: self.fastStart, outPath: mpath, exactPackets: true,
                                                     timecode: info.startTimecode.flatMap { CutPlanner.shiftTimecode($0, by: ranges.first?.0 ?? 0, fps: info.fps ?? 30) },
                                                     cover: skipCoverA ? nil : coverIdx.map { (info.path, $0) })
                    self.addLog(Tools.commandLine("ffmpeg", args))
                    let res = await Tools.run(ffmpeg, args, cancel: token)
                    if res.ok {
                        var extra = ""
                        if !dataOrd.isEmpty { extra = await " — " + Self.embedCameraDataAsync(source: info.path, ordinals: dataOrd, pieces: applyPieces, out: mpath) }
                        if restoreA { extra += await Self.restoreDetailsNoteAsync(source: info.path, out: mpath) }
                        self.applyDates(from: info.path, to: mpath, start: ranges.first?.0 ?? 0)
                        results.append(ExportResult(path: mpath, ok: true, note: "from \(fname): \(ranges.count) parts joined" + extra))
                    } else {
                        try? FileManager.default.removeItem(atPath: mpath)
                        results.append(ExportResult(path: info.path, ok: false, note: Self.friendlyError(res.errorSummary, format: format)))
                    }
                }
                if merge { try? FileManager.default.removeItem(at: tmpDir) }
            }
            self.exporting = false
            self.exportStatus = ""
            if token.isCancelled { results.append(ExportResult(path: "", ok: false, note: "Stopped. Unfinished files were removed.")) }
            self.exportResults = results
            self.showResults = !results.isEmpty
        }
    }

    // MARK: Diagnostics

    /// Collects what's needed to find a problem into a zip on the Desktop and shows it in Finder:
    /// app and macOS versions, ffmpeg versions, settings, the open video's details, ZeroCut's logs
    /// and any macOS crash reports for ZeroCut. No videos are included.
    func saveDiagnosticReport() {
        let infoText: String = {
            var t = "ZeroCut \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"
            if let c = Bundle.main.infoDictionary?["ZeroCutCommit"] as? String { t += " (\(c))" }
            t += "\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
            var size = 0; sysctlbyname("hw.model", nil, &size, nil, 0)
            var model = [CChar](repeating: 0, count: max(size, 1)); sysctlbyname("hw.model", &model, &size, nil, 0)
            t += "\nMac \(String(cString: model)), \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB memory"
            if let i = info {
                t += "\n\nOpen video: \(i.path)\n\(i.formatName), \(TimeFmt.format(i.validDuration ?? 0)), \(ByteCountFormatter.string(fromByteCount: i.size ?? 0, countStyle: .file))"
                for st in i.streams { t += "\n  track \(st.index) \(st.kindLabel): \(st.details)" }
                t += "\nParts: \(segments.count), mode \(mode.rawValue), layout \(layout.rawValue), format \(effectiveFormat)"
            }
            return t
        }()
        let logLines = log
        note("Collecting a diagnostic report…")
        Task {
            let zip: URL? = await Self.offMain { Self.buildDiagnostics(info: infoText, log: logLines) }
            if let zip {
                self.note("Diagnostic report saved: \(zip.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([zip])
            } else {
                self.alertMessage = "The diagnostic report couldn't be saved."
            }
        }
    }

    nonisolated static func buildDiagnostics(info: String, log: [String]) -> URL? {
        let fm = FileManager.default
        let stamp: String = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"; return f.string(from: Date()) }()
        let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = fm.temporaryDirectory.appendingPathComponent("ZeroCut-diagnostics-\(stamp)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var about = info + "\n\nVideo tools:"
        for tool in ["ffmpeg", "ffprobe"] {
            if let exe = Tools.find(tool) {
                let r = Tools.runBlocking(exe, ["-hide_banner", "-version"], cancel: nil, onStdoutLine: nil)
                about += "\n  \(exe.path): " + (String(decoding: r.stdout, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? "?")
            } else { about += "\n  \(tool): not found" }
        }
        try? about.write(to: dir.appendingPathComponent("about.txt"), atomically: true, encoding: .utf8)
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("this-session.log"), atomically: true, encoding: .utf8)
        if let domain = Bundle.main.bundleIdentifier, let prefs = UserDefaults.standard.persistentDomain(forName: domain) {
            let text = prefs.keys.sorted().map { k in "\(k) = \(String(describing: prefs[k] ?? ""))" }.joined(separator: "\n")
            try? text.write(to: dir.appendingPathComponent("settings.txt"), atomically: true, encoding: .utf8)
        }
        let logs = CrashLog.folder
        for name in ["zerocut.log", "zerocut.old.log", "crash.log"] {
            let src = logs.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) { try? fm.copyItem(at: src, to: dir.appendingPathComponent(name)) }
        }
        let reports = fm.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Logs/DiagnosticReports")
        if let reports {
            let crashDir = dir.appendingPathComponent("crash-reports")
            for sub in [reports, reports.appendingPathComponent("Retired")] {
                for f in (try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("ZeroCut") {
                    try? fm.createDirectory(at: crashDir, withIntermediateDirectories: true)
                    try? fm.copyItem(at: f, to: crashDir.appendingPathComponent(f.lastPathComponent))
                }
            }
        }
        let zip = desktop.appendingPathComponent("ZeroCut-diagnostics-\(stamp).zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--norsrc", "--keepParent", dir.path, zip.path]
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        try? fm.removeItem(at: dir)
        return p.terminationStatus == 0 ? zip : nil
    }

    // MARK: Keyboard (shortcuts are listed in README.md)

    func handleKey(_ e: NSEvent) -> Bool {
        if let r = e.window?.firstResponder, r is NSTextView || r is NSTextField { return false }
        if e.window?.attachedSheet != nil { return false }
        let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
        let cmd = flags.contains(.command) || flags.contains(.control)
        let shift = flags.contains(.shift)
        let opt = flags.contains(.option)
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""

        switch e.keyCode {
        case 123: // left
            if cmd && shift { seekBy(-bigSeekStep) } else if cmd { seekBy(-max(1, duration * 0.01)) }
            else if opt { seekKeyframe(-1) } else if shift { jumpCutStart() } else { seekBy(-seekStep) }
            return hasFile
        case 124: // right
            if cmd && shift { seekBy(bigSeekStep) } else if cmd { seekBy(max(1, duration * 0.01)) }
            else if opt { seekKeyframe(1) } else if shift { jumpCutEnd() } else { seekBy(seekStep) }
            return hasFile
        case 126: // up
            if cmd { setZoom(zoom * 1.5) } else if opt { volume = min(1, volume + 0.1) } else { jumpSegment(-1) }
            return hasFile
        case 125: // down
            if cmd { setZoom(zoom / 1.5) } else if opt { volume = max(0, volume - 0.1) } else { jumpSegment(1) }
            return hasFile
        case 49: togglePlay(); return hasFile // space
        case 51, 117: if hasFile { removeSegment() }; return hasFile // backspace / delete
        case 115: seek(0); return hasFile // home
        case 119: seek(duration); return hasFile // end
        default: break
        }
        if cmd {
            if chars == "z" { if shift { redo() } else { undo() }; return true }
            if shift && chars == "c" { copyEdits(); return true }
            if chars == "b" { splitAtPlayhead(); return true }
            if shift && chars == "v" { pasteEdits(); return true }
            return false
        }
        switch chars {
        case "i": setStart()
        case "o": setEnd()
        case "b": if shift { tool = tool == .blade ? .select : .blade; note(tool == .blade ? "Blade tool: click a part to cut it there" : "Select tool") } else { splitAtPlayhead() }
        case "a": tool = .select; note("Select tool")
        case "n": snapping.toggle(); note(snapping ? "Snapping on" : "Snapping off")
        case "k": play()
        case "j": changeRate(faster: false, more: shift)
        case "l": changeRate(faster: true, more: shift)
        case ",": stepFrame(-1)
        case ".": stepFrame(1)
        case "c": snapshot()
        case "e": if hasFile { showExportSheet = true }
        case "m": muted.toggle()
        case "r": rotation = (rotation + 90) % 360; note(rotation == 0 ? "No rotation" : "Rotated \(rotation)° (saved as a tag; picture is not re-encoded)")
        case "+", "=": if shift || chars == "+" { addSegment() } else { return false }
        case "?", "/": if shift || chars == "?" { showShortcuts.toggle() } else { return false }
        case "z": setZoom(zoom > 1 ? 1 : 10)
        default: return false
        }
        return true
    }
}
#endif
