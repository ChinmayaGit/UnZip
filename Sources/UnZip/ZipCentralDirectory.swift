import Foundation

/// Reads a ZIP central directory for the columns libarchive does not expose:
/// packed size, CRC32 and the archive comment.
enum ZipCentralDirectory {
    struct Info { let packed: Int64; let crc: UInt32 }
    struct Result { let entries: [String: Info]; let comment: String? }

    static func read(_ url: URL) -> Result? {
        guard url.pathExtension.lowercased() != "", let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard let fileSize = try? fh.seekToEnd(), fileSize >= 22 else { return nil }
        let tailLen = min(fileSize, 65_557)
        try? fh.seek(toOffset: fileSize - tailLen)
        guard let tail = try? fh.read(upToCount: Int(tailLen)), tail.count >= 22 else { return nil }
        let t = [UInt8](tail)

        // End of central directory record.
        var eocd = -1
        var i = t.count - 22
        while i >= 0 {
            if t[i] == 0x50, t[i + 1] == 0x4b, t[i + 2] == 0x05, t[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return nil }
        var count = Int64(u16(t, eocd + 10))
        var cdSize = Int64(u32(t, eocd + 12))
        var cdOffset = Int64(u32(t, eocd + 16))
        let commentLen = Int(u16(t, eocd + 20))
        var comment: String?
        if commentLen > 0, eocd + 22 + commentLen <= t.count {
            let bytes = Data(t[(eocd + 22)..<(eocd + 22 + commentLen)])
            comment = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1)
        }

        // ZIP64 locator sits right before the EOCD.
        if eocd >= 20, u32(t, eocd - 20) == 0x07064b50 {
            let z64Offset = u64(t, eocd - 20 + 8)
            try? fh.seek(toOffset: z64Offset)
            if let rec = try? fh.read(upToCount: 56), rec.count == 56 {
                let r = [UInt8](rec)
                if u32(r, 0) == 0x06064b50 {
                    count = Int64(u64(r, 32))
                    cdSize = Int64(u64(r, 40))
                    cdOffset = Int64(u64(r, 48))
                }
            }
        }
        guard cdOffset >= 0, cdSize > 0, cdOffset + cdSize <= Int64(fileSize), cdSize < 512 * 1024 * 1024 else {
            return Result(entries: [:], comment: comment)
        }
        try? fh.seek(toOffset: UInt64(cdOffset))
        guard let cdData = try? fh.read(upToCount: Int(cdSize)) else { return nil }
        let cd = [UInt8](cdData)

        var entries: [String: Info] = [:]
        var p = 0
        var n: Int64 = 0
        while p + 46 <= cd.count, n < count, u32(cd, p) == 0x02014b50 {
            let flags = u16(cd, p + 8)
            let crc = u32(cd, p + 16)
            var csize = Int64(u32(cd, p + 20))
            let usize32 = u32(cd, p + 24)
            let nameLen = Int(u16(cd, p + 28))
            let extraLen = Int(u16(cd, p + 30))
            let cmtLen = Int(u16(cd, p + 32))
            guard p + 46 + nameLen + extraLen <= cd.count else { break }
            let nameBytes = Data(cd[(p + 46)..<(p + 46 + nameLen)])
            let name: String?
            if flags & 0x800 != 0 { name = String(data: nameBytes, encoding: .utf8) }
            else { name = String(data: nameBytes, encoding: .utf8) ?? String(data: nameBytes, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))) }

            if csize == 0xFFFF_FFFF {
                // ZIP64 extended info: uncompressed size first (if masked), then compressed size.
                var e = p + 46 + nameLen
                let end = e + extraLen
                while e + 4 <= end {
                    let id = u16(cd, e), len = Int(u16(cd, e + 2))
                    if id == 0x0001 {
                        var q = e + 4
                        if usize32 == 0xFFFF_FFFF { q += 8 }
                        if q + 8 <= e + 4 + len { csize = Int64(u64(cd, q)) }
                        break
                    }
                    e += 4 + len
                }
            }
            if let name, let path = normalizeArchivePath(name) {
                entries[path] = Info(packed: csize, crc: crc)
            }
            p += 46 + nameLen + extraLen + cmtLen
            n += 1
        }
        return Result(entries: entries, comment: comment)
    }

    private static func u16(_ b: [UInt8], _ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }
    private static func u64(_ b: [UInt8], _ o: Int) -> UInt64 { UInt64(u32(b, o)) | UInt64(u32(b, o + 4)) << 32 }
}
