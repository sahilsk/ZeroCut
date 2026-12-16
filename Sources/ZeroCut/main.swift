#if os(macOS)
@testable import ZeroCutCore
import AppKit
import AVKit
import SwiftUI

// Command line: ZeroCut [--screenshot out.png] [video-file]
var screenshotPath: String?
var initialFile: String?
var autoExportDir: String?
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        if a == "--screenshot" { screenshotPath = it.next() }
        else if a == "--auto-export" { autoExportDir = it.next() }
        else if a.hasPrefix("-") { continue }  // ignore system flags such as -NSDocumentRevisionsDebugMode
        else { initialFile = a }
    }
}

/// Writes a short note and the call stack to ~/Library/Logs/ZeroCut/crash.log if the app crashes,
/// then lets macOS make its usual crash report.
enum CrashLog {
    static var fd: Int32 = -1
    static var frames: UnsafeMutablePointer<UnsafeMutableRawPointer?> = .allocate(capacity: 128)

    static var folder: URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return lib.appendingPathComponent("Logs/ZeroCut", isDirectory: true)
    }

    static func install() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fd = open(folder.appendingPathComponent("crash.log").path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        for sig in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] { signal(sig, zeroCutCrashHandler) }
        NSSetUncaughtExceptionHandler { e in
            let text = "\n=== ZeroCut stopped on an exception at \(Date())\n\(e.name.rawValue): \(e.reason ?? "")\n"
                + e.callStackSymbols.joined(separator: "\n") + "\n"
            if CrashLog.fd >= 0 { _ = text.withCString { write(CrashLog.fd, $0, strlen($0)) } }
        }
    }
}

