#if os(macOS)
@testable import ZeroCutCore
import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Video

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        v.showsFullScreenToggleButton = false
        v.allowsVideoFrameAnalysis = false
        v.player = player
        return v
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }
}

/// Records the AppKit view behind the timeline so scroll-wheel events over it can be routed.
struct ViewLocator: NSViewRepresentable {
    let onView: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = PassThroughView()
        DispatchQueue.main.async { onView(v) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

enum TimelineRouting {
    static weak var view: NSView?
}

// MARK: - Root

struct ContentView: View {
    @ObservedObject var state: AppState
    @State private var dropTargeted = false
    @State private var sideTab = 0

    var body: some View {
        VStack(spacing: 0) {
            TopBar(state: state)
            Divider()
            HSplitView {
                VideoArea(state: state, dropTargeted: dropTargeted)
                    .frame(minWidth: 420, maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
                    .clipped()
                SidePanel(state: state, tab: $sideTab)
                    .frame(minWidth: 320, idealWidth: 380, maxWidth: 560, maxHeight: .infinity)
            }
            Divider()
            if state.changedOnDisk { DiskChangedBar(state: state) }
            EditBar(state: state)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)
            TimelineView(state: state)
                .padding(.horizontal, 10)
            TransportBar(state: state)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            StatusBar(state: state)
        }
        .frame(minWidth: 980, maxWidth: .infinity, minHeight: 620, maxHeight: .infinity)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { state.open(url) } }
            }
            return true
        }
        .sheet(isPresented: $state.showExportSheet) { ExportSheet(state: state) }
        .sheet(isPresented: $state.showResults) { ResultsSheet(state: state) }
        .sheet(isPresented: $state.showShortcuts) { ShortcutsSheet(state: state) }
        .sheet(isPresented: $state.showLog) { LogSheet(state: state) }
        .sheet(isPresented: $state.showJoin) { JoinSheet(state: state) }
        .sheet(isPresented: $state.showApplySheet) { ApplyCutsSheet(state: state) }
        .sheet(isPresented: $state.showSettings) { SettingsSheet(state: state) }
        .alert("Something needs your attention", isPresented: Binding(get: { state.alertMessage != nil }, set: { if !$0 { state.alertMessage = nil } })) {
            Button("OK") { state.alertMessage = nil }
        } message: {
            Text(state.alertMessage ?? "")
        }
    }
}

enum Theme {
    static let bg = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let panel = Color(red: 0.15, green: 0.15, blue: 0.17)
    static let track = Color(red: 0.19, green: 0.19, blue: 0.21)
    static let accent = Color(red: 0.36, green: 0.62, blue: 0.98)
    static let playhead = Color(red: 0.98, green: 0.30, blue: 0.30)
}

struct TopBar: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 22, height: 22)
            Text(state.hasFile ? state.fileName : "ZeroCut — lossless video cutter")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if let info = state.info {
                Text("\(OutputFormat.extFor(state.defaultFormat).uppercased()) · \(TimeFmt.format(state.duration)) · \(ByteCountFormatter.string(fromByteCount: info.size ?? 0, countStyle: .file))")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button { state.chooseFile() } label: { Label("Open", systemImage: "folder") }
                .help("Open a video or audio file (or drop one on the window)")
            Button { state.showJoin = true } label: { Label("Join videos", systemImage: "rectangle.stack.badge.plus") }
                .help("Put several whole videos one after another in a single new file, without re-encoding")
            Menu {
                Button("Save project…") { state.saveProject() }.disabled(!state.hasFile)
                Button("Open project…") { state.openProject() }
                Divider()
                Button("Save parts as spreadsheet (CSV)…") { state.exportCSV() }.disabled(!state.hasFile)
                Button("Load parts from spreadsheet (CSV)…") { state.importCSV() }.disabled(!state.hasFile)
                Divider()
                Button("Command log") { state.showLog = true }
                Button("Keyboard shortcuts") { state.showShortcuts = true }
            } label: { Label("More", systemImage: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
            Button { state.showSettings = true } label: { Image(systemName: "gearshape") }
                .help("Settings")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.panel)
    }
}

struct VideoArea: View {
    @ObservedObject var state: AppState
    let dropTargeted: Bool

