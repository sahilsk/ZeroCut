#if os(macOS)
@testable import ZeroCutCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Side panel

struct SidePanel: View {
    @ObservedObject var state: AppState
    @Binding var tab: Int

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Parts").tag(0)
                Text("Tracks").tag(1)
                Text("File").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()
            switch tab {
            case 1: TracksPanel(state: state)
            case 2: FilePanel(state: state)
            default: PartsPanel(state: state)
            }
        }
        .background(Theme.panel)
    }
}

struct PartsPanel: View {
    @ObservedObject var state: AppState
    @State private var splitCount = "4"
    @State private var splitSeconds = "60"
    @State private var showSplit = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Picker("", selection: $state.mode) {
                    ForEach(ExportMode.allCases) { Text($0 == .keep ? "Keep marked" : "Remove marked").tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Keep the marked parts, or cut them out and keep everything else")
                Spacer()
                Menu {
                    Button("Add a part at the playhead") { state.addSegment() }
                    Button("Split the part at the playhead") { state.splitAtPlayhead() }
                    Divider()
                    Button("Split into equal parts / by length…") { showSplit = true }
                    Button("Make parts from chapters") { state.segmentsFromChapters() }.disabled(state.info?.chapters.isEmpty ?? true)
                    Button("Move part starts to keyframes") { state.snapStartsToKeyframes() }.disabled(state.keyframes.isEmpty)
                    Divider()
                    Button("Copy edits  ⇧⌘C") { state.copyEdits() }.disabled(state.segments.isEmpty)
                    Button("Paste edits  ⇧⌘V") { state.pasteEdits() }.disabled(state.copiedEdits == nil || !state.hasFile)
                    Button("Apply copied edits to other files…") { state.chooseFilesForEdits() }.disabled(state.copiedEdits == nil)
                    Divider()
                    Button("Sort parts by time") { state.sortSegments() }
                    Button("Tick all") { state.setAllIncluded(true) }
                    Button("Untick all") { state.setAllIncluded(false) }
                    Divider()
                    Button("Undo  ⌘Z") { state.undo() }.disabled(!state.canUndo)
                    Button("Redo  ⇧⌘Z") { state.redo() }.disabled(!state.canRedo)
                    Divider()
                    Button("Start over (one part, whole file)") { state.resetSegments() }
                } label: { Image(systemName: "slider.horizontal.3") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("More ways to make parts")
            }
            .padding(.horizontal, 8).padding(.vertical, 6)

            if state.segments.isEmpty {
                Spacer()
                Text(state.hasFile ? "No parts yet. Press I and O to mark one." : "Open a file to start marking parts.")
                    .font(.callout).foregroundColor(.secondary).multilineTextAlignment(.center).padding()
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(state.segments.enumerated()), id: \.element.id) { idx, seg in
                                SegmentRow(state: state, seg: seg, number: idx + 1, count: state.segments.count)
                                    .id(seg.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: state.currentID) { id in
                        if let id { withAnimation { proxy.scrollTo(id) } }
                    }
                }
            }
            Divider()
            summary
        }
        .sheet(isPresented: $showSplit) { splitSheet }
    }

    var summary: some View {
        let ranges = state.plannedRanges()
        let total = ranges.reduce(0) { $0 + ($1.end - $1.start) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(ranges.count) part\(ranges.count == 1 ? "" : "s") · \(TimeFmt.format(total)) in total")
                .font(.caption)
            Text(state.mode == .keep ? "Ticked parts are kept." : "Ticked parts are cut out; the rest is kept.")
                .font(.caption2).foregroundColor(.secondary)
            Picker("Export as", selection: $state.layout) {
                Text("One file (gaps removed)").tag(OutputLayout.merged)
                Text("Separate files").tag(OutputLayout.separate)
            }
            .pickerStyle(.segmented)
            .help("Join the parts into one video, or write each part as its own file")
            Button { state.applyCurrentCutsToOtherVideos() } label: {
                Label("Apply these cuts to another video…", systemImage: "doc.on.doc.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!state.hasFile || state.segments.isEmpty)
            .help("Cut other videos (for example a proxy of this one) at the same times, without re-encoding")
            if let c = state.copiedEdits, state.hasFile, c.sourceName != state.fileName {
                Button { state.pasteEdits() } label: {
                    Label("Paste the cuts copied from \(c.sourceName)", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
    }

    var splitSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Split the whole file").font(.headline)
            HStack {
                Text("Into")
                TextField("", text: $splitCount).frame(width: 60).textFieldStyle(.roundedBorder)
                Text("equal parts")
                Spacer()
                Button("Split") {
                    if let n = Int(splitCount) { state.splitEvenly(n); showSplit = false } else { state.note("Type a whole number") }
                }
            }
            HStack {
                Text("Every")
                TextField("", text: $splitSeconds).frame(width: 80).textFieldStyle(.roundedBorder)
                Text("(seconds or mm:ss)")
                Spacer()
                Button("Split") {
                    if let s = TimeFmt.parse(splitSeconds) { state.splitEvery(s); showSplit = false } else { state.note("Type a length like 30 or 1:30") }
                }
            }
            Text("This replaces the current parts (you can undo it). Each part will still start on a keyframe when exported.")
                .font(.caption).foregroundColor(.secondary)
            HStack { Spacer(); Button("Close") { showSplit = false }.keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct SegmentRow: View {
    @ObservedObject var state: AppState
    let seg: Segment
    let number: Int
    let count: Int
    @State private var label = ""

    var isCurrent: Bool { seg.id == state.currentID }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(segColor(seg.colorIndex)).frame(width: 5)
            Toggle("", isOn: Binding(get: { seg.include }, set: { state.setInclude(seg.id, $0) }))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .help(state.mode == .keep ? "Export this part" : "Cut this part out")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("\(number)").font(.system(size: 12, weight: .bold, design: .monospaced))
                    TextField("Name (optional)", text: $label, onCommit: { state.setLabel(seg.id, label) })
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .onAppear { label = seg.label }
                        .onChange(of: seg.label) { label = $0 }
                    Spacer(minLength: 0)
                    Text(TimeFmt.format(seg.length)).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                }
                HStack(spacing: 4) {
                    TimeField(value: seg.start) { state.setTimes(seg.id, start: $0, end: nil) }
                    Image(systemName: "arrow.right").font(.system(size: 9)).foregroundColor(.secondary)
                    TimeField(value: seg.end) { state.setTimes(seg.id, start: nil, end: $0) }
                    Spacer(minLength: 0)
                    Menu {
                        Button("Go to start") { state.selectSegment(seg.id); state.seek(seg.start) }
                        Button("Go to end") { state.selectSegment(seg.id); state.seek(seg.end) }
                        Button("Play this part") { state.selectSegment(seg.id); state.seek(seg.start); state.play() }
                        Divider()
                        Button("Duplicate") { state.duplicateSegment(seg.id) }
                        Button("Move up") { state.moveSegment(seg.id, by: -1) }.disabled(number == 1)
                        Button("Move down") { state.moveSegment(seg.id, by: 1) }.disabled(number == count)
                        Divider()
                        Button("Delete") { state.removeSegment(seg.id) }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
            }
        }
        .padding(8)
        .background(isCurrent ? Color.white.opacity(0.10) : Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isCurrent ? segColor(seg.colorIndex).opacity(0.8) : .clear, lineWidth: 1))
        .opacity(seg.include ? 1 : 0.55)
        .contentShape(Rectangle())
        .onTapGesture { state.selectSegment(seg.id); state.seek(seg.start) }
    }
}

/// A time that can be typed; Return or leaving the field applies it.
struct TimeField: View {
    let value: Double
    let commit: (Double) -> String?
    @State private var text = ""
    @State private var editing = false
    @State private var bad = false

    var body: some View {
        TextField("", text: $text, onEditingChanged: { e in
            editing = e
            if !e { apply() }
        })
        .onSubmit { apply() }
        .font(.system(size: 11, design: .monospaced))
        .textFieldStyle(.roundedBorder)
        .frame(width: 110)
        .foregroundColor(bad ? .red : .primary)
        .onAppear { text = TimeFmt.format(value) }
        .onChange(of: value) { v in if !editing { text = TimeFmt.format(v) } }
    }

    private func apply() {
        guard let t = TimeFmt.parse(text) else { bad = true; text = TimeFmt.format(value); return }
        if let err = commit(t) {
            bad = true
            NSSound.beep()
            text = TimeFmt.format(value)
            _ = err
        } else {
            bad = false
            text = TimeFmt.format(t)
        }
    }
}

struct TracksPanel: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let info = state.info {
                HStack {
                    Button("Keep all") { state.keptStreams = Set(info.streams.map { $0.index }) }
                    Button("Like the original app") { state.keptStreams = Set(info.streams.filter { $0.keptByOriginal }.map { $0.index }) }
                    Button("Only first video + audio") {
                        var s = Set<Int>()
                        if let v = info.streams.first(where: { $0.isRealVideo }) { s.insert(v.index) }
                        if let a = info.streams.first(where: { $0.codecType == "audio" }) { s.insert(a.index) }
                        state.keptStreams = s
                    }
                }
                .controlSize(.small)
                .padding(8)
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(info.streams) { s in
                            HStack(alignment: .top, spacing: 8) {
                                Toggle("", isOn: Binding(get: { state.keptStreams.contains(s.index) }, set: { on in
                                    if on { state.keptStreams.insert(s.index) } else { state.keptStreams.remove(s.index) }
                                })).labelsHidden().toggleStyle(.checkbox)
                                Image(systemName: s.symbol).frame(width: 18).foregroundColor(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Track \(s.index) · \(s.kindLabel)").font(.system(size: 12, weight: .semibold))
                                    Text(s.details).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(2)
                                    if s.isTimecode {
                                        Text("Rebuilt in the new file with the right starting time").font(.system(size: 10)).foregroundColor(.green.opacity(0.85))
                                    } else if s.isUnknownData {
                                        Text("Camera data: copied exactly into MP4 and MOV files (MKV can't hold it)").font(.system(size: 10)).foregroundColor(.orange)
                                    }
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            .opacity(state.keptStreams.contains(s.index) ? 1 : 0.5)
                        }
                    }
                    .padding(8)
                }
                Text("Every track is kept by default and copied exactly as it is. Untick a track to leave it out of the new file.")
                    .font(.caption2).foregroundColor(.secondary).padding(10)
            } else {
                Spacer()
                Text("Open a file to see its tracks.").font(.callout).foregroundColor(.secondary).frame(maxWidth: .infinity)
                Spacer()
            }
        }
    }
}

struct FilePanel: View {
    @ObservedObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let info = state.info {
                    row("File", (info.path as NSString).lastPathComponent)
                    row("Folder", (info.path as NSString).deletingLastPathComponent)
                    row("Format", info.formatLongName.isEmpty ? info.formatName : "\(info.formatLongName) (\(info.formatName))")
                    row("Length", TimeFmt.format(state.duration))
                    row("Size", ByteCountFormatter.string(fromByteCount: info.size ?? 0, countStyle: .file))
                    if let b = info.bitRate { row("Bit rate", "\(b / 1000) kb/s") }
                    row("Tracks", "\(info.streams.count)")
                    row("Keyframes", state.keyframesLoading ? "finding…" : "\(state.keyframes.count)")
                    if let fps = info.fps { row("Frame rate", String(format: "%.3f fps", fps)) }
                    row("Player", {
                        switch state.preview {
                        case .original: return "Playing the original"
                        case .proxy: return "Playing a preview copy (export uses the original)"
                        case .making: return "Making a preview copy…"
                        case .failed: return "No preview available"
                        case .none: return "—"
                        }
                    }())
                    Divider()
                    HStack {
                        Text("Chapters (\(info.chapters.count))").font(.headline)
                        Spacer()
                        if !info.chapters.isEmpty { Button("Make parts") { state.segmentsFromChapters() }.controlSize(.small) }
                    }
                    ForEach(Array(info.chapters.enumerated()), id: \.offset) { i, c in
                        HStack {
                            Text(c.title.isEmpty ? "Chapter \(i + 1)" : c.title).font(.caption)
                            Spacer()
                            Text("\(TimeFmt.format(c.start)) – \(TimeFmt.format(c.end))").font(.caption.monospacedDigit()).foregroundColor(.secondary)
                        }
                    }
                    Divider()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: info.path)]) }
                } else {
                    Text("Open a file to see its details.").font(.callout).foregroundColor(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.caption).foregroundColor(.secondary).frame(width: 80, alignment: .leading)
            Text(v).font(.caption).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Sheets

struct ExportSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let names = state.plannedNames()
        let ranges = state.plannedRanges()
        VStack(alignment: .leading, spacing: 0) {
            Text("Export").font(.title2.bold()).padding([.horizontal, .top], 20)
            if state.changedOnDisk {
                Label("This video changed on disk. Refresh it (orange bar) before exporting.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundColor(.orange).padding(.horizontal, 20).padding(.top, 4)
            }
            Text("The picture, sound and every kept track are copied exactly — nothing is re-encoded, so quality can't change.")
                .font(.caption).foregroundColor(.secondary).padding(.horizontal, 20).padding(.top, 2)
            Form {
                Section {
                    Picker("What to keep", selection: $state.mode) {
                        ForEach(ExportMode.allCases) { Text($0.label).tag($0) }
                    }
                    LayoutChooser(state: state, partCount: ranges.count)
                    Picker("Format", selection: $state.outFormat) {
                        Text("Same as the original (\(OutputFormat.extFor(state.defaultFormat).uppercased()))").tag("")
                        ForEach(OutputFormat.all) { f in Text(f.label).tag(f.id) }
                    }
                }
                Section("Where to save") {
                    HStack {
                        Text("Folder")
                        Text(state.replaceOriginal && state.singleOutput ? "Same place as the original" : (state.outDir.isEmpty ? "Same folder as the original" : state.outDir))
                            .lineLimit(1).truncationMode(.middle).foregroundColor(.secondary)
                        Spacer()
                        Button("Choose location and name…") { state.chooseSaveLocation() }
                        if !state.outDir.isEmpty { Button("Reset") { state.outDir = "" } }
                    }
                    .disabled(state.replaceOriginal && state.singleOutput)
                    if state.singleOutput {
                        HStack {
                            Text("File name")
                            TextField(state.defaultSingleName(), text: $state.saveName)
                                .font(.system(size: 12, design: .monospaced))
                                .disabled(state.replaceOriginal)
                            if !state.saveName.isEmpty { Button("Default") { state.saveName = "" }.controlSize(.small) }
                        }
                        Toggle("Replace the original file (same name, dates and tags; the old one goes to the Trash)", isOn: $state.replaceOriginal)
                    } else {
                        Text("Each part is named with the pattern below.").font(.caption).foregroundColor(.secondary)
                    }
                    Picker("If a file with that name already exists", selection: $state.existingPolicy) {
                        ForEach(AppState.ExistingFile.allCases) { Text($0.label).tag($0) }
                    }
                    .disabled(state.replaceOriginal && state.singleOutput)
                    let camData = (state.info?.streams ?? []).filter { state.keptStreams.contains($0.index) && $0.isUnknownData }
                    if !camData.isEmpty && CutPlanner.movencFormats.contains(state.effectiveFormat) {
                        Label("\(camData.count) camera data track\(camData.count == 1 ? "" : "s") (\(camData.compactMap { $0.title }.joined(separator: ", "))) will be copied into the \(OutputFormat.extFor(state.effectiveFormat).uppercased()) exactly.",
                              systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundColor(.green)
                    }
                    let bad = state.unwritableTracks(format: state.effectiveFormat)
                    if !bad.isEmpty {
                        let fmt = OutputFormat.extFor(state.effectiveFormat).uppercased()
                        Label(state.dataTrackChoice == "drop" ? "Saved as \(fmt). \(bad.count) camera data track(s) will be left out (\(fmt) can't hold them)."
                              : state.dataTrackChoice == "mov" ? "Saved as MOV to keep \(bad.count) camera data track(s)."
                              : "\(bad.count) camera data track(s) fit only in MOV. You'll be asked: keep \(fmt), or save as MOV.",
                              systemImage: "info.circle.fill")
                            .font(.caption).foregroundColor(.orange)
                    }
                }
                Section("Cutting") {
                    Toggle("Start each part on the keyframe before it (recommended, plays everywhere)", isOn: $state.keyframeCut)
                    Toggle("Keep the file's tags and details (title, date, location…)", isOn: $state.keepMetadata)
                    Toggle("Keep chapters", isOn: $state.keepChapters)
                    Toggle("Make it start playing faster on the web (MP4/MOV)", isOn: $state.fastStart)
                    if state.layout == .merged {
                        Toggle("Add a chapter for each part in the joined file", isOn: $state.segmentsToChapters)
                        Toggle("Delete the separate parts after joining", isOn: $state.deletePartsAfterMerge)
                    }
                    Toggle("Check each new file afterwards (same tracks, untouched)", isOn: $state.checkOutputs)
                    Toggle("Keep the original's file details (encoder name, maker tags, thumbnails, track order)", isOn: $state.keepOriginalDetails)
                    Toggle("Give new files the original's dates", isOn: $state.keepFileDates)
                    if state.keepFileDates {
                        Picker("Dates", selection: $state.dateMode) {
                            Text("Exactly the original's").tag("same")
                            Text("The original's, moved on by where the part starts").tag("offset")
                        }
                    }
                    Stepper("Shift starts by \(state.adjustStartFrames) frame(s)", value: $state.adjustStartFrames, in: -50...50)
                    Stepper("Shift ends by \(state.adjustEndFrames) frame(s)", value: $state.adjustEndFrames, in: -50...50)
                }
                Section(state.singleOutput ? "Name pattern (used when the name box is empty)" : "File names") {
                    TextField("Name pattern", text: $state.cutTemplate)
                        .font(.system(size: 11, design: .monospaced))
                    if state.layout == .merged {
                        TextField("Joined file name", text: $state.mergedTemplate)
                            .font(.system(size: 11, design: .monospaced))
                    }
                    HStack {
                        Text("Words you can use: ${FILENAME} ${CUT_FROM} ${CUT_TO} ${SEG_SUFFIX} ${SEG_NUM} ${SEG_LABEL} ${EXT} ${EPOCH_MS}")
                            .font(.caption2).foregroundColor(.secondary)
                        Spacer()
                        Button("Default") { state.cutTemplate = AppState.defaultCutTemplate; state.mergedTemplate = AppState.defaultMergedTemplate }.controlSize(.small)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(names.prefix(6).enumerated()), id: \.offset) { _, n in
                            Text(n).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        }
                        if names.count > 6 { Text("… and \(names.count - 6) more").font(.caption2).foregroundColor(.secondary) }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Text("\(ranges.count) part\(ranges.count == 1 ? "" : "s") · \(state.keptStreamList.count) track\(state.keptStreamList.count == 1 ? "" : "s")")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(state.replaceOriginal && state.singleOutput ? "Replace original" : "Export") { state.exportWithChecks() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(ranges.isEmpty || state.keptStreamList.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 640, height: 720)
    }
}

struct ResultsSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let ok = state.exportResults.filter { $0.ok }.count
            let failed = state.exportResults.filter { !$0.ok }.count
            HStack {
                Image(systemName: failed == 0 && ok > 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title).foregroundColor(failed == 0 && ok > 0 ? .green : .orange)
                Text(failed == 0 && ok > 0 ? "Done — \(ok) file\(ok == 1 ? "" : "s") written" : "\(ok) written, \(failed) problem\(failed == 1 ? "" : "s")")
                    .font(.title3.bold())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(state.exportResults) { r in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Image(systemName: r.ok ? "checkmark" : "xmark").foregroundColor(r.ok ? .green : .red)
                                Text(r.path.isEmpty ? "Export" : (r.path as NSString).lastPathComponent).font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if r.ok { Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)]) }.controlSize(.small) }
                            }
                            Text(r.note).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                        }
                        .padding(8)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            HStack {
                Button("Command log") { dismiss(); DispatchQueue.main.async { state.showLog = true } }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
    }
}

