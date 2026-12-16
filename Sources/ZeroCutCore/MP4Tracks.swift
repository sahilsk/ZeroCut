import Foundation

/// Copies camera/drone data tracks (for example DJI "djmd" / "dbgi") from one MP4 into another.
///
/// ffmpeg reads these tracks but refuses to write them into MP4 ("Could not find tag for codec
/// none"), so after ffmpeg has cut the picture and sound, the data samples of the kept time range are
/// copied byte for byte from the original and added to the new file as the same kind of track
/// (same sample description, handler and name). The original's sample data is never changed.
enum MP4Tracks {
    enum Failure: Error, CustomStringConvertible {
        case unreadable(String)
        var description: String { if case .unreadable(let m) = self { return m }; return "" }
    }

    /// A data track's description, taken from the original file.
    struct TrackTemplate {
        var tkhd: Data
        var mdhd: Data
        var hdlr: Data
        var minfOther: [Data]   // media header, data information… (everything in minf but stbl)
        var stsd: Data          // sample description, kept exactly
        var udta: Data?
        var timescale: UInt32
        var format: String      // first sample entry's code, e.g. "djmd"
    }

    struct SampleRef {
        var offset: UInt64
        var size: UInt32
        var dts: UInt64
        var duration: UInt32
    }

    struct NewSample {
        var data: Data
        var duration: UInt32
    }

    // MARK: Byte helpers