    var body: some View {
        ZStack {
            Color.black
            if state.hasFile {
                PlayerSurface(player: state.player)
                overlay
            } else {
                Welcome(state: state)
            }
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .padding(12)
            }
            if state.loading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(state.loadMessage).font(.callout)
                }
                .padding(20)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    @ViewBuilder var overlay: some View {
        switch state.preview {
        case .making(let p):
            VStack(spacing: 8) {
                Text("This file's format can't be shown by the built-in player.").font(.callout)
                Text("Making a small preview copy… (your export will still use the original, untouched)").font(.caption).foregroundColor(.secondary)
                ProgressView(value: p).frame(width: 260)
            }
            .padding(18)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        case .failed(let msg):
            VStack(spacing: 6) {
                Image(systemName: "eye.slash").font(.title2)
                Text("No preview").font(.headline)
                Text(msg).font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            }
            .padding(18)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        case .proxy:
            VStack {
                HStack {
                    Text("Preview copy").font(.caption2).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.orange.opacity(0.8), in: Capsule())
                    Spacer()
                }
                Spacer()
            }.padding(8)
        default:
            if state.info?.firstVideo == nil {
                VStack(spacing: 6) {
                    Image(systemName: "waveform").font(.system(size: 40))
                    Text("Audio file").foregroundColor(.secondary)
                }
            }
        }
        if state.rotation != 0 {
            VStack { HStack { Spacer(); Text("Rotation \(state.rotation)°").font(.caption2).padding(5).background(Color.purple.opacity(0.8), in: Capsule()) }; Spacer() }.padding(8)
        }
    }
}

struct Welcome: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "film.stack")
                .font(.system(size: 54, weight: .light))
                .foregroundColor(Theme.accent)
            Text("Drop a video or audio file here")
                .font(.system(size: 20, weight: .semibold))
            Text("Cut out the parts you want. The picture and sound are copied as they are — nothing is re-encoded.")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button { state.chooseFile() } label: {
                Label("Open a file…", systemImage: "folder").padding(.horizontal, 10).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            if !state.toolsFound {
                Label("The video tools (ffmpeg) weren't found. Open Settings to choose their folder.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            HStack(spacing: 18) {
                tip("I / O", "set start / end")
                tip("B", "split at playhead")
                tip("Space", "play / pause")
                tip("E", "export")
            }
            .padding(.top, 6)
        }
        .padding(30)
    }

    func tip(_ key: String, _ text: String) -> some View {
        VStack(spacing: 3) {
            Text(key).font(.system(size: 11, weight: .bold, design: .monospaced))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            Text(text).font(.caption2).foregroundColor(.secondary)
        }
    }
}

// MARK: - Timeline
// MARK: - Editing toolbar (big, labelled, coloured buttons)

struct EditButtonStyle: ButtonStyle {
    let color: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(color.opacity(configuration.isPressed ? 0.45 : 0.22), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(enabled ? 0.85 : 0.25), lineWidth: 1.2))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct EditButton: View {
    let icon: String
    let title: String
    let key: String
    let color: Color
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundColor(color)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                Text(key).font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.75))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .buttonStyle(EditButtonStyle(color: color))
        .fixedSize()
        .help(help + " (" + key + ")")
    }
}

enum EditColors {
    static let start = Color(red: 0.30, green: 0.80, blue: 0.45)
    static let end = Color(red: 0.98, green: 0.62, blue: 0.25)
    static let split = Color(red: 0.40, green: 0.65, blue: 1.0)
    static let add = Color(red: 0.35, green: 0.85, blue: 0.85)
    static let delete = Color(red: 1.0, green: 0.36, blue: 0.36)
    static let neutral = Color(white: 0.75)
}

struct EditBar: View {
    @ObservedObject var state: AppState

    var body: some View {
        let canSplit = state.hasFile && state.segments.contains { state.currentTime > $0.start + 0.01 && state.currentTime < $0.end - 0.01 }
        let hasPart = state.currentIndex != nil
        HStack(spacing: 8) {
            EditButton(icon: "arrow.right.to.line", title: "Set start", key: "I", color: EditColors.start,
                       help: "Start the selected part at the playhead") { state.setStart() }
                .disabled(!state.hasFile)
            EditButton(icon: "arrow.left.to.line", title: "Set end", key: "O", color: EditColors.end,
                       help: "End the selected part at the playhead") { state.setEnd() }
                .disabled(!state.hasFile)
            EditButton(icon: "scissors", title: "Split here", key: "B", color: EditColors.split,
                       help: "Cut the part under the playhead into two parts") { state.splitAtPlayhead() }
                .disabled(!canSplit)
            EditButton(icon: "plus.rectangle.on.rectangle", title: "New part", key: "+", color: EditColors.add,
                       help: "Add a new 10-second part at the playhead") { state.addSegment() }
                .disabled(!state.hasFile)
            EditButton(icon: "trash", title: "Delete part", key: "Del", color: EditColors.delete,
                       help: "Delete the selected part from the list (the video itself is not changed)") { state.removeSegment() }
                .disabled(!hasPart)
            Divider().frame(height: 26).padding(.horizontal, 2)
            ToolPalette(state: state)
            Divider().frame(height: 26).padding(.horizontal, 2)
            iconEdit("arrow.uturn.backward", "Undo the last change to the parts (⌘Z)") { state.undo() }.disabled(!state.canUndo)
            iconEdit("arrow.uturn.forward", "Redo (⇧⌘Z)") { state.redo() }.disabled(!state.canRedo)
            Spacer(minLength: 8)
            ZoomControl(state: state)
        }
    }
}