struct JoinSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var details: [URL: MediaInfo] = [:]
    @State private var unreadable: Set<URL> = []

    /// What has to match for a clean join: the kind of each track (codec), and picture size.
    private func signature(_ i: MediaInfo) -> String {
        i.streams.filter { !$0.isTimecode && !$0.isAttachedPic && !$0.isUnknownData }
            .map { s in s.codecType == "video" ? "\(s.codecName) \(s.width ?? 0)×\(s.height ?? 0)" : s.codecName }
            .joined(separator: " + ")
    }

    var body: some View {
        let firstSig = files.first.flatMap { details[$0] }.map(signature)
        let total = files.compactMap { details[$0]?.validDuration }.reduce(0, +)
        let mismatches = files.filter { u in details[u].map(signature).map { $0 != firstSig } ?? false }.count
        VStack(alignment: .leading, spacing: 12) {
            Text("Join videos into one").font(.title2.bold())
            HStack(alignment: .top, spacing: 18) {
                step("1", "Add videos", "Use “Add files…” or drop them here.")
                step("2", "Put them in order", "The arrows move a video up or down.")
                step("3", "Join", "One new file is made: video 1, then 2, then 3…")
            }
            Text("Nothing is re-encoded, so the quality stays exactly the same, and your originals aren't changed. This works when the videos were recorded the same way (same camera or app, same picture size), for example a recording split into several files by the camera.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(Array(files.enumerated()), id: \.offset) { i, u in
                    HStack {
                        Text("\(i + 1).").font(.caption.monospacedDigit())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            if let d = details[u] {
                                let ok = signature(d) == firstSig
                                Label("\(TimeFmt.format(d.validDuration ?? 0)) · \(signature(d))" + (ok || i == 0 ? "" : " — different from video 1, may not play smoothly"),
                                      systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundColor(ok ? .green : .orange)
                            } else if unreadable.contains(u) {
                                Label("Can't be read as a video", systemImage: "xmark.octagon.fill").font(.caption2).foregroundColor(.red)
                            } else {
                                Text("Checking…").font(.caption2).foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Button { if i > 0 { files.swapAt(i, i - 1) } } label: { Image(systemName: "arrow.up") }.disabled(i == 0)
                        Button { if i < files.count - 1 { files.swapAt(i, i + 1) } } label: { Image(systemName: "arrow.down") }.disabled(i == files.count - 1)
                        Button { files.remove(at: i) } label: { Image(systemName: "trash") }
                    }
                    .buttonStyle(.borderless)
                }
            }
            .frame(minHeight: 200)
            .overlay {
                if files.isEmpty {
                    Text("Drop videos here, or use “Add files…”").foregroundColor(.secondary)
                }
            }
            .task(id: files) {
                for u in files where details[u] == nil && !unreadable.contains(u) {
                    if case .success(let i) = await Tools.probe(u.path) { details[u] = i } else { unreadable.insert(u) }
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
                for p in providers {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        if let url { DispatchQueue.main.async { files.append(url) } }
                    }
                }
                return true
            }
            if files.count >= 2 {
                HStack {
                    Image(systemName: mismatches == 0 && unreadable.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(mismatches == 0 && unreadable.isEmpty ? .green : .orange)
                    Text(mismatches == 0 && unreadable.isEmpty
                         ? "These videos match. The joined file will be \(TimeFmt.format(total)) long."
                         : "\(mismatches + unreadable.count) video(s) don't match the first one. Joining may give a file that stutters or won't play.")
                        .font(.caption)
                }
            }
            HStack {
                Button("Add files…") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { files += panel.urls }
                }
                Button("Sort by name") { files.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } }
                    .disabled(files.count < 2)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Join \(files.count) videos") { state.joinFiles(files) }
                    .buttonStyle(.borderedProminent)
                    .disabled(files.count < 2)
            }
        }
        .padding(20)
        .frame(width: 620, height: 580)
        .onAppear { if let f = state.fileURL, files.isEmpty { files = [f] } }
    }

    private func step(_ n: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(n).font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                .frame(width: 24, height: 24).background(Circle().fill(Theme.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(text).font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ShortcutsSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    let keys: [(String, String)] = [
        ("Space", "Play / pause"), ("K", "Play"), ("J / L", "Slower / faster (⇧ for more)"),
        (", / .", "One frame back / forward"), ("← / →", "1 second back / forward"),
        ("⌘⇧← / ⌘⇧→", "10 seconds back / forward"), ("⌘← / ⌘→", "1% of the file back / forward"),
        ("⌥← / ⌥→", "Previous / next keyframe"), ("⇧← / ⇧→", "Go to the part's start / end"),
        ("Home / End", "Go to the beginning / end"),
        ("I", "Set the part's start here"), ("O", "Set the part's end here"),
        ("B", "Split the part here"), ("⇧ =", "Add a new part here"),
        ("Delete", "Delete the selected part"), ("↑ / ↓", "Previous / next part"),
        ("⌘↑ / ⌘↓", "Zoom the timeline in / out"), ("Z", "Quick zoom on / off"),
        ("C", "Save a picture of this frame"), ("R", "Rotate (stored as a tag, not re-encoded)"),
        ("E", "Export"), ("⌘Z / ⇧⌘Z", "Undo / redo"), ("M", "Mute"), ("⌥↑ / ⌥↓", "Volume up / down"),
        ("?", "This list"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Keyboard shortcuts").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(keys, id: \.0) { k, v in
                        HStack {
                            Text(k).font(.system(size: 12, weight: .bold, design: .monospaced)).frame(width: 140, alignment: .leading)
                            Text(v).font(.system(size: 12))
                            Spacer()
                        }
                    }
                }
            }
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 480, height: 560)
    }
}

