import XCTest
@testable import ZeroCutCore

/// Camera (e.g. DJI) data tracks: ffmpeg can't write them into MP4, so the app copies them in.
final class CameraDataTests: XCTestCase {
    func run(_ args: [String]) -> RunResult { Tools.runBlocking(Tools.find("ffmpeg")!, args, cancel: nil, onStdoutLine: nil) }
    func probe(_ p: String) -> MediaInfo? {
        let r = Tools.runBlocking(Tools.find("ffprobe")!, ["-v", "error", "-of", "json", "-show_format", "-show_chapters", "-show_entries", "stream", "-i", p], cancel: nil, onStdoutLine: nil)
        return MediaInfo.parse(path: p, json: r.stdout)
    }

    /// A DJI-like "djmd" data track template (handler "meta", name "DJI meta").
    func djiTemplate() -> MP4Tracks.TrackTemplate {
        typealias M = MP4Tracks
        var t = Data()
        t += M.be32(0); t += M.be32(0); t += M.be32(9); t += M.be32(0); t += M.be32(0)   // times, track id, reserved, duration
        t += Data(count: 8); t += Data(count: 8)                                         // reserved, layer/group/volume/reserved
        var matrix = Data()
        matrix += M.be32(0x10000); matrix += Data(count: 12); matrix += M.be32(0x10000); matrix += Data(count: 12); matrix += M.be32(0x40000000)
        t += matrix; t += M.be32(0); t += M.be32(0)                                      // matrix, width, height
        let tkhd = M.fullBox("tkhd", flags: 3, t)
        let mdhd = M.fullBox("mdhd", M.be32(0) + M.be32(0) + M.be32(30) + M.be32(0) + Data([0x55, 0xc4, 0, 0]))
        let hdlr = M.fullBox("hdlr", M.be32(0) + Data("meta".utf8) + Data(count: 12) + Data("DJI meta".utf8) + Data([0]))
        let nmhd = M.fullBox("nmhd", Data())
        let dinf = M.box("dinf", M.fullBox("dref", M.be32(1) + M.fullBox("url ", flags: 1, Data())))
        let entry = M.be32(16) + Data("djmd".utf8) + Data(count: 6) + Data([0, 1])
        let stsd = M.fullBox("stsd", M.be32(1) + entry)
        return M.TrackTemplate(tkhd: tkhd, mdhd: mdhd, hdlr: hdlr, minfOther: [nmhd, dinf], stsd: stsd, udta: nil, timescale: 30, format: "djmd")
    }

    func testDJIDataIsCopiedIntoMP4() throws {
        guard Tools.find("ffmpeg") != nil else { throw XCTSkip("no ffmpeg") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cc-dji-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("DJI_0001.MP4").path
        XCTAssertTrue(run(["-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=20", "-f", "lavfi", "-i", "sine=duration=20",
                           "-c:v", "libx264", "-g", "60", "-c:a", "aac", "-movflags", "+faststart", "-y", src]).ok)
        let samples = (0..<600).map { MP4Tracks.NewSample(data: Data(String(format: "djmd-sample-%04d", $0).utf8), duration: 1) }
        try MP4Tracks.appendTracks(to: src, [(djiTemplate(), samples)])

        if let keep = ProcessInfo.processInfo.environment["ZEROCUT_SAVE_DJI"] { try? FileManager.default.copyItem(atPath: src, toPath: keep) }
        // ffmpeg sees it like a real DJI file: a data track it can't name.
        let info = try XCTUnwrap(probe(src))
        XCTAssertEqual(info.streams.count, 3)
        XCTAssertTrue(info.streams[2].isUnknownData, "\(info.streams[2])")
        XCTAssertEqual(info.streams[2].codecTag, "djmd")

        // Cut 7.3 s → 15 s (starts on the keyframe at 6 s) without the data track, then copy it in.
        var o = CutPlanner.CutOptions(); o.outFormat = "mp4"
        let out = dir.appendingPathComponent("cut.mp4").path
        XCTAssertTrue(run(CutPlanner.segmentArgs(info: info, keep: [0, 1], from: 7.3, to: 15, opts: o, outPath: out)).ok)
        let outLen = try XCTUnwrap(probe(out)?.validDuration)
        let counts = try MP4Tracks.embed(from: src, ordinals: [2], pieces: [(start: 6.0, length: outLen)], into: out)
        XCTAssertEqual(counts.first ?? 0, Int((outLen * 30).rounded()), accuracy: 1)

        // The new file has the data track, ffmpeg reads it, and the samples are byte-identical.
        let cut = try XCTUnwrap(probe(out))
        XCTAssertEqual(cut.streams.count, 3)
        XCTAssertEqual(cut.streams[2].codecTag, "djmd")
        XCTAssertEqual(cut.streams[2].title, "DJI meta")
        let (_, refs) = try XCTUnwrap(MP4Tracks.readTracks(path: out, ordinals: [2]).first)
        let bytes = try MP4Tracks.readSamples(path: out, refs)
        XCTAssertEqual(String(decoding: bytes.first ?? Data(), as: UTF8.self), "djmd-sample-0180")
        XCTAssertEqual(String(decoding: bytes.last ?? Data(), as: UTF8.self), String(format: "djmd-sample-%04d", 180 + bytes.count - 1))
        XCTAssertEqual(refs.first?.dts, 0)
        // Picture still plays and nothing else changed.
        XCTAssertTrue(run(["-v", "error", "-i", out, "-map", "0:v", "-map", "0:a", "-f", "null", "-"]).ok)
        XCTAssertEqual(cut.streams[0].codecName, "h264")

        // Joining two pieces: samples follow one another.
        let out2 = dir.appendingPathComponent("joined.mp4").path
        XCTAssertTrue(run(["-v", "error", "-i", out, "-map", "0:0", "-map", "0:1", "-c", "copy", "-y", out2]).ok)
        try MP4Tracks.embed(from: src, ordinals: [2], pieces: [(start: 0, length: 2), (start: 10, length: 1)], into: out2)
        let (_, r2) = try XCTUnwrap(MP4Tracks.readTracks(path: out2, ordinals: [2]).first)
        let b2 = try MP4Tracks.readSamples(path: out2, r2).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(b2.count, 90)
        XCTAssertEqual(b2[59], "djmd-sample-0059")
        XCTAssertEqual(b2[60], "djmd-sample-0300")
    }
}