/// Select / Blade tools and snapping, as in an editing suite's timeline toolbar.
struct ToolPalette: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 4) {
            toolButton("cursorarrow", "Select", "A", active: state.tool == .select) { state.tool = .select }
            toolButton("scissors", "Blade", "Shift B", active: state.tool == .blade) { toggleBlade() }
            toolButton("magnet", "Snap", "N", active: state.snapping) { state.snapping.toggle() }
            Menu {
                Button("Copy edits  ⇧⌘C") { state.copyEdits() }.disabled(state.segments.isEmpty)
                Button("Paste edits  ⇧⌘V") { state.pasteEdits() }.disabled(state.copiedEdits == nil || !state.hasFile)
                Divider()
                Button("Apply these cuts to another video…") { state.applyCurrentCutsToOtherVideos() }.disabled(state.segments.isEmpty)
                Button("Apply the copied cuts to other files…") { state.chooseFilesForEdits() }.disabled(state.copiedEdits == nil)
                if let c = state.copiedEdits {
                    Divider()
                    Text("Copied: \(c.segments.count) part\(c.segments.count == 1 ? "" : "s") from \(c.sourceName)")
                }
            } label: {
                Label("Edits", systemImage: "doc.on.doc").font(.system(size: 13, weight: .semibold))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .padding(.horizontal, 10).frame(height: 36)
            .background(Color.purple.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.purple.opacity(0.8), lineWidth: 1.2))
            .help("Copy these parts and apply them to another video (for example its proxy file)")
        }
        .disabled(!state.hasFile && state.copiedEdits == nil)
    }

    func toggleBlade() {
        let next: AppState.EditTool = state.tool == .blade ? .select : .blade
        state.tool = next
    }

    func toolButton(_ icon: String, _ title: String, _ key: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                Text(title).font(.system(size: 9, weight: .semibold))
            }
            .foregroundColor(active ? .black : .white)
            .frame(width: 48, height: 36)
            .background(active ? Color(red: 0.98, green: 0.72, blue: 0.25) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help("\(title) (\(key))")
    }
}

extension EditBar {
    func iconEdit(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundColor(.white).frame(width: 18) }
            .buttonStyle(EditButtonStyle(color: EditColors.neutral))
            .fixedSize()
            .help(help)
    }
}