struct LogSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Command log").font(.title2.bold())
            Text("Every ffmpeg command this app ran, so you can see exactly what was done.").font(.caption).foregroundColor(.secondary)
            ScrollView {
                Text(state.log.isEmpty ? "Nothing yet." : state.log.joined(separator: "\n\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("Copy all") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.log.joined(separator: "\n"), forType: .string)
                }
                Button("Clear") { state.log.removeAll() }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 720, height: 480)
    }
}

struct SettingsSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings").font(.title2.bold()).padding([.horizontal, .top], 20)
            Form {
                Section("Video tools (ffmpeg)") {
                    HStack {
                        Text("Folder")
                        TextField("Found automatically", text: $state.ffmpegFolder).font(.system(size: 11, design: .monospaced))
                        Button("Choose…") {
                            let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                            if p.runModal() == .OK, let u = p.url { state.ffmpegFolder = u.path }
                        }
                    }
                    let ff = Tools.find("ffmpeg")?.path, fp = Tools.find("ffprobe")?.path
                    Label(ff ?? "ffmpeg not found", systemImage: ff == nil ? "xmark.circle" : "checkmark.circle").font(.caption)
                    Label(fp ?? "ffprobe not found", systemImage: fp == nil ? "xmark.circle" : "checkmark.circle").font(.caption)
                }
                Section("Moving around") {
                    Stepper("Arrow keys jump \(String(format: "%g", state.seekStep)) s", value: $state.seekStep, in: 0.1...60, step: 0.5)
                    Stepper("⌘⇧ + arrow keys jump \(String(format: "%g", state.bigSeekStep)) s", value: $state.bigSeekStep, in: 1...600, step: 5)
                }
                Section("Export") {
                    Picker("Camera data tracks in formats that can't hold them (MKV…)", selection: $state.dataTrackChoice) {
                        Text("Ask me each time").tag("")
                        Text("Keep the format, leave them out").tag("drop")
                        Text("Save as MOV to keep them").tag("mov")
                    }
                    Toggle("Check each new file afterwards", isOn: $state.checkOutputs)
                    Toggle("Give new files the original's date", isOn: $state.keepFileDates)
                    HStack {
                        Text("Default output folder")
                        Text(state.outDir.isEmpty ? "Same as the original" : state.outDir).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…") { state.chooseOutDir() }
                    }
                }
            }
            .formStyle(.grouped)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }.padding(20)
        }
        .frame(width: 560, height: 480)
    }
}


/// The big "one file or separate files" choice at the top of the export window.
struct LayoutChooser: View {
    @ObservedObject var state: AppState
    let partCount: Int

    var body: some View {
        HStack(spacing: 10) {
            card(.merged, "rectangle.compress.vertical", "One file",
                 partCount > 1 ? "The \(partCount) parts are joined into one video; the gaps between them are removed." : "One video file.")
            card(.separate, "square.grid.3x1.below.line.grid.1x2", "Separate files",
                 partCount > 1 ? "Each of the \(partCount) parts becomes its own video file." : "One video file.")
        }
        .padding(.vertical, 2)
    }

    func card(_ l: OutputLayout, _ icon: String, _ title: String, _ text: String) -> some View {
        let on = state.layout == l
        return Button { state.layout = l } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundColor(on ? Theme.accent : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold))
                    Text(text).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .background(on ? Theme.accent.opacity(0.18) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Theme.accent : Color.white.opacity(0.12), lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
    }
}
#endif