private func zeroCutCrashHandler(_ sig: Int32) {
    let fd = CrashLog.fd
    if fd >= 0 {
        let head = "\n=== ZeroCut crashed, signal "
        _ = head.withCString { write(fd, $0, strlen($0)) }
        var digits: [UInt8] = []
        var n = sig
        repeat { digits.insert(UInt8(48 + n % 10), at: 0); n /= 10 } while n > 0
        digits.append(10)
        _ = digits.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
        let count = backtrace(CrashLog.frames, 128)
        backtrace_symbols_fd(CrashLog.frames, count, fd)
    }
    signal(sig, SIG_DFL)
    raise(sig)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow?
    var state: AppState?
    var keyMonitor: Any?
    var scrollMonitor: Any?
    var pendingOpen: [URL] = []
    let screenshot: String?

    init(screenshot: String?) { self.screenshot = screenshot }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { launch() }
    }

    /// Brings settings and saved cut points over from the app's earlier name (Clip Cut).
    static func migrateFromOldName() {
        let d = UserDefaults.standard
        if d.object(forKey: "migratedFromClipCut") == nil {
            for (k, v) in d.persistentDomain(forName: "local.craftanything.clipcut") ?? [:] where d.object(forKey: k) == nil {
                d.set(v, forKey: k)
            }
            d.set(true, forKey: "migratedFromClipCut")
        }
        let fm = FileManager.default
        if let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let old = base.appendingPathComponent("Clip" + "Cut"), new = base.appendingPathComponent("ZeroCut")
            if fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: new.path) { try? fm.moveItem(at: old, to: new) }
        }
    }

    @MainActor private func launch() {
        CrashLog.install()
        Self.migrateFromOldName()
        let testEnv = ProcessInfo.processInfo.environment
        if testEnv["ZEROCUT_TEST_CRASH"] != nil {            // test switch: proves the crash log works
            let empty: [Int] = []
            print(empty[Int(testEnv["ZEROCUT_TEST_CRASH"] ?? "1") ?? 1])
        }
        if testEnv["ZEROCUT_TEST_DIAG"] != nil {             // test switch: builds a diagnostic report and exits
            print(AppState.buildDiagnostics(info: "test", log: ["line 1"])?.path ?? "failed"); fflush(stdout); exit(0)
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let state = AppState()
        self.state = state
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "ZeroCut — lossless video cutter"
        win.minSize = NSSize(width: 980, height: 620)
        win.isReleasedWhenClosed = false
        win.delegate = self
        let host = NSHostingView(rootView: ContentView(state: state))
        // The window keeps the size the person gives it: content changes (an export finishing, the
        // "changed on disk" bar, sheets) must never grow it past the screen.
        host.sizingOptions = []
        win.contentView = host
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: win, queue: .main) { n in
            guard let w = n.object as? NSWindow, let screen = w.screen ?? NSScreen.main else { return }
            let fit = w.constrainFrameRect(w.frame, to: screen)
            let visible = screen.visibleFrame
            if w.frame.height > visible.height || w.frame.minY < visible.minY - 1 || fit != w.frame {
                var f = w.frame
                f.size.height = min(f.height, visible.height)
                f.size.width = min(f.width, visible.width)
                f.origin.y = max(visible.minY, min(f.origin.y, visible.maxY - f.height))
                if f != w.frame { w.setFrame(f, display: true) }
            }
        }
        win.center()
        win.setFrameAutosaveName(screenshot == nil ? "MainWindow" : "")
        window = win
        buildMenu()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let st = self?.state else { return e }
            return MainActor.assumeIsolated { st.handleKey(e) } ? nil : e
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let st = self?.state, let v = TimelineRouting.view, v.window === e.window else { return e }
            let p = v.convert(e.locationInWindow, from: nil)
            guard v.bounds.contains(p) else { return e }
            MainActor.assumeIsolated {
                guard st.duration > 0 else { return }
                let w = max(1, v.bounds.width)
                let anchor = st.viewStart + Double(p.x / w) * st.visibleLength
                let dy = e.scrollingDeltaY, dx = e.scrollingDeltaX
                if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.control) || (abs(dy) > abs(dx) && st.zoom == 1 && !e.hasPreciseScrollingDeltas) {
                    let factor = dy > 0 ? 1.15 : (dy < 0 ? 1 / 1.15 : 1)
                    st.setZoom(st.zoom * factor, anchor: anchor)
                } else if e.modifierFlags.contains(.option) {
                    st.stepFrame(dy > 0 ? 1 : -1)
                } else {
                    let delta = (abs(dx) > abs(dy) ? -dx : -dy) / Double(w) * st.visibleLength * (e.hasPreciseScrollingDeltas ? 1 : 8)
                    if st.zoom > 1 { st.viewStart = st.clampViewStart(st.viewStart + delta) }
                    else { st.seek(st.currentTime + delta) }
                }
            }
            return nil
        }

        if ProcessInfo.processInfo.environment["ZEROCUT_TEST_SAMENAME"] != nil, let f = initialFile {
            win.orderFrontRegardless()
            print("window before: \(win.frame)"); fflush(stdout)
            Self.runSameNameTest(state: state, file: f)
        } else if let n = Int(ProcessInfo.processInfo.environment["ZEROCUT_TEST_FUZZ"] ?? ""), let f = initialFile {
            win.orderFrontRegardless()
            Self.runFuzz(state: state, window: win, file: f, steps: n)
        } else if let dir = autoExportDir, let f = initialFile {
            Self.runAutoExport(state: state, file: f, dir: dir)
        } else if let shot = screenshot {
            // Show without taking focus from what the person is doing.
            win.orderFrontRegardless()
            if let f = initialFile { state.open(URL(fileURLWithPath: f)) }
            var frames = 0
            var exportPanel: NSWindow?
            Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { t in
                MainActor.assumeIsolated {
                    frames += 1
                    win.contentView?.needsDisplay = true
                    win.displayIfNeeded()
                    let sheetShot = ProcessInfo.processInfo.environment["ZEROCUT_SHOT_SHEET"] != nil
                    if sheetShot && frames == 90 && state.hasFile {
                        if let n = Int(ProcessInfo.processInfo.environment["ZEROCUT_SHOT_PARTS"] ?? "") { state.splitEvenly(n) }
                        // Shown in a plain window: a sheet's frosted background doesn't come out in a capture.
                        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
                        panel.appearance = NSAppearance(named: .darkAqua)
                        if let list = ProcessInfo.processInfo.environment["ZEROCUT_SHOT_APPLY"] {
                            state.copyEdits()
                            let urls = list.split(separator: "|").map { URL(fileURLWithPath: String($0)) }
                            panel.setContentSize(NSSize(width: 680, height: 640))
                            panel.contentView = NSHostingView(rootView: ApplyCutsSheet(state: state, files: urls).background(Theme.panel).preferredColorScheme(.dark))
                        } else {
                            panel.contentView = NSHostingView(rootView: ExportSheet(state: state).background(Theme.panel).preferredColorScheme(.dark))
                        }
                        panel.isReleasedWhenClosed = false
                        panel.orderFrontRegardless()
                        exportPanel = panel
                    }
                    if frames >= (sheetShot ? 180 : 120) {
                        t.invalidate()
                        Self.capture(window: (sheetShot ? exportPanel : nil) ?? win, to: shot)
                        if sheetShot { exit(0) }  // quitting normally waits for the open sheet
                        NSApp.terminate(nil)
                    }
                }
            }
        } else {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if let f = initialFile { state.open(URL(fileURLWithPath: f)) }
            for u in pendingOpen { state.open(u) }
            pendingOpen = []
        }
    }

    @MainActor static func capture(window: NSWindow, to path: String) {
        guard let view = window.contentView else { return }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        drawVideoFrame(into: rep, root: view)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try data.write(to: url) } catch {
            FileHandle.standardError.write("Could not write screenshot: \(error.localizedDescription)\n".data(using: .utf8) ?? Data())
        }
    }

    /// Test switch: thousands of random editing actions on a test video, redrawing the window after
    /// each and printing every action first, to find anything that crashes or freezes the app.
    @MainActor static func runFuzz(state: AppState, window: NSWindow, file: String, steps: Int) {
        var seed = UInt64(ProcessInfo.processInfo.environment["ZEROCUT_TEST_SEED"] ?? "") ?? UInt64(Date().timeIntervalSince1970)
        func rnd() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
        func pick(_ n: Int) -> Int { Int(rnd() % UInt64(max(1, n))) }
        func anyTime() -> Double {
            let d = max(1, state.duration)
            switch pick(6) {
            case 0: return -5
            case 1: return d + 50
            case 2: return 0
            case 3: return d
            default: return Double(pick(100_000)) / 100_000 * d
            }
        }
        let keys: [(UInt16, String, NSEvent.ModifierFlags)] = [
            (34, "i", []), (31, "o", []), (11, "b", []), (11, "B", [.shift]), (0, "a", []), (45, "n", []), (24, "=", [.shift]),
            (51, "\u{7f}", []), (43, ",", []), (47, ".", []), (123, "", []), (124, "", []), (123, "", [.option]), (124, "", [.option]),
            (123, "", [.shift]), (124, "", [.shift]), (126, "", []), (125, "", []), (126, "", [.command]), (125, "", [.command]),
            (6, "z", []), (6, "z", [.command]), (6, "z", [.command, .shift]), (38, "j", []), (37, "l", []), (40, "k", []),
            (49, " ", []), (115, "", []), (119, "", []), (15, "r", []),
        ]
        print("fuzz seed \(seed)"); fflush(stdout)
        // The actions change saved settings (mode, layout, snapping…): put them all back at the end.
        let domain = Bundle.main.bundleIdentifier ?? "io.github.sahilsk.zerocut"
        let savedSettings = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
        func finish(_ code: Int32) -> Never {
            UserDefaults.standard.setPersistentDomain(savedSettings, forName: domain)
            UserDefaults.standard.synchronize()
            exit(code)
        }
        state.open(URL(fileURLWithPath: file))
        // Exports and snapshots go only into a fresh temporary folder.
        let outFolder = FileManager.default.temporaryDirectory.appendingPathComponent("zerocut-fuzz-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)
        state.outDir = outFolder.path
        state.replaceOriginal = false
        state.existingPolicy = .keepBoth
        let withExports = ProcessInfo.processInfo.environment["ZEROCUT_TEST_FUZZ_EXPORT"] != nil
        var step = 0
        Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated {
                if state.loading { return }
                guard state.hasFile else { if state.alertMessage != nil { print("could not open"); finish(2) }; return }
                step += 1
                if step > steps { print("fuzz finished \(steps) steps without a crash"); fflush(stdout); finish(0) }
                var name = ""
                if withExports && pick(40) == 0 {
                    switch pick(3) {
                    case 0: name = "EXPORT"; state.replaceOriginal = false; state.startExport(confirmed: true)
                    case 1: name = "CANCEL EXPORT"; state.cancelExport()
                    default: name = "SNAPSHOT"; state.snapshot()
                    }
                    print("\(step) \(name) | parts \(state.segments.count) exporting \(state.exporting)"); fflush(stdout)
                    state.showResults = false
                    return
                }
                switch pick(22) {
                case 0: let v = anyTime(); name = "seek \(v)"; state.seek(v)
                case 1: name = "stepFrame"; state.stepFrame(pick(2) == 0 ? -1 : 1)
                case 2: name = "seekKeyframe"; state.seekKeyframe(pick(2) == 0 ? -1 : 1)
                case 3: let v = anyTime(); name = "blade \(v)"; state.blade(at: v)
                case 4: name = "removeSegment"; state.removeSegment(state.segments.isEmpty ? nil : state.segments[pick(state.segments.count)].id)
                case 5: name = "duplicate"; if let sg = state.segments.randomElement() { state.duplicateSegment(sg.id) }
                case 6: name = "move"; if let sg = state.segments.randomElement() { state.moveSegment(sg.id, by: pick(2) == 0 ? -1 : 1) }
                case 7: let z = [0.1, 1, 3, 50, 2000, 5000][pick(6)]; name = "zoom \(z)"; state.setZoom(z, anchor: anyTime())
                case 8: let v = anyTime(); name = "viewStart \(v)"; state.viewStart = state.clampViewStart(v)
                case 9:
                    if let sg = state.segments.randomElement() { let a = anyTime(), b = anyTime(); name = "setTimes \(a) \(b)"; _ = state.setTimes(sg.id, start: a, end: b) }
                case 10: let n = [1, 2, 7, 50, 400][pick(5)]; name = "splitEvenly \(n)"; state.splitEvenly(n)
                case 11: let v = [0.05, 0.1, 1, 7.5][pick(4)]; name = "splitEvery \(v)"; state.splitEvery(v)
                case 12: name = "include"; if let sg = state.segments.randomElement() { state.setInclude(sg.id, !sg.include) }
                case 13: name = "mode"; state.mode = state.mode == .keep ? .remove : .keep
                case 14: name = "layout"; state.layout = state.layout == .merged ? .separate : .merged
                case 15: name = "names"; _ = state.plannedNames(); _ = state.defaultSingleName(); _ = state.chosenSingleName()
                case 16:
                    if let sg = state.segments.randomElement() { state.beginDrag(); let v = anyTime(); name = "dragEdge \(v)"; state.dragEdge(sg.id, isStart: pick(2) == 0, to: v) }
                case 17: name = "snapped"; _ = state.snapped(anyTime(), pixelsPerSecond: Double(pick(5000)))
                case 18: name = "reset"; state.resetSegments()
                case 19: name = "label"; if let sg = state.segments.randomElement() { state.setLabel(sg.id, ["", "a/b:c", String(repeating: "x", count: 300)][pick(3)]) }
                case 20: name = "tool"; state.tool = state.tool == .blade ? .select : .blade
                default:
                    let k = keys[pick(keys.count)]
                    name = "key \(k.0) \(k.1)"
                    if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: k.2, timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, characters: k.1, charactersIgnoringModifiers: k.1.lowercased(), isARepeat: false, keyCode: k.0) {
                        _ = state.handleKey(e)
                    }
                }
                print("\(step) \(name) | parts \(state.segments.count) zoom \(state.zoom)"); fflush(stdout)
                state.alertMessage = nil
                window.contentView?.needsDisplay = true
                window.displayIfNeeded()
            }
        }
    }

    /// Test switch: join two parts and save them under the original's own name with "Replace it".
    @MainActor static func runSameNameTest(state: AppState, file: String) {
        let saved = (state.existingPolicy, state.layout, state.outDir, state.replaceOriginal)
        var savedTemplate: String?
        state.open(URL(fileURLWithPath: file))
        var step = 0
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { t in
            MainActor.assumeIsolated {
                if state.loading || state.exporting { return }
                if step == 0 {
                    guard state.hasFile else { return }
                    state.splitEvenly(3)
                    state.segments[1].include = false
                    let separate = ProcessInfo.processInfo.environment["ZEROCUT_TEST_SEPARATE"] != nil
                    state.layout = separate ? .separate : .merged
                    state.outDir = ""
                    state.replaceOriginal = false
                    state.existingPolicy = .replace
                    if separate { savedTemplate = state.cutTemplate; state.cutTemplate = "${FILENAME}${EXT}" }
                    state.saveName = (file as NSString).lastPathComponent
                    state.startExport(confirmed: true)
                    step = 1
                } else {
                    for r in state.exportResults { print("\(r.ok ? "OK  " : "FAIL") \((r.path as NSString).lastPathComponent) — \(r.note)") }
                    if let w = NSApp.windows.first(where: { $0.contentView is NSHostingView<ContentView> }) {
                        print("window after:  \(w.frame) (results sheet shown: \(state.showResults))")
                        if let shot = ProcessInfo.processInfo.environment["ZEROCUT_TEST_SHOT"] { Self.capture(window: w, to: shot) }
                    }
                    print("timeline kept: \(state.segments.count) parts, \(TimeFmt.format(state.duration)) long; changed-on-disk banner: \(state.changedOnDisk) (\(state.changedOnDiskReason))")
                    t.invalidate()
                    state.existingPolicy = saved.0; state.layout = saved.1; state.outDir = saved.2; state.replaceOriginal = saved.3
                    if let tpl = savedTemplate { state.cutTemplate = tpl }
                    fflush(stdout)
                    exit(0)
                }
            }
        }
    }

    /// Test switch: open a file, split it into 3 parts, export them separately and then joined, print the results.
    @MainActor static func runAutoExport(state: AppState, file: String, dir: String) {
        let saved = (state.outDir, state.layout, state.mode, state.segmentsToChapters)
        let restore: () -> Void = {
            state.outDir = saved.0
            state.layout = saved.1
            state.mode = saved.2
            state.segmentsToChapters = saved.3
        }
        state.open(URL(fileURLWithPath: file))
        var step = 0
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { t in
            MainActor.assumeIsolated {
                if state.loading || state.exporting { return }
                if let a = state.alertMessage { print("ALERT: \(a)"); t.invalidate(); restore(); NSApp.terminate(nil); return }
                switch step {
                case 0:
                    guard state.hasFile else { return }
                    state.outDir = dir
                    state.splitEvenly(3)
                    state.segments[1].include = false
                    state.layout = .separate
                    state.startExport()
                case 1, 3, 5, 7:
                    for r in state.exportResults { print("\(r.ok ? "OK  " : "FAIL") \((r.path as NSString).lastPathComponent) — \(r.note)") }
                    let env = ProcessInfo.processInfo.environment
                    if step == 3 && env["ZEROCUT_TEST_APPLY"] == nil && env["ZEROCUT_TEST_REPLACE"] == nil { t.invalidate(); restore(); NSApp.terminate(nil); return }
                    if step == 5 && env["ZEROCUT_TEST_REPLACE"] == nil { t.invalidate(); restore(); NSApp.terminate(nil); return }
                    if step == 7 { t.invalidate(); restore(); NSApp.terminate(nil); return }
                case 4:
                    // Copy these parts and apply them to another file (for example a proxy).
                    state.copyEdits()
                    if let other = ProcessInfo.processInfo.environment["ZEROCUT_TEST_APPLY"], let r = state.copiedEdits {
                        state.layout = .separate
                        let urls = other.split(separator: "|").map { URL(fileURLWithPath: String($0)) }
                        let stretch: Bool? = ProcessInfo.processInfo.environment["ZEROCUT_TEST_STRETCH"].map { $0 == "1" }
                        state.applyEdits(r, to: urls, stretch: stretch)
                    }
                case 6:
                    // Replace the original with one part (2 s to 8 s).
                    state.segments = [Segment(start: 2, end: 8)]
                    state.currentID = state.segments.first?.id
                    state.layout = .separate
                    state.replaceOriginal = true
                    state.startExport(confirmed: true)
                case 2:
                    state.layout = .merged
                    state.segmentsToChapters = true
                    state.startExport()
                default: break
                }
                step += 1
            }
        }
    }

    /// Video layers aren't included by cacheDisplay, so paint the current frame where the player sits.
    @MainActor static func drawVideoFrame(into rep: NSBitmapImageRep, root: NSView) {
        func findPlayer(_ v: NSView) -> AVPlayerView? {
            if let p = v as? AVPlayerView { return p }
            for s in v.subviews { if let p = findPlayer(s) { return p } }
            return nil
        }
        guard let pv = findPlayer(root), let item = pv.player?.currentItem else { return }
        let gen = AVAssetImageGenerator(asset: item.asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        guard let cg = try? gen.copyCGImage(at: item.currentTime(), actualTime: nil) else { return }
        var r = pv.convert(pv.bounds, to: root)
        if root.isFlipped { r.origin.y = root.bounds.height - r.maxY }
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        guard iw > 0, ih > 0, r.width > 0, r.height > 0 else { return }
        let scale = min(r.width / iw, r.height / ih)
        let dst = NSRect(x: r.midX - iw * scale / 2, y: r.midY - ih * scale / 2, width: iw * scale, height: ih * scale)
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        NSImage(cgImage: cg, size: NSSize(width: iw, height: ih)).draw(in: dst)
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            if let st = state, let u = urls.first { st.open(u) } else { pendingOpen += urls }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = MainActor.assumeIsolated { state?.exporting ?? false }
        if busy, screenshot == nil {
            let a = NSAlert()
            a.messageText = "An export is still running"
            a.informativeText = "Quit anyway? The unfinished file will be removed."
            a.addButton(withTitle: "Keep exporting")
            a.addButton(withTitle: "Quit")
            if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { state?.shutdown() }
    }

    // MARK: Menu

    @MainActor private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About ZeroCut", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", #selector(menuSettings), ","))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide ZeroCut", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit ZeroCut", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(item("Open…", #selector(menuOpen), "o"))
        fileMenu.addItem(item("Join videos…", #selector(menuJoin), "j"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Save project…", #selector(menuSaveProject), "s"))
        fileMenu.addItem(item("Open project…", #selector(menuOpenProject), ""))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Export…", #selector(menuExport), "e"))
        fileMenu.addItem(item("Apply These Cuts to Another Video…", #selector(menuApplyCuts), ""))
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem(); main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let helpItem = NSMenuItem(); main.addItem(helpItem)
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(item("Keyboard shortcuts", #selector(menuShortcuts), "/"))
        helpMenu.addItem(item("Command log", #selector(menuLog), "l"))
        helpMenu.addItem(.separator())
        helpMenu.addItem(item("Save Diagnostic Report…", #selector(menuDiagnostics), ""))
        helpItem.submenu = helpMenu
        NSApp.mainMenu = main
    }

    private func item(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc func menuOpen() { MainActor.assumeIsolated { state?.chooseFile() } }
    @objc func menuJoin() { MainActor.assumeIsolated { state?.showJoin = true } }
    @objc func menuSaveProject() { MainActor.assumeIsolated { state?.saveProject() } }
    @objc func menuOpenProject() { MainActor.assumeIsolated { state?.openProject() } }
    @objc func menuExport() { MainActor.assumeIsolated { if state?.hasFile == true { state?.showExportSheet = true } } }
    @objc func menuApplyCuts() { MainActor.assumeIsolated { state?.applyCurrentCutsToOtherVideos() } }
    @objc func menuSettings() { MainActor.assumeIsolated { state?.showSettings = true } }
    @objc func menuShortcuts() { MainActor.assumeIsolated { state?.showShortcuts = true } }
    @objc func menuDiagnostics() { MainActor.assumeIsolated { state?.saveDiagnosticReport() } }
    @objc func menuLog() { MainActor.assumeIsolated { state?.showLog = true } }
}

let app = NSApplication.shared
let delegate = AppDelegate(screenshot: screenshotPath)
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
#else
print("The ZeroCut window needs macOS. Use zerocut-cli on this system.")
#endif