struct ZoomControl: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 4) {
            Button { state.setZoom(state.zoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass").frame(width: 24, height: 24) }
                .help("Zoom out (⌘↓)")
            Slider(value: Binding(get: { log2(max(1, state.zoom)) }, set: { state.setZoom(pow(2, $0)) }), in: 0...10)
                .frame(minWidth: 50, maxWidth: 90)
                .help("Zoom the timeline")
            Button { state.setZoom(state.zoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass").frame(width: 24, height: 24) }
                .help("Zoom in (⌘↑)")
            Button("Fit") { state.setZoom(1) }.controlSize(.small).help("Show the whole file")
        }
        .buttonStyle(.borderless)
        .disabled(!state.hasFile)
    }
}

// MARK: - Timeline

struct TimelineView: View {
    @ObservedObject var state: AppState
    @State private var drag: DragKind?
    @State private var hover: CGPoint?

    enum DragKind { case seek, edge(UUID, Bool), blade }

    static let rulerTop: CGFloat = 0
    static let rulerH: CGFloat = 20
    static let thumbTop: CGFloat = 24
    static let thumbH: CGFloat = 46
    static let segTop: CGFloat = 76
    static let segH: CGFloat = 58
    static let waveTop: CGFloat = 140
    static let waveH: CGFloat = 38
    static let keyTop: CGFloat = 184
    static let keyH: CGFloat = 10
    static let totalH: CGFloat = 198
    static let gutter: CGFloat = 74

    var body: some View {
        HStack(spacing: 0) {
            labels.frame(width: Self.gutter)
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, size in draw(ctx: &ctx, size: size) }
                        .background(ViewLocator { v in TimelineRouting.view = v })
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { g in onDrag(g, width: w) }
                                .onEnded { g in
                                    if case .blade = drag { state.blade(at: state.snapped(min(max(0, t(g.location.x, w)), state.duration), pixelsPerSecond: Double(w) / state.visibleLength)) }
                                    drag = nil
                                }
                        )
                        .onContinuousHover { phase in
                            if case .active(let p) = phase {
                                hover = p
                                let inParts = p.y >= Self.segTop && p.y <= Self.segTop + Self.segH
                                if inParts && state.tool == .blade {
                                    NSCursor.crosshair.set()
                                } else if inParts && edgeHit(at: p.x, width: w) != nil {
                                    NSCursor.resizeLeftRight.set()
                                } else { NSCursor.arrow.set() }
                            } else { hover = nil; NSCursor.arrow.set() }
                        }
                    onTimelineButtons(width: w)
                }
            }
        }
        .frame(height: Self.totalH)
        .padding(.vertical, 6)
        .padding(.trailing, 8)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        .opacity(state.hasFile ? 1 : 0.55)
    }

    private var labels: some View {
        ZStack(alignment: .topLeading) {
            label("Time", y: Self.rulerTop, h: Self.rulerH)
            label("V1  Picture", y: Self.thumbTop, h: Self.thumbH)
            label("Parts", y: Self.segTop, h: Self.segH, strong: true)
            label("A1  Sound", y: Self.waveTop, h: Self.waveH)
            label("Keyframes", y: Self.keyTop - 3, h: Self.keyH + 6)
        }
        .frame(width: Self.gutter, height: Self.totalH, alignment: .topLeading)
    }

    private func label(_ t: String, y: CGFloat, h: CGFloat, strong: Bool = false) -> some View {
        Text(t)
            .font(.system(size: strong ? 12 : 10, weight: strong ? .bold : .medium))
            .foregroundColor(strong ? .white : .secondary)
            .frame(width: Self.gutter - 10, height: h, alignment: .trailing)
            .offset(x: 0, y: y)
    }

    /// Delete and split buttons drawn right on the timeline for the selected part.
    @ViewBuilder private func onTimelineButtons(width w: CGFloat) -> some View {
        if state.hasFile, state.duration > 0 {
            if let i = state.currentIndex {
                let s = state.segments[i]
                let x0 = x(s.start, w), x1 = x(s.end, w)
                if x1 > 0, x0 < w, x1 - x0 > 30 {
                    let bx = min(max(x1 - 16, max(x0, 0) + 16), w - 16)
                    circleButton("trash.fill", EditColors.delete, "Delete this part") { state.removeSegment(s.id) }
                        .position(x: bx, y: Self.segTop + 15)
                }
            }
            let t = state.currentTime
            if state.segments.contains(where: { t > $0.start + 0.01 && t < $0.end - 0.01 }) {
                let px = min(max(x(t, w), 14), w - 14)
                circleButton("scissors", EditColors.split, "Split here (B)") { state.splitAtPlayhead() }
                    .position(x: px, y: Self.segTop + Self.segH - 12)
            }
        }
    }

    private func circleButton(_ icon: String, _ color: Color, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(color))
                .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func x(_ t: Double, _ w: CGFloat) -> CGFloat {
        CGFloat((t - state.viewStart) / max(0.000001, state.visibleLength)) * w
    }

    private func t(_ x: CGFloat, _ w: CGFloat) -> Double {
        state.viewStart + Double(x / max(1, w)) * state.visibleLength
    }

    private func onDrag(_ g: DragGesture.Value, width w: CGFloat) {
        guard state.hasFile, state.duration > 0 else { return }
        let pps = Double(w) / max(0.000001, state.visibleLength)
        if drag == nil {
            let p = g.startLocation
            if state.tool == .blade && p.y >= Self.segTop && p.y <= Self.segTop + Self.segH {
                drag = .blade
                return
            }
            if p.y >= Self.segTop - 4 && p.y <= Self.segTop + Self.segH + 4, let hit = edgeHit(at: p.x, width: w) {
                drag = .edge(hit.0, hit.1)
                state.selectSegment(hit.0)
                state.beginDrag()
            } else {
                drag = .seek
                if p.y >= Self.segTop && p.y <= Self.segTop + Self.segH {
                    let time = t(p.x, w)
                    if let s = state.segments.last(where: { time >= $0.start && time <= $0.end }) { state.selectSegment(s.id) }
                }
            }
        }
        let time = min(max(0, t(g.location.x, w)), state.duration)
        switch drag {
        case .seek: state.seek(state.snapped(time, pixelsPerSecond: pps, includePlayhead: false))
        case .edge(let id, let isStart):
            let st = state.snapped(time, pixelsPerSecond: pps, excluding: id, includePlayhead: false)
            state.dragEdge(id, isStart: isStart, to: st); state.seek(st)
        case .blade: hover = g.location
        case .none: break
        }
    }

    private func edgeHit(at px: CGFloat, width w: CGFloat) -> (UUID, Bool)? {
        var best: (UUID, Bool, CGFloat)?
        let ordered = state.segments.sorted { a, _ in a.id == state.currentID }
        for s in ordered {
            for (isStart, tt) in [(true, s.start), (false, s.end)] {
                let d = abs(x(tt, w) - px)
                if d <= 9, best == nil || d < best!.2 { best = (s.id, isStart, d) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let dur = state.duration
        ctx.fill(Path(roundedRect: CGRect(x: 0, y: Self.thumbTop, width: w, height: Self.thumbH), cornerRadius: 4), with: .color(Theme.track))
        ctx.fill(Path(roundedRect: CGRect(x: 0, y: Self.segTop, width: w, height: Self.segH), cornerRadius: 6), with: .color(Color(white: 0.13)))
        ctx.fill(Path(roundedRect: CGRect(x: 0, y: Self.waveTop, width: w, height: Self.waveH), cornerRadius: 4), with: .color(Theme.track))
        ctx.fill(Path(CGRect(x: 0, y: Self.keyTop, width: w, height: Self.keyH)), with: .color(Theme.track.opacity(0.6)))
        guard dur > 0 else {
            ctx.draw(Text("Open a video to see its timeline").font(.callout).foregroundColor(.secondary),
                     at: CGPoint(x: w / 2, y: Self.segTop + Self.segH / 2))
            return
        }
        let len = state.visibleLength

        // Ruler
        let targetTicks = max(2.0, Double(w) / 100)
        let raw = len / targetTicks
        let steps: [Double] = [0.04, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
        let step = steps.first { $0 >= raw } ?? 7200
        var tick = floor(state.viewStart / step) * step
        var guardCount = 0
        while tick <= state.viewStart + len && guardCount < 400 {
            let px = x(tick, w)
            ctx.fill(Path(CGRect(x: px, y: 12, width: 1, height: 8)), with: .color(.gray.opacity(0.8)))
            // minor ticks
            for k in 1..<5 {
                let mx = x(tick + step * Double(k) / 5, w)
                ctx.fill(Path(CGRect(x: mx, y: 16, width: 1, height: 4)), with: .color(.gray.opacity(0.35)))
            }
            let label = step < 1 ? TimeFmt.format(tick) : TimeFmt.short(tick)
            ctx.draw(Text(label).font(.system(size: 10, weight: .medium)).foregroundColor(Color(white: 0.7)), at: CGPoint(x: px + 3, y: 6), anchor: .leading)
            tick += step
            guardCount += 1
        }

        // Thumbnails
        if !state.thumbnails.isEmpty {
            let slot = dur / Double(max(1, state.thumbnails.count))
            for (tt, img) in state.thumbnails {
                let x0 = x(tt - slot / 2, w), x1 = x(tt + slot / 2, w)
                guard x1 >= 0, x0 <= w else { continue }
                let rect = CGRect(x: x0, y: Self.thumbTop, width: max(1, x1 - x0), height: Self.thumbH)
                var c = ctx
                c.clip(to: Path(rect))
                let aspect = img.size.height > 0 ? img.size.width / img.size.height : 16 / 9
                let iw = Self.thumbH * aspect
                var ix = rect.minX
                var n = 0
                while ix < rect.maxX && n < 20 {
                    c.draw(Image(nsImage: img), in: CGRect(x: ix, y: Self.thumbTop, width: iw, height: Self.thumbH))
                    ix += iw; n += 1
                }
            }
        }

        // Shade the picture strip outside the parts that will be written, so it's obvious what's kept.
        let keptRanges = state.plannedRanges()
        var outside = Path(CGRect(x: 0, y: Self.thumbTop, width: w, height: Self.thumbH))
        for r in keptRanges {
            let a = max(0, x(r.start, w)), b = min(w, x(r.end, w))
            if b > a { outside.addRect(CGRect(x: a, y: Self.thumbTop, width: b - a, height: Self.thumbH)) }
        }
        ctx.fill(outside, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true))
        for r in keptRanges {
            let a = x(r.start, w), b = x(r.end, w)
            guard b > 0, a < w else { continue }
            ctx.stroke(Path(CGRect(x: a, y: Self.thumbTop + 1, width: b - a, height: Self.thumbH - 2)), with: .color(.white.opacity(0.55)), lineWidth: 1)
        }

        // Sound waveform (A1)
        if !state.waveform.isEmpty {
            let n = state.waveform.count
            let mid = Self.waveTop + Self.waveH / 2
            var wp = Path()
            let cols = Int(w)
            for cx in stride(from: 0, to: cols, by: 2) {
                let t0 = state.viewStart + Double(cx) / Double(w) * len
                let t1 = state.viewStart + Double(cx + 2) / Double(w) * len
                let i0 = max(0, min(n - 1, Int(t0 / dur * Double(n))))
                let i1 = max(i0 + 1, min(n, Int(t1 / dur * Double(n))))
                var peak: Float = 0
                for k in i0..<i1 { peak = max(peak, state.waveform[k]) }
                let hh = max(0.5, CGFloat(peak) * (Self.waveH / 2 - 2))
                wp.addRect(CGRect(x: CGFloat(cx), y: mid - hh, width: 1.5, height: hh * 2))
            }
            ctx.fill(wp, with: .color(Color(red: 0.35, green: 0.85, blue: 0.55).opacity(0.85)))
            var outsideW = Path(CGRect(x: 0, y: Self.waveTop, width: w, height: Self.waveH))
            for r in keptRanges {
                let a = max(0, x(r.start, w)), b = min(w, x(r.end, w))
                if b > a { outsideW.addRect(CGRect(x: a, y: Self.waveTop, width: b - a, height: Self.waveH)) }
            }
            ctx.fill(outsideW, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true))
        } else if state.info?.streams.contains(where: { $0.codecType == "audio" }) == true {
            ctx.draw(Text("Reading the sound…").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: 60, y: Self.waveTop + Self.waveH / 2))
        } else {
            ctx.draw(Text("No sound").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: 40, y: Self.waveTop + Self.waveH / 2))
        }

        // Parts
        let removeMode = state.mode == .remove
        for (i, s) in state.segments.enumerated() {
            let x0 = x(s.start, w), x1 = x(s.end, w)
            guard x1 >= 0, x0 <= w else { continue }
            let current = s.id == state.currentID
            let rect = CGRect(x: x0, y: Self.segTop + 4, width: max(3, x1 - x0), height: Self.segH - 8)
            let shape = Path(roundedRect: rect, cornerRadius: 6)
            let col = segColor(s.colorIndex)
            if !s.include {
                ctx.fill(shape, with: .color(Color(white: 0.35).opacity(0.35)))
                hatch(&ctx, rect: rect, shape: shape, color: .white.opacity(0.12))
            } else if removeMode {
                ctx.fill(shape, with: .color(EditColors.delete.opacity(current ? 0.6 : 0.42)))
                hatch(&ctx, rect: rect, shape: shape, color: .white.opacity(0.3))
            } else {
                ctx.fill(shape, with: .linearGradient(Gradient(colors: [col.opacity(current ? 0.95 : 0.7), col.opacity(current ? 0.75 : 0.5)]),
                                                      startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
            }
            if current {
                ctx.stroke(Path(roundedRect: rect.insetBy(dx: -2, dy: -2), cornerRadius: 8), with: .color(.white.opacity(0.35)), lineWidth: 4)
                ctx.stroke(shape, with: .color(.white), lineWidth: 2)
            } else {
                ctx.stroke(shape, with: .color(.black.opacity(0.45)), lineWidth: 1)
            }
            // Grab handles at both ends
            for hx in [x0, x1] {
                let hr = CGRect(x: hx - 5, y: rect.minY - 2, width: 10, height: rect.height + 4)
                ctx.fill(Path(roundedRect: hr, cornerRadius: 3), with: .color(current ? .white : Color(white: 0.85).opacity(0.8)))
                for k in [-2.0, 2.0] {
                    ctx.fill(Path(CGRect(x: hx + k - 0.5, y: rect.midY - 8, width: 1, height: 16)), with: .color(.black.opacity(0.5)))
                }
            }
            // Text inside the part
            let inner = rect.insetBy(dx: 10, dy: 0)
            if inner.width > 18 {
                var c = ctx; c.clip(to: Path(inner))
                let status = !s.include ? "skipped" : (removeMode ? "cut out" : nil)
                let title = s.label.isEmpty ? "Part \(i + 1)" : "\(i + 1) · \(s.label)"
                c.draw(Text(title).font(.system(size: 12, weight: .bold)).foregroundColor(.white), at: CGPoint(x: inner.minX + 2, y: rect.minY + 12), anchor: .leading)
                let sub = [TimeFmt.format(s.length), status].compactMap { $0 }.joined(separator: " · ")
                c.draw(Text(sub).font(.system(size: 10, design: .monospaced)).foregroundColor(.white.opacity(0.85)), at: CGPoint(x: inner.minX + 2, y: rect.minY + 28), anchor: .leading)
            }
        }

        // Keyframes
        if !state.keyframes.isEmpty {
            let pxPerSec = Double(w) / len
            let hi = state.viewStart + len
            var idx = lowerBound(state.keyframes, state.viewStart)
            var lastX: CGFloat = -10
            var p = Path()
            while idx < state.keyframes.count && state.keyframes[idx] <= hi {
                let px = x(state.keyframes[idx], w)
                if px - lastX >= 2 || pxPerSec > 20 { p.addRect(CGRect(x: px - 0.5, y: Self.keyTop, width: 1.5, height: Self.keyH)); lastX = px }
                idx += 1
            }
            ctx.fill(p, with: .color(.yellow.opacity(0.8)))
        }

        // Blade guide
        if state.tool == .blade, let h = hover, h.y >= Self.segTop, h.y <= Self.segTop + Self.segH {
            let bt = state.snapped(t(h.x, w), pixelsPerSecond: Double(w) / len)
            let bx = x(bt, w)
            ctx.stroke(Path { p in p.move(to: CGPoint(x: bx, y: Self.thumbTop)); p.addLine(to: CGPoint(x: bx, y: Self.keyTop + Self.keyH)) },
                       with: .color(.white), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            ctx.draw(Text(Image(systemName: "scissors")).font(.system(size: 14, weight: .bold)).foregroundColor(.white), at: CGPoint(x: bx, y: Self.segTop - 1))
        }
        // Hover guide
        if let h = hover, drag == nil, state.tool != .blade {
            ctx.fill(Path(CGRect(x: h.x, y: Self.thumbTop, width: 1, height: Self.keyTop + Self.keyH - Self.thumbTop)), with: .color(.white.opacity(0.3)))
        }

        // Playhead with a time bubble
        let phx = x(state.currentTime, w)
        if phx >= -2 && phx <= w + 2 {
            ctx.fill(Path(CGRect(x: phx - 1, y: Self.rulerH, width: 2, height: Self.keyTop + Self.keyH - Self.rulerH)), with: .color(Theme.playhead))
            let label = TimeFmt.format(state.currentTime)
            let bw: CGFloat = 92
            let bx = min(max(phx - bw / 2, 0), w - bw)
            ctx.fill(Path(roundedRect: CGRect(x: bx, y: 0, width: bw, height: 19), cornerRadius: 5), with: .color(Theme.playhead))
            ctx.draw(Text(label).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(.white), at: CGPoint(x: bx + bw / 2, y: 9.5))
        }
    }

    private func hatch(_ ctx: inout GraphicsContext, rect: CGRect, shape: Path, color: Color) {
        var p = Path()
        var hx = rect.minX - rect.height
        while hx < rect.maxX { p.move(to: CGPoint(x: hx, y: rect.maxY)); p.addLine(to: CGPoint(x: hx + rect.height, y: rect.minY)); hx += 9 }
        var c = ctx; c.clip(to: shape)
        c.stroke(p, with: .color(color), lineWidth: 1.5)
    }

    private func lowerBound(_ a: [Double], _ v: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let m = (lo + hi) / 2; if a[m] < v { lo = m + 1 } else { hi = m } }
        return lo
    }
}

// MARK: - Transport (playback only; editing lives in the edit bar)

struct TransportBar: View {
    @ObservedObject var state: AppState
    @State private var timeText = ""
    @State private var editingTime = false

    var body: some View {
        HStack(spacing: 6) {
            Group {
                iconButton("backward.end.fill", "Previous part (↑)") { state.jumpSegment(-1) }
                iconButton("chevron.left.2", "Previous keyframe (⌥←)") { state.seekKeyframe(-1) }
                iconButton("chevron.left", "Previous frame (,)") { state.stepFrame(-1) }
                Button { state.togglePlay() } label: {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Theme.accent))
                }
                .buttonStyle(.plain)
                .help("Play / pause (Space)")
                iconButton("chevron.right", "Next frame (.)") { state.stepFrame(1) }
                iconButton("chevron.right.2", "Next keyframe (⌥→)") { state.seekKeyframe(1) }
                iconButton("forward.end.fill", "Next part (↓)") { state.jumpSegment(1) }
            }
            Divider().frame(height: 22)
            TextField("00:00:00.000", text: $timeText, onEditingChanged: { editingTime = $0 })
                .font(.system(size: 13, design: .monospaced))
                .frame(width: 126)
                .textFieldStyle(.roundedBorder)
                .help("Type a time and press Return to jump there")
                .onSubmit {
                    if let t = TimeFmt.parse(timeText) { state.seek(t) } else { state.note("Type a time like 1:23.5 or 00:01:23.500") }
                    timeText = TimeFmt.format(state.currentTime)
                }
                .onChange(of: state.currentTime) { t in if !editingTime { timeText = TimeFmt.format(t) } }
                .onAppear { timeText = TimeFmt.format(state.currentTime) }
            Text("/ \(TimeFmt.format(state.duration))").font(.system(size: 12, design: .monospaced)).foregroundColor(.secondary)
            Spacer(minLength: 8)
            Text(state.playheadTimecode)
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .foregroundColor(Color(red: 0.98, green: 0.72, blue: 0.25))
                .help("Timecode at the playhead (hours:minutes:seconds:frames)")
            Spacer(minLength: 8)
            iconButton("camera", "Save a picture of this frame (C)") { state.snapshot() }
            Menu {
                ForEach([0.25, 0.5, 1, 1.5, 2, 4], id: \.self) { r in
                    Button(String(format: "%g×", r)) {
                        state.playbackRate = Float(r)
                        if state.isPlaying { state.player.rate = Float(r) }
                    }
                }
            } label: { Text(String(format: "%g×", state.playbackRate)).font(.system(size: 12, design: .monospaced)) }
                .menuStyle(.borderlessButton).fixedSize().help("Playback speed (J / L)")
            iconButton(state.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", "Mute (M)") { state.muted.toggle() }
            Slider(value: Binding(get: { Double(state.volume) }, set: { state.volume = Float($0) }), in: 0...1)
                .frame(width: 70)
            Button { state.showExportSheet = true } label: {
                Label("Export", systemImage: "square.and.arrow.up").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 10).padding(.vertical, 3)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!state.hasFile || state.exporting)
            .help("Export the parts without re-encoding (E)")
        }
        .disabled(!state.hasFile && !state.exporting)
        .buttonStyle(.borderless)
    }

    func iconButton(_ name: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 14)).frame(width: 26, height: 26) }.help(help)
    }
}

