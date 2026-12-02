import XCTest
@testable import ZeroCutCore

/// Real ffmpeg runs: cut a generated video and prove the packets are byte-identical to the source.
final class LosslessTests: XCTestCase {
    var dir: URL!
    var src: String!

    override func setUpWithError() throws {
        guard let ffmpeg = Tools.find("ffmpeg") else { throw XCTSkip("ffmpeg not installed") }
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zerocut-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        src = dir.appendingPathComponent("source clip.mp4").path
        let r = Tools.runBlocking(ffmpeg, ["-hide_banner", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=30",
                                           "-f", "lavfi", "-i", "sine=frequency=440:duration=30",
                                           "-c:v", "libx264", "-g", "60", "-bf", "2", "-c:a", "aac", "-metadata", "title=My test",
                                           "-y", src], cancel: nil, onStdoutLine: nil)
        guard r.ok else { throw XCTSkip("couldn't make a test video: \(r.errorSummary)") }
    }

    override func tearDown() { if let d = dir { try? FileManager.default.removeItem(at: d) } }

    func packetHashes(_ path: String, stream: String) -> [String] {
        guard let ffmpeg = Tools.find("ffmpeg") else { return [] }
        let r = Tools.runBlocking(ffmpeg, ["-hide_banner", "-i", path, "-map", "0:\(stream)", "-c", "copy", "-f", "framemd5", "-"], cancel: nil, onStdoutLine: nil)
        return String(decoding: r.stdout, as: UTF8.self).split(separator: "\n").filter { !$0.hasPrefix("#") }
            .compactMap { $0.split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } }
    }

    func isContiguousSub(_ part: [String], of whole: [String]) -> Bool {
        guard !part.isEmpty, part.count <= whole.count else { return false }
        for i in 0...(whole.count - part.count) where whole[i] == part[0] {
            if Array(whole[i..<(i + part.count)]) == part { return true }
        }
        return false
    }

    func probe(_ p: String) -> MediaInfo? {
        guard let ffprobe = Tools.find("ffprobe") else { return nil }
        let r = Tools.runBlocking(ffprobe, ["-v", "error", "-of", "json", "-show_chapters", "-show_format", "-show_entries", "stream", "-i", p], cancel: nil, onStdoutLine: nil)
        return MediaInfo.parse(path: p, json: r.stdout)
    }

    func cut(_ info: MediaInfo, _ from: Double, _ to: Double, _ name: String) throws -> String {
        let out = dir.appendingPathComponent(name).path
        var o = CutPlanner.CutOptions(); o.outFormat = CutPlanner.defaultFormat(for: info)
        let args = CutPlanner.segmentArgs(info: info, keep: info.streams.map { $0.index }, from: from, to: to, opts: o, outPath: out)
        let r = Tools.runBlocking(try XCTUnwrap(Tools.find("ffmpeg")), args, cancel: nil, onStdoutLine: nil)
        XCTAssertTrue(r.ok, r.errorSummary)
        return out
    }

    func testCutIsBitExactAndKeepsEverything() throws {
        let info = try XCTUnwrap(probe(src))
        let out = try cut(info, 7.3, 18.2, "part.mp4")
        let o = try XCTUnwrap(probe(out))
        XCTAssertEqual(o.streams.map { $0.codecName }, info.streams.map { $0.codecName })
        XCTAssertEqual(o.streams.first?.width, 640)
        XCTAssertGreaterThan(o.validDuration ?? 0, 10.5)
        XCTAssertLessThan(o.validDuration ?? 99, 13.5)  // starts on the keyframe at 6.0 s
        for s in ["v:0", "a:0"] {
            let a = packetHashes(src, stream: s), b = packetHashes(out, stream: s)
            XCTAssertTrue(isContiguousSub(b, of: a), "stream \(s): output packets must be an untouched run of source packets (\(b.count) of \(a.count))")
        }
        // Tags kept
        let r = Tools.runBlocking(Tools.find("ffprobe")!, ["-v", "error", "-show_entries", "format_tags=title", "-of", "csv=p=0", out], cancel: nil, onStdoutLine: nil)
        XCTAssertEqual(String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "My test")
    }

    func testMergeIsBitExact() throws {
        let info = try XCTUnwrap(probe(src))
        let p1 = try cut(info, 2, 6, "p1.mp4"), p2 = try cut(info, 20, 26, "p2.mp4")
        let list = dir.appendingPathComponent("list.txt")
        try CutPlanner.concatListText([p1, p2]).write(to: list, atomically: true, encoding: .utf8)
        let out = dir.appendingPathComponent("merged.mp4").path
        let args = CutPlanner.concatArgs(listFile: list.path, streamIndices: [0, 1], metadataFrom: src, chaptersFile: nil, outFormat: "mp4", fastStart: true, outPath: out, exactPackets: true)
        let r = Tools.runBlocking(Tools.find("ffmpeg")!, args, cancel: nil, onStdoutLine: nil)
        XCTAssertTrue(r.ok, r.errorSummary)
        let whole = packetHashes(src, stream: "v:0")
        let merged = packetHashes(out, stream: "v:0")
        XCTAssertEqual(merged, packetHashes(p1, stream: "v:0") + packetHashes(p2, stream: "v:0"))
        XCTAssertTrue(merged.allSatisfy { whole.contains($0) })
        XCTAssertEqual(probe(out)?.streams.count, 2)
    }

    func testMatroskaCut() throws {
        let mkv = dir.appendingPathComponent("src.mkv").path
        _ = Tools.runBlocking(Tools.find("ffmpeg")!, ["-hide_banner", "-i", src, "-c", "copy", "-y", mkv], cancel: nil, onStdoutLine: nil)
        let info = try XCTUnwrap(probe(mkv))
        XCTAssertEqual(CutPlanner.defaultFormat(for: info), "matroska")
        let out = try cut(info, 10, 20, "part.mkv")
        XCTAssertTrue(isContiguousSub(packetHashes(out, stream: "v:0"), of: packetHashes(mkv, stream: "v:0")))
    }

    /// Decompiled rule (concat sub_100323328): H.264 packets are only rewritten when auto_convert is on.
    /// Halves of one recording share codec headers, so they can be joined packet-for-packet.
    func testJoinFilesHeaderRule() async throws {
        let info = try XCTUnwrap(probe(src))
        let a = try cut(info, 0, 12, "a.mp4"), b = try cut(info, 12, 30, "b.mp4")
        let ha = await Tools.headerHashes(a), hb = await Tools.headerHashes(b)
        XCTAssertFalse((ha[0] ?? "").isEmpty)
        XCTAssertEqual(ha, hb)
        let list = dir.appendingPathComponent("j.txt")
        try CutPlanner.concatListText([a, b]).write(to: list, atomically: true, encoding: .utf8)
        for exact in [true, false] {
            let out = dir.appendingPathComponent("j\(exact).mp4").path
            let args = CutPlanner.concatArgs(listFile: list.path, streamIndices: [0, 1], metadataFrom: a, chaptersFile: nil, outFormat: "mp4", fastStart: true, outPath: out, exactPackets: exact)
            XCTAssertTrue(Tools.runBlocking(Tools.find("ffmpeg")!, args, cancel: nil, onStdoutLine: nil).ok)
            let joined = packetHashes(out, stream: "v:0"), parts = packetHashes(a, stream: "v:0") + packetHashes(b, stream: "v:0")
            if exact { XCTAssertEqual(joined, parts) } else { XCTAssertNotEqual(joined, parts) }  // auto_convert rewrites keyframes
            XCTAssertEqual(joined.count, parts.count)
        }
    }
}
