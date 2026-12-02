import XCTest
@testable import ZeroCutCore

final class PlannerTests: XCTestCase {
    func info(_ fmt: String = "mov,mp4,m4a,3gp,3g2,mj2", path: String = "/v/in.mp4", dur: Double = 100) -> MediaInfo {
        MediaInfo(path: path, formatName: fmt, formatLongName: "", duration: dur, size: nil, bitRate: nil,
                  streams: [
                    StreamInfo(index: 0, codecType: "video", codecName: "h264", codecTag: "avc1", width: 1920, height: 1080, fps: 25, channels: nil, sampleRate: nil, language: nil, title: nil, isAttachedPic: false, hasBFrames: 2, bitRate: nil),
                    StreamInfo(index: 1, codecType: "audio", codecName: "aac", codecTag: "mp4a", width: nil, height: nil, fps: nil, channels: 2, sampleRate: "48000", language: nil, title: nil, isAttachedPic: false, hasBFrames: 0, bitRate: nil),
                  ], chapters: [])
    }

    func testTimeFormat() {
        XCTAssertEqual(TimeFmt.format(3723.5), "01:02:03.500")
        XCTAssertEqual(TimeFmt.format(5.123, fileNameFriendly: true), "00.00.05.123")
        XCTAssertEqual(TimeFmt.parse("1:02:03.5"), 3723.5)
        XCTAssertEqual(TimeFmt.parse("90"), 90)
        XCTAssertEqual(TimeFmt.parse("1:30,5"), 90.5)
        XCTAssertNil(TimeFmt.parse("abc"))
        XCTAssertNil(TimeFmt.parse(""))
    }

    func testCutArgs() {
        let a = CutPlanner.segmentArgs(info: info(), keep: [0, 1], from: 10, to: 20, opts: .init(), outPath: "/o.mp4")
        let s = a.joined(separator: " ")
        XCTAssertTrue(s.contains("-ss 10.000000 -i /v/in.mp4 -t 10.000000 -avoid_negative_ts make_zero"))
        XCTAssertTrue(s.contains("-map 0:0 -c:0 copy -map 0:1 -c:1 copy -map_metadata 0 -movflags +faststart -ignore_unknown -f mp4 -y /o.mp4"))
        // Whole file: no -ss, no -t
        let b = CutPlanner.segmentArgs(info: info(), keep: [0], from: 0, to: 100, opts: .init(), outPath: "/o.mp4").joined(separator: " ")
        XCTAssertFalse(b.contains("-ss"))
        XCTAssertFalse(b.contains(" -t "))
    }

    func testMatroskaCompensation() {
        var o = CutPlanner.CutOptions(); o.outFormat = "matroska"
        let s = CutPlanner.segmentArgs(info: info("matroska,webm", path: "/v/a.mkv"), keep: [0, 1], from: 10, to: 20, opts: o, outPath: "/o.mkv").joined(separator: " ")
        XCTAssertTrue(s.contains("-ss 10.131435 -itsoffset 0.131435 -i"))
        XCTAssertTrue(s.contains("-default_mode infer_no_subs"))
    }

    func testDefaultFormat() {
        XCTAssertEqual(CutPlanner.defaultFormat(for: info()), "mp4")
        XCTAssertEqual(CutPlanner.defaultFormat(for: info(path: "/v/a.mov")), "mov")
        XCTAssertEqual(CutPlanner.defaultFormat(for: info("matroska,webm", path: "/v/a.mkv")), "matroska")
        XCTAssertEqual(CutPlanner.outExtension(inputPath: "/v/a.MP4", format: "mp4", defaultFormat: "mp4"), ".MP4")
        XCTAssertEqual(CutPlanner.outExtension(inputPath: "/v/a.mp4", format: "matroska", defaultFormat: "mp4"), ".mkv")
    }

    func testInvertAndNames() {
        let g = CutPlanner.invert([(10, 20), (15, 30), (50, 60)], duration: 100)
        XCTAssertEqual(g.map { $0.0 }, [0, 30, 60])
        XCTAssertEqual(g.map { $0.1 }, [10, 50, 100])
        let n = CutPlanner.fileName(template: "${FILENAME}-${CUT_FROM}-${CUT_TO}${SEG_SUFFIX}${EXT}", inputPath: "/v/My clip.mp4",
                                    from: 5.5, to: 65, segSuffix: "-seg1", ext: ".mp4", segNum: 1, label: "", epochMs: 0)
        XCTAssertEqual(n, "My clip-00.00.05.500-00.01.05.000-seg1.mp4")
    }

    func testConcatList() {
        XCTAssertEqual(CutPlanner.concatListText(["/a/it's.mp4"]), "file 'file:/a/it'\\''s.mp4'\n")
    }
}