struct StatusBar: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 10) {
            if state.exporting {
                ProgressView(value: state.exportProgress).frame(width: 220)
                Text(state.exportStatus).font(.caption)
                Text("\(Int(state.exportProgress * 100))%").font(.caption.monospacedDigit())
                Button("Stop") { state.cancelExport() }.controlSize(.small)
            } else if let t = state.toast {
                Image(systemName: "info.circle").foregroundColor(Theme.accent)
                Text(t).font(.caption)
            } else if state.hasFile {
                let kf = state.keyframesLoading ? "finding keyframes…" : (state.keyframes.isEmpty ? "" : "\(state.keyframes.count) keyframes")
                Text("Lossless: \(state.keyframeCut ? "cuts start at the keyframe before your start point" : "exact start (may show a short freeze)") · \(kf)")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                Text("Ready").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            if state.hasFile {
                Text("Zoom \(String(format: "%.0f", state.zoom))× · Rotation \(state.rotation)°").font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Theme.panel)
    }
}


/// Shown when the open video changed on disk. Nothing is reloaded until the person presses Refresh.
struct DiskChangedBar: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").font(.system(size: 20, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text(state.changedOnDiskReason.isEmpty ? "This video was changed on disk." : state.changedOnDiskReason)
                    .font(.system(size: 13, weight: .semibold))
                Text("The timeline still shows the version you opened. Refresh to load the video as it is now — your current cut points will be replaced. Exporting waits until you refresh.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button { state.refreshFromDisk() } label: {
                Label("Refresh", systemImage: "arrow.clockwise").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .foregroundColor(.black)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color(red: 1.0, green: 0.78, blue: 0.35), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 10).padding(.top, 8)
    }
}
#endif