    // Every read is bounds-checked: a short or damaged box gives 0 / "????" instead of stopping the app.
    static func byte(_ d: Data, _ o: Int) -> UInt8 { o >= d.startIndex && o < d.endIndex ? d[o] : 0 }
    static func u16(_ d: Data, _ o: Int) -> UInt16 { UInt16(byte(d, o)) << 8 | UInt16(byte(d, o + 1)) }
    static func u32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(byte(d, o)) << 24 | UInt32(byte(d, o + 1)) << 16 | UInt32(byte(d, o + 2)) << 8 | UInt32(byte(d, o + 3))
    }
    static func u64(_ d: Data, _ o: Int) -> UInt64 { UInt64(u32(d, o)) << 32 | UInt64(u32(d, o + 4)) }
    static func fourcc(_ d: Data, _ o: Int) -> String {
        guard o >= d.startIndex, o + 4 <= d.endIndex else { return "????" }
        return String(bytes: d[o..<(o + 4)].map { $0 >= 32 && $0 < 127 ? $0 : 63 }, encoding: .ascii) ?? "????"
    }
    static func be32(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]) }
    static func be64(_ v: UInt64) -> Data { be32(UInt32(v >> 32)) + be32(UInt32(v & 0xffff_ffff)) }
    static func put32(_ d: inout Data, _ o: Int, _ v: UInt32) {
        guard o >= 0, o + 4 <= d.count else { return }
        d.replaceSubrange(o..<(o + 4), with: be32(v))
    }
    static func put64(_ d: inout Data, _ o: Int, _ v: UInt64) {
        guard o >= 0, o + 8 <= d.count else { return }
        d.replaceSubrange(o..<(o + 8), with: be64(v))
    }

    static func box(_ type: String, _ payload: Data) -> Data {
        let size = payload.count + 8
        if size <= Int(UInt32.max) { return be32(UInt32(size)) + Data(type.utf8.prefix(4)) + payload }
        return be32(1) + Data(type.utf8.prefix(4)) + be64(UInt64(payload.count + 16)) + payload
    }
    static func fullBox(_ type: String, version: UInt8 = 0, flags: UInt32 = 0, _ payload: Data) -> Data {
        box(type, Data([version, UInt8((flags >> 16) & 0xff), UInt8((flags >> 8) & 0xff), UInt8(flags & 0xff)]) + payload)
    }

    struct Box {
        let type: String
        let range: Range<Int>
        let payload: Range<Int>
    }

    /// The boxes inside `r` of `d` (d must start at index 0).
    static func children(_ d: Data, _ r: Range<Int>) -> [Box] {
        var out: [Box] = []
        var p = r.lowerBound
        while p + 8 <= r.upperBound {
            var size = Int(u32(d, p))
            let type = fourcc(d, p + 4)
            var hdr = 8
            if size == 1 {
                guard p + 16 <= r.upperBound else { break }
                size = Int(clamping: u64(d, p + 8)); hdr = 16
            } else if size == 0 {
                size = r.upperBound - p
            }
            guard size >= hdr, p + size <= r.upperBound else { break }
            out.append(Box(type: type, range: p..<(p + size), payload: (p + hdr)..<(p + size)))
            p += size
        }
        return out
    }

    static func child(_ d: Data, _ b: Box, _ type: String) -> Box? { children(d, b.payload).first { $0.type == type } }

    // MARK: File level

    /// The top-level boxes of a file: (type, offset, size). Only headers are read.
    static func topLevel(_ fh: FileHandle, fileSize: UInt64) throws -> [(String, UInt64, UInt64)] {
        var out: [(String, UInt64, UInt64)] = []
        var p: UInt64 = 0
        while p + 8 <= fileSize {
            try fh.seek(toOffset: p)
            guard let h = try fh.read(upToCount: 16), h.count >= 8 else { break }
            var size = UInt64(u32(h, 0))
            let type = fourcc(h, 4)
            if size == 1 { guard h.count >= 16 else { break }; size = u64(h, 8) }
            else if size == 0 { size = fileSize - p }
            guard size >= 8, p + size <= fileSize else { break }
            out.append((type, p, size))
            p += size
        }
        return out
    }

    static func readMoov(_ path: String) throws -> (Data, UInt64, UInt64, UInt64) {
        guard let fh = FileHandle(forReadingAtPath: path) else { throw Failure.unreadable("can't open \(path)") }
        defer { try? fh.close() }
        let fileSize = try fh.seekToEnd()
        guard let m = try topLevel(fh, fileSize: fileSize).first(where: { $0.0 == "moov" }) else { throw Failure.unreadable("no moov box") }
        guard m.2 < 512 * 1024 * 1024 else { throw Failure.unreadable("moov box too large") }
        try fh.seek(toOffset: m.1)
        guard let d = try fh.read(upToCount: Int(m.2)), d.count == Int(m.2) else { throw Failure.unreadable("short read") }
        return (Data(d), m.1, m.2, fileSize)
    }

    // MARK: Reading tracks

    /// Reads the tracks at the given positions (the n-th track in the file; ffprobe numbers streams the same way).
    static func readTracks(path: String, ordinals: [Int]) throws -> [(TrackTemplate, [SampleRef])] {
        let (moov, _, _, _) = try readMoov(path)
        let top = children(moov, 0..<moov.count)
        guard let moovBox = top.first else { throw Failure.unreadable("bad moov") }
        let traks = children(moov, moovBox.payload).filter { $0.type == "trak" }
        return try ordinals.map { n in
            guard n >= 0, n < traks.count else { throw Failure.unreadable("track \(n) not found") }
            return try parseTrak(moov, traks[n])
        }
    }

    static func parseTrak(_ d: Data, _ trak: Box) throws -> (TrackTemplate, [SampleRef]) {
        guard let tkhd = child(d, trak, "tkhd"), let mdia = child(d, trak, "mdia"),
              let mdhd = child(d, mdia, "mdhd"), let hdlr = child(d, mdia, "hdlr"), let minf = child(d, mdia, "minf"),
              let stbl = child(d, minf, "stbl"), let stsd = child(d, stbl, "stsd") else {
            throw Failure.unreadable("incomplete track")
        }
        let mv = byte(d, mdhd.payload.lowerBound)
        let timescale = u32(d, mdhd.payload.lowerBound + (mv == 1 ? 20 : 12))
        let entry = stsd.payload.lowerBound + 8
        let format = entry + 8 <= stsd.payload.upperBound ? fourcc(d, entry + 4) : "????"
        let template = TrackTemplate(
            tkhd: Data(d[tkhd.range]), mdhd: Data(d[mdhd.range]), hdlr: Data(d[hdlr.range]),
            minfOther: children(d, minf.payload).filter { $0.type != "stbl" }.map { Data(d[$0.range]) },
            stsd: Data(d[stsd.range]), udta: child(d, trak, "udta").map { Data(d[$0.range]) },
            timescale: timescale, format: format)

        // Sample durations (stts)
        var durations: [UInt32] = []
        if let stts = child(d, stbl, "stts") {
            let n = Int(u32(d, stts.payload.lowerBound + 4))
            var o = stts.payload.lowerBound + 8
            for _ in 0..<n where o + 8 <= stts.payload.upperBound {
                let count = Int(u32(d, o)), delta = u32(d, o + 4)
                if count > 0 && count < 50_000_000 { durations += Array(repeating: delta, count: count) }
                o += 8
            }
        }
        // Sample sizes (stsz)
        var sizes: [UInt32] = []
        if let stsz = child(d, stbl, "stsz") {
            let fixed = u32(d, stsz.payload.lowerBound + 4)
            let n = Int(u32(d, stsz.payload.lowerBound + 8))
            if fixed != 0 { sizes = Array(repeating: fixed, count: n) }
            else {
                var o = stsz.payload.lowerBound + 12
                for _ in 0..<n where o + 4 <= stsz.payload.upperBound { sizes.append(u32(d, o)); o += 4 }
            }
        }
        // Chunk offsets (stco / co64)
        var chunks: [UInt64] = []
        if let stco = child(d, stbl, "stco") {
            let n = Int(u32(d, stco.payload.lowerBound + 4))
            var o = stco.payload.lowerBound + 8
            for _ in 0..<n where o + 4 <= stco.payload.upperBound { chunks.append(UInt64(u32(d, o))); o += 4 }
        } else if let co64 = child(d, stbl, "co64") {
            let n = Int(u32(d, co64.payload.lowerBound + 4))
            var o = co64.payload.lowerBound + 8
            for _ in 0..<n where o + 8 <= co64.payload.upperBound { chunks.append(u64(d, o)); o += 8 }
        }
        // Samples per chunk (stsc)
        var runs: [(first: Int, perChunk: Int)] = []
        if let stsc = child(d, stbl, "stsc") {
            let n = Int(u32(d, stsc.payload.lowerBound + 4))
            var o = stsc.payload.lowerBound + 8
            for _ in 0..<n where o + 12 <= stsc.payload.upperBound { runs.append((Int(u32(d, o)), Int(u32(d, o + 4)))); o += 12 }
        }
        var refs: [SampleRef] = []
        refs.reserveCapacity(sizes.count)
        var sample = 0
        var dts: UInt64 = 0
        var runIndex = 0
        for (ci, chunkOffset) in chunks.enumerated() {
            let chunkNo = ci + 1
            while runIndex + 1 < runs.count && runs[runIndex + 1].first <= chunkNo { runIndex += 1 }
            let per = runs.isEmpty ? 1 : runs[runIndex].perChunk
            var off = chunkOffset
            for _ in 0..<per {
                guard sample < sizes.count else { break }
                let dur = sample < durations.count ? durations[sample] : (durations.last ?? 1)
                refs.append(SampleRef(offset: off, size: sizes[sample], dts: dts, duration: dur))
                off += UInt64(sizes[sample]); dts += UInt64(dur); sample += 1
            }
        }
        return (template, refs)
    }

    static func readSamples(path: String, _ refs: [SampleRef]) throws -> [Data] {
        guard let fh = FileHandle(forReadingAtPath: path) else { throw Failure.unreadable("can't open \(path)") }
        defer { try? fh.close() }
        return try refs.map { r in
            try fh.seek(toOffset: r.offset)
            let d = try fh.read(upToCount: Int(r.size)) ?? Data()
            guard d.count == Int(r.size) else { throw Failure.unreadable("short sample read") }
            return d
        }
    }

    // MARK: Writing tracks

    /// Adds data tracks to an MP4 file: the sample data goes in a new mdat at the end and the
    /// file's index (moov) is rewritten after it. Existing picture and sound data aren't touched.
    static func appendTracks(to path: String, _ tracks: [(TrackTemplate, [NewSample])]) throws {
        let tracks = tracks.filter { !$0.1.isEmpty }
        guard !tracks.isEmpty else { return }
        let (moov, moovOffset, moovSize, fileSize) = try readMoov(path)
        guard let moovBox = children(moov, 0..<moov.count).first,
              let mvhd = children(moov, moovBox.payload).first(where: { $0.type == "mvhd" }) else { throw Failure.unreadable("no mvhd") }
        var mvhdData = Data(moov[mvhd.range])
        let mvhdVersion = byte(moov, mvhd.payload.lowerBound)
        guard mvhdData.count >= 12 else { throw Failure.unreadable("bad mvhd") }
        let movieTimescale = u32(moov, mvhd.payload.lowerBound + (mvhdVersion == 1 ? 20 : 12))
        var nextID = u32(mvhdData, mvhdData.count - 4)

        let moovIsLast = moovOffset + moovSize == fileSize
        let mdatStart = moovIsLast ? moovOffset : fileSize
        var payloadOffset = mdatStart + 16
        var newTraks = Data()
        var mdatPayload = Data()
        for (t, samples) in tracks {
            let id = nextID; nextID += 1
            let total = samples.reduce(UInt64(0)) { $0 + UInt64($1.duration) }
            // tkhd: new track id and duration (movie time scale)
            var tkhd = t.tkhd
            let tv = byte(tkhd, 8)
            let idOff = 8 + (tv == 1 ? 20 : 12)
            put32(&tkhd, idOff, id)
            let movieDur = t.timescale > 0 ? total * UInt64(movieTimescale) / UInt64(t.timescale) : total
            if tv == 1 { put64(&tkhd, idOff + 8, movieDur) } else { put32(&tkhd, idOff + 8, UInt32(clamping: movieDur)) }
            // mdhd: duration in the track's own time scale
            var mdhd = t.mdhd
            let mv = byte(mdhd, 8)
            if mv == 1 { put64(&mdhd, 8 + 24, total) } else { put32(&mdhd, 8 + 16, UInt32(clamping: total)) }
            // sample tables
            var stts = Data(), runs: [(UInt32, UInt32)] = []
            for s in samples {
                if let last = runs.last, last.1 == s.duration { runs[runs.count - 1].0 += 1 } else { runs.append((1, s.duration)) }
            }
            stts += be32(UInt32(runs.count)); for r in runs { stts += be32(r.0) + be32(r.1) }
            var stsz = be32(0) + be32(UInt32(samples.count))
            for s in samples { stsz += be32(UInt32(s.data.count)) }
            let stsc = be32(1) + be32(1) + be32(UInt32(samples.count)) + be32(1)
            let co64 = be32(1) + be64(payloadOffset)
            let stbl = box("stbl", t.stsd + fullBox("stts", stts) + fullBox("stsc", stsc) + fullBox("stsz", stsz) + fullBox("co64", co64))
            let minf = box("minf", t.minfOther.reduce(Data(), +) + stbl)
            let mdia = box("mdia", mdhd + t.hdlr + minf)
            newTraks += box("trak", tkhd + mdia + (t.udta ?? Data()))
            for s in samples { mdatPayload += s.data }
            payloadOffset += UInt64(samples.reduce(0) { $0 + $1.data.count })
        }
        put32(&mvhdData, mvhdData.count - 4, nextID)
        var moovChildren = Data()
        for c in children(moov, moovBox.payload) {
            moovChildren += c.type == "mvhd" ? mvhdData : Data(moov[c.range])
        }
        let newMoov = box("moov", moovChildren + newTraks)
        let mdat = be32(1) + Data("mdat".utf8) + be64(UInt64(16 + mdatPayload.count)) + mdatPayload

        guard let fh = FileHandle(forUpdatingAtPath: path) else { throw Failure.unreadable("can't write \(path)") }
        defer { try? fh.close() }
        if moovIsLast {
            try fh.truncate(atOffset: moovOffset)
        } else {
            // The old index stays in place as free space, so no other offset in the file changes.
            try fh.seek(toOffset: moovOffset + 4)
            try fh.write(contentsOf: Data("free".utf8))
        }
        try fh.seek(toOffset: mdatStart)
        try fh.write(contentsOf: mdat)
        try fh.write(contentsOf: newMoov)
        try fh.synchronize()
    }

    // MARK: Restoring the original's details

    /// Handler type ("vide", "soun", "meta", "tmcd"…) and first sample format ("hvc1", "djmd"…) of a trak.
    static func trackKey(_ d: Data, _ trak: Box) -> String {
        guard let mdia = child(d, trak, "mdia") else { return "?" }
        var h = "?", f = "?"
        if let hdlr = child(d, mdia, "hdlr"), hdlr.payload.count >= 12 { h = fourcc(d, hdlr.payload.lowerBound + 8) }
        if let minf = child(d, mdia, "minf"), let stbl = child(d, minf, "stbl"), let stsd = child(d, stbl, "stsd"),
           stsd.payload.count >= 16 { f = fourcc(d, stsd.payload.lowerBound + 12) }
        return h + "/" + f
    }

    /// Whether the original keeps a cover picture in its metadata area (moov/udta/meta/ilst/covr).
    static func hasCoverInMetadata(_ path: String) -> Bool {
        guard let (moov, _, _, _) = try? readMoov(path), let m = children(moov, 0..<moov.count).first,
              let udta = child(moov, m, "udta") else { return false }
        for meta in children(moov, udta.payload) where meta.type == "meta" {
            guard meta.payload.count > 4 else { continue }
            let inner = (meta.payload.lowerBound + 4)..<meta.payload.upperBound
            if let ilst = children(moov, inner).first(where: { $0.type == "ilst" }),
               children(moov, ilst.payload).contains(where: { $0.type == "covr" }) { return true }
        }
        return false
    }

    /// Makes an ffmpeg-written MP4 carry the original's file details:
    /// - the original's metadata area (moov/udta: encoder name, cover picture, maker tags such as DJI's
    ///   ©dji/dbcm/Xtra and its extra thumbnails snal/tnal) and the moov-level meta box, byte for byte;
    ///   anything ffmpeg added that the original doesn't have (chapters) is kept;
    /// - every track's handler (name) and language, copied from the matching original track;
    /// - the tracks in the original's order.
    /// Only the index is rewritten; picture and sound data aren't touched.
    static func restoreDetails(from source: String, into out: String) throws {
        let (src, _, _, _) = try readMoov(source)
        guard let srcMoov = children(src, 0..<src.count).first else { return }
        let srcKids = children(src, srcMoov.payload)
        let srcTraks = srcKids.filter { $0.type == "trak" }
        let srcUdta = srcKids.first { $0.type == "udta" }
        let srcMeta = srcKids.first { $0.type == "meta" }

        let (dst, moovOffset, moovSize, fileSize) = try readMoov(out)
        guard let dstMoov = children(dst, 0..<dst.count).first else { return }
        let dstKids = children(dst, dstMoov.payload)

        // Match each new track to the original track of the same kind (handler type + sample format),
        // in the original's order; leftovers (e.g. chapter text) go after.
        let dstTraks = dstKids.filter { $0.type == "trak" }
        let dstKeys = dstTraks.map { trackKey(dst, $0) }
        var pairs: [(dst: Int, src: Int?)] = []
        var used = Set<Int>()
        for (si, st) in srcTraks.enumerated() {
            let k = trackKey(src, st)
            if let i = dstKeys.indices.first(where: { !used.contains($0) && dstKeys[$0] == k }) { used.insert(i); pairs.append((i, si)) }
        }
        for i in dstKeys.indices where !used.contains(i) { pairs.append((i, nil)) }
        // Each matched track gets the original's handler (name) and language, whatever they are.
        var ordered: [Data] = []
        for (di, si) in pairs {
            let t = dstTraks[di]
            guard let si else { ordered.append(Data(dst[t.range])); continue }
            let st = srcTraks[si]
            var data = Data(dst[t.range])
            if let smdia = child(src, st, "mdia") {
                let shdlr = child(src, smdia, "hdlr").map { Data(src[$0.range]) }
                let lang = child(src, smdia, "mdhd").flatMap { mdhdLanguage(src, $0) }
                data = patchTrak(dst, t, hdlr: shdlr, language: lang) ?? data
            }
            ordered.append(data)
        }

        // Metadata area: the original's, plus what only the new file has.
        var udta: Data?
        let dstUdta = dstKids.first { $0.type == "udta" }
        if let su = srcUdta {
            let srcTypes = Set(children(src, su.payload).map { $0.type })
            var payload = Data(src[su.payload])
            if let du = dstUdta {
                for c in children(dst, du.payload) where !srcTypes.contains(c.type) && c.type != "meta" { payload += Data(dst[c.range]) }
            }
            udta = box("udta", payload)
        } else if let du = dstUdta {
            udta = Data(dst[du.range])
        }
        let meta: Data? = srcMeta.map { Data(src[$0.range]) } ?? dstKids.first { $0.type == "meta" }.map { Data(dst[$0.range]) }

        var payload = Data()
        for c in dstKids where c.type == "mvhd" { payload += Data(dst[c.range]) }
        payload += ordered.reduce(Data(), +)
        for c in dstKids where !["mvhd", "trak", "udta", "meta"].contains(c.type) { payload += Data(dst[c.range]) }
        if let u = udta { payload += u }
        if let m = meta { payload += m }
        try writeMoov(out, box("moov", payload), moovOffset: moovOffset, moovSize: moovSize, fileSize: fileSize)
    }

    /// The 2-byte packed language code of an mdhd box.
    static func mdhdLanguage(_ d: Data, _ mdhd: Box) -> Data? {
        let v = byte(d, mdhd.payload.lowerBound)
        let o = mdhd.payload.lowerBound + (v == 1 ? 32 : 20)
        guard o + 2 <= mdhd.payload.upperBound else { return nil }
        return Data(d[o..<(o + 2)])
    }

    /// A copy of a trak with its mdia/hdlr replaced and its mdhd language set.
    static func patchTrak(_ d: Data, _ trak: Box, hdlr: Data?, language: Data?) -> Data? {
        guard let mdia = child(d, trak, "mdia") else { return nil }
        var mdiaPayload = Data()
        for c in children(d, mdia.payload) {
            if c.type == "hdlr", let h = hdlr {
                mdiaPayload += h
            } else if c.type == "mdhd", let lang = language {
                var m = Data(d[c.range])
                let v = byte(m, 8)
                let o = 8 + (v == 1 ? 32 : 20)
                if o + 2 <= m.count { m.replaceSubrange(o..<(o + 2), with: lang) }
                mdiaPayload += m
            } else {
                mdiaPayload += Data(d[c.range])
            }
        }
        var trakPayload = Data()
        for c in children(d, trak.payload) { trakPayload += c.type == "mdia" ? box("mdia", mdiaPayload) : Data(d[c.range]) }
        return box("trak", trakPayload)
    }

    static func replaceMdiaHdlr(_ d: Data, _ trak: Box, with hdlr: Data) -> Data? {
        guard let mdia = child(d, trak, "mdia"), let old = child(d, mdia, "hdlr") else { return nil }
        var mdiaPayload = Data()
        for c in children(d, mdia.payload) { mdiaPayload += c.type == "hdlr" && c.range == old.range ? hdlr : Data(d[c.range]) }
        var trakPayload = Data()
        for c in children(d, trak.payload) { trakPayload += c.type == "mdia" ? box("mdia", mdiaPayload) : Data(d[c.range]) }
        return box("trak", trakPayload)
    }

    /// Replaces the file's index: a last index is cut off and rewritten; an earlier one becomes free space.
    static func writeMoov(_ path: String, _ newMoov: Data, moovOffset: UInt64, moovSize: UInt64, fileSize: UInt64) throws {
        guard let fh = FileHandle(forUpdatingAtPath: path) else { throw Failure.unreadable("can't write \(path)") }
        defer { try? fh.close() }
        if moovOffset + moovSize == fileSize {
            try fh.truncate(atOffset: moovOffset)
            try fh.seek(toOffset: moovOffset)
        } else {
            try fh.seek(toOffset: moovOffset + 4)
            try fh.write(contentsOf: Data("free".utf8))
            try fh.seek(toOffset: fileSize)
        }
        try fh.write(contentsOf: newMoov)
        try fh.synchronize()
    }

    /// Copies the samples of the given data tracks that fall in each piece of the original
    /// (start and length in seconds), one piece after another, into `out`.
    /// Returns how many samples were copied per track.
    @discardableResult
    static func embed(from source: String, ordinals: [Int], pieces: [(start: Double, length: Double)], into out: String) throws -> [Int] {
        let tracks = try readTracks(path: source, ordinals: ordinals)
        var built: [(TrackTemplate, [NewSample])] = []
        var counts: [Int] = []
        for (t, refs) in tracks {
            let ts = Double(max(1, t.timescale))
            var chosen: [SampleRef] = []
            var pieceOf: [Int] = []
            for (pi, p) in pieces.enumerated() {
                let lo = p.start * ts - 0.5, hi = (p.start + p.length) * ts - 0.5
                for r in refs where Double(r.dts) >= lo && Double(r.dts) < hi { chosen.append(r); pieceOf.append(pi) }
            }
            let bytes = try readSamples(path: source, chosen)
            var samples: [NewSample] = []
            for (i, r) in chosen.enumerated() {
                // Durations stay as recorded; the last sample of a piece ends where the piece ends.
                var dur = r.duration
                if i + 1 == chosen.count || pieceOf[i + 1] != pieceOf[i] {
                    let p = pieces[pieceOf[i]]
                    let end = (p.start + p.length) * ts
                    let left = end - Double(r.dts)
                    if left > 0 && left < Double(r.duration) * 4 { dur = UInt32(max(1, left.rounded())) }
                }
                samples.append(NewSample(data: bytes[i], duration: dur))
            }
            built.append((t, samples))
            counts.append(samples.count)
        }
        try appendTracks(to: out, built)
        return counts
    }
}
