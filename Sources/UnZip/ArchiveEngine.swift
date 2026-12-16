import Foundation
import CArchive

// MARK: - Errors

enum ArchiveError: LocalizedError {
    case needsPassword
    case wrongPassword
    case cancelled
    case readOnlyFormat(String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .needsPassword: return "This archive is encrypted. Enter the password."
        case .wrongPassword: return "Checksum error in the encrypted file. Corrupt file or wrong password."
        case .cancelled: return "The operation was cancelled."
        case .readOnlyFormat(let f): return "UnZip can add files only to ZIP, 7Z, ISO and TAR archives. \(f) archives are read-only; use Tools ▸ Convert archives first."
        case .message(let m): return m
        }
    }

    static func from(_ a: OpaquePointer?, _ fallback: String) -> ArchiveError {
        let text = a.flatMap { archive_error_string($0) }.map { String(cString: $0) } ?? fallback
        let lower = text.lowercased()
        if lower.contains("passphrase") && (lower.contains("required") || lower.contains("no ")) { return .needsPassword }
        if lower.contains("passphrase") || lower.contains("password") || lower.contains("decrypt") { return .wrongPassword }
        return .message(text)
    }
}

// MARK: - Formats

enum ArchiveFormat: String, CaseIterable {
    case zip, sevenZip, iso, tar, tarGz, tarBz2, tarXz

    var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7Z"
        case .iso: return "ISO"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .tarBz2: return "TAR.BZ2"
        case .tarXz: return "TAR.XZ"
        }
    }

    var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .sevenZip: return "7z"
        case .iso: return "iso"
        case .tar: return "tar"
        case .tarGz: return "tar.gz"
        case .tarBz2: return "tar.bz2"
        case .tarXz: return "tar.xz"
        }
    }

    var supportsPassword: Bool { self == .zip }
    var supportsLevels: Bool { self != .tar && self != .iso }

    static func detect(_ url: URL) -> ArchiveFormat? {
        let n = url.lastPathComponent.lowercased()
        if n.hasSuffix(".zip") { return .zip }
        if n.hasSuffix(".7z") { return .sevenZip }
        if n.hasSuffix(".iso") { return .iso }
        if n.hasSuffix(".tar.gz") || n.hasSuffix(".tgz") { return .tarGz }
        if n.hasSuffix(".tar.bz2") || n.hasSuffix(".tbz2") || n.hasSuffix(".tbz") { return .tarBz2 }
        if n.hasSuffix(".tar.xz") || n.hasSuffix(".txz") { return .tarXz }
        if n.hasSuffix(".tar") { return .tar }
        return nil
    }

    /// Replace any known archive extension of `name` with this format's extension.
    func archiveName(for base: String) -> String {
        "\(ArchiveFormat.stripArchiveExtension(base)).\(fileExtension)"
    }

    static func stripArchiveExtension(_ name: String) -> String {
        let lower = name.lowercased()
        for ext in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tgz", ".tbz2", ".tbz", ".txz", ".tzst", ".tlz", ".taz",
                    ".zip", ".zipx", ".7z", ".tar", ".rar", ".r00", ".r01", ".rev", ".gz", ".bz2", ".xz", ".lzma", ".zst", ".lz4",
                    ".cab", ".iso", ".udf", ".img", ".lzh", ".lha", ".arj", ".cpio", ".xar", ".pkg", ".jar", ".war", ".ear",
                    ".apk", ".ipa", ".epub", ".cbz", ".cbr", ".rpm", ".deb", ".uue", ".uu", ".xxe", ".001", ".z"] where lower.hasSuffix(ext) {
            return String(name.dropLast(ext.count))
        }
        return name
    }
}

enum CompressionLevel: Int, CaseIterable {
    case store = 0, fastest = 1, fast = 3, normal = 6, good = 7, best = 9
    var displayName: String {
        switch self {
        case .store: return "Store"
        case .fastest: return "Fastest"
        case .fast: return "Fast"
        case .normal: return "Normal"
        case .good: return "Good"
        case .best: return "Best"
        }
    }
}

/// Extensions UnZip tries to open as archives when double-clicked in a folder.
let readableArchiveExtensions: Set<String> = [
    "zip", "zipx", "rar", "r00", "r01", "rev", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "tzst", "tlz", "taz",
    "lzma", "z", "cab", "iso", "udf", "img", "lzh", "lha", "arj", "cpio", "xar", "pkg", "jar", "war", "ear", "apk", "ipa", "epub",
    "cbz", "cbr", "zst", "lz4", "rpm", "deb", "uue", "uu", "xxe", "001",
]

func looksLikeArchive(_ url: URL) -> Bool {
    readableArchiveExtensions.contains(url.pathExtension.lowercased())
}

// MARK: - Listing model

final class ArchiveEntry {
    let path: String          // normalized, no leading "./" or "/", no trailing "/"
    var rawPath: String?      // original path as reported by backend (used for UnRAR listfiles)
    let isDirectory: Bool
    let isSymlink: Bool
    var size: Int64
    var packed: Int64?
    var crc: UInt32?
    let modified: Date?
    let encrypted: Bool
    let implicit: Bool        // folder that only exists because of its children

    init(path: String, isDirectory: Bool, isSymlink: Bool = false, size: Int64, modified: Date?, encrypted: Bool, implicit: Bool = false) {
        self.path = path
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.size = size
        self.modified = modified
        self.encrypted = encrypted
        self.implicit = implicit
    }

    var name: String { (path as NSString).lastPathComponent }
    var parent: String { let p = (path as NSString).deletingLastPathComponent; return p }
}

struct ArchiveListing {
    let url: URL
    let formatName: String
    let filterNames: [String]
    let entries: [ArchiveEntry]           // includes implicit folders
    let byPath: [String: ArchiveEntry]
    let children: [String: [ArchiveEntry]] // parent path ("" = root) -> entries
    let comment: String?
    let archiveSize: Int64

    var files: [ArchiveEntry] { entries.filter { !$0.isDirectory } }
    var folders: [ArchiveEntry] { entries.filter { $0.isDirectory } }
    var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }
    var packedSize: Int64? {
        let f = files
        guard !f.isEmpty, f.allSatisfy({ $0.packed != nil }) else { return nil }
        return f.reduce(0) { $0 + ($1.packed ?? 0) }
    }
    var hasEncrypted: Bool { entries.contains { $0.encrypted } }
    var writableFormat: ArchiveFormat? { ArchiveFormat.detect(url) }
}

// MARK: - Path helpers

func normalizeArchivePath(_ raw: String) -> String? {
    var comps: [String] = []
    for c in raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true) {
        if c == "." { continue }
        if c == ".." { return nil }   // never allow escaping the destination
        comps.append(String(c))
    }
    return comps.isEmpty ? nil : comps.joined(separator: "/")
}

func entryPath(_ e: OpaquePointer) -> String? {
    if let p = archive_entry_pathname_utf8(e) { return String(cString: p) }
    if let p = archive_entry_pathname(e) { return String(cString: p) }
    return nil
}

func pathMatches(_ path: String, selection: [String]) -> Bool {
    for s in selection where s.isEmpty || path == s || path.hasPrefix(s + "/") { return true }
    return false
}

// MARK: - Progress / cancellation

final class OperationProgress {
    private let lock = NSLock()
    private var _cancelled = false
    private var _paused = false
    var onUpdate: ((String, Double) -> Void)?
    private var lastPush = Date.distantPast
    var total: Int64 = 0
    private(set) var done: Int64 = 0

    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    var paused: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _paused }
        set { lock.lock(); _paused = newValue; lock.unlock() }
    }
    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }

    func check() throws {
        while paused && !cancelled { Thread.sleep(forTimeInterval: 0.1) }
        if cancelled { throw ArchiveError.cancelled }
    }

    func advance(_ bytes: Int64, file: String, force: Bool = false) {
        done += bytes
        let now = Date()
        if force || now.timeIntervalSince(lastPush) > 0.05 {
            lastPush = now
            let fraction = total > 0 ? min(1, Double(done) / Double(total)) : 0
            onUpdate?(file, fraction)
        }
    }
}

// MARK: - Reader

final class ArchiveReader {
    let a: OpaquePointer
    let rawSingleFile: Bool
    let url: URL

    init(url: URL, password: String?, forceStreamableZip: Bool = false) throws {
        self.url = url
        guard let a = archive_read_new() else { throw ArchiveError.message("Not enough memory") }
        self.a = a
        archive_read_support_filter_all(a)
        if forceStreamableZip {
            archive_read_support_format_zip_streamable(a)
        } else {
            archive_read_support_format_all(a)
        }
        // Plain .gz/.bz2/.xz files (not tarballs) hold one compressed stream.
        let n = url.lastPathComponent.lowercased()
        let compressedOnly = !forceStreamableZip && [".gz", ".bz2", ".xz", ".lzma", ".z", ".zst", ".lz4"].contains { n.hasSuffix($0) }
            && ArchiveFormat.detect(url) == nil
        rawSingleFile = compressedOnly
        if compressedOnly { archive_read_support_format_raw(a) }
        if let p = password, !p.isEmpty { archive_read_add_passphrase(a, p) }
        if archive_read_open_filename(a, url.path, 1 << 16) != ARCHIVE_OK {
            let err = ArchiveError.from(a, "Cannot open \(url.lastPathComponent)")
            archive_read_free(a)
            if case .message = err { throw ArchiveError.message("The archive is either in unknown format or damaged (\(err.localizedDescription))") }
            throw err
        }
    }

    deinit { archive_read_free(a) }

    /// Next header, with its normalized path. Returns nil at EOF.
    /// If `onRecoverableError` is provided, `ARCHIVE_FAILED` headers are reported and skipped instead of aborting.
    func next(onRecoverableError: ((String) -> Void)? = nil) throws -> (OpaquePointer, String)? {
        while true {
            var e: OpaquePointer?
            let r = archive_read_next_header(a, &e)
            if r == ARCHIVE_EOF { return nil }
            if r == ARCHIVE_FAILED, let onRecoverableError {
                onRecoverableError(ArchiveError.from(a, "Damaged archive entry").localizedDescription)
                archive_read_data_skip(a)
                continue
            }
            if r < ARCHIVE_WARN { throw ArchiveError.from(a, "Damaged archive header") }
            guard let entry = e else { return nil }
            var raw = entryPath(entry) ?? ""
            if rawSingleFile && (raw == "data" || raw.isEmpty) {
                raw = ArchiveFormat.stripArchiveExtension(url.lastPathComponent)
                archive_entry_set_pathname_utf8(entry, raw)
            }
            guard let path = normalizeArchivePath(raw) else {
                archive_read_data_skip(a)
                continue   // unsafe or empty path: ignore
            }
            return (entry, path)
        }
    }

    var formatName: String {
        archive_format_name(a).map { String(cString: $0) } ?? "Unknown"
    }

    var filterNames: [String] {
        (0..<archive_filter_count(a)).compactMap { i in
            archive_filter_name(a, i).map { String(cString: $0) }
        }.filter { $0 != "none" }
    }
}

// MARK: - Engine

enum UpdateMode: Int { case replace = 0, update, freshen }
enum OverwriteMode: Int { case ask = 0, overwrite, skip, rename }
enum OverwriteDecision { case replace, replaceAll, skip, skipAll, rename, cancel }

struct ExtractOptions {
    var destination: URL
    var selection: [String]? = nil   // archive paths; nil = everything
    var stripPrefix: String = ""     // archive folder to drop from paths
    var update: UpdateMode = .replace
    var overwrite: OverwriteMode = .ask
    var keepBroken: Bool = false
    var password: String? = nil
}

struct ExtractSummary {
    var files = 0
    var folders = 0
    var skipped = 0
    var errors: [String] = []
    var written: [URL] = []
}

enum RepairTreatAs: Int { case auto = 0, rar, zip }

struct RepairResult {
    let outputURL: URL
    let recoveredFiles: Int
    let errors: [String]
    let usedNativeRAR: Bool
}

struct CreateOptions {
    var format: ArchiveFormat = .zip
    var level: CompressionLevel = .normal
    var password: String? = nil
    var excludeMacJunk = true
}

enum ArchiveEngine {

    // MARK: list

    static func list(_ url: URL, password: String? = nil, progress: OperationProgress? = nil) throws -> ArchiveListing {
        if UnrarBackend.handles(url) { return try UnrarBackend.list(url, password: password, progress: progress) }
        let reader = try ArchiveReader(url: url, password: password)
        var byPath: [String: ArchiveEntry] = [:]
        var order: [ArchiveEntry] = []
        while let (e, path) = try reader.next() {
            try progress?.check()
            let type = archive_entry_filetype(e) & mode_t(UNZIP_AE_IFMT)
            let isDir = type == mode_t(UNZIP_AE_IFDIR) || (entryPath(e)?.hasSuffix("/") ?? false)
            let size = archive_entry_size_is_set(e) != 0 ? archive_entry_size(e) : 0
            let mtime = archive_entry_mtime_is_set(e) != 0 ? Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(e))) : nil
            let entry = ArchiveEntry(path: path, isDirectory: isDir, isSymlink: type == mode_t(UNZIP_AE_IFLNK),
                                     size: isDir ? 0 : size, modified: mtime, encrypted: archive_entry_is_encrypted(e) != 0)
            if byPath[path] == nil { order.append(entry) } else if let i = order.firstIndex(where: { $0.path == path }) { order[i] = entry }
            byPath[path] = entry
            archive_read_data_skip(reader.a)
        }
        // Raw single-stream files report no size until decompressed.
        if reader.rawSingleFile, let only = order.first, only.size == 0 {
            only.size = (try? measureRawSize(url)) ?? 0
        }
        // Synthesize parent folders.
        for entry in order {
            var p = entry.parent
            while !p.isEmpty && p != "." {
                if byPath[p] == nil {
                    let f = ArchiveEntry(path: p, isDirectory: true, size: 0, modified: nil, encrypted: false, implicit: true)
                    byPath[p] = f
                    order.append(f)
                }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        // ZIP: packed sizes and CRC32 straight from the central directory.
        var comment: String?
        if reader.formatName.uppercased().contains("ZIP"), let zip = ZipCentralDirectory.read(url) {
            comment = zip.comment
            for (path, info) in zip.entries {
                if let e = byPath[path] { e.packed = info.packed; e.crc = info.crc }
            }
        }
        var children: [String: [ArchiveEntry]] = [:]
        for e in order {
            let parent = e.parent == "." ? "" : e.parent
            children[parent, default: []].append(e)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
        return ArchiveListing(url: url, formatName: reader.formatName, filterNames: reader.filterNames,
                              entries: order, byPath: byPath, children: children, comment: comment, archiveSize: size)
    }

    private static func measureRawSize(_ url: URL) throws -> Int64 {
        let r = try ArchiveReader(url: url, password: nil)
        guard try r.next() != nil else { return 0 }
        var total: Int64 = 0
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let n = archive_read_data(r.a, &buf, buf.count)
            if n <= 0 { break }
            total += Int64(n)
        }
        return total
    }

    // MARK: extract

    static func extract(_ url: URL, options: ExtractOptions, totalBytes: Int64, progress: OperationProgress,
                        forceStreamableZip: Bool = false,
                        ask: @escaping (URL, ArchiveEntryInfo) -> OverwriteDecision) throws -> ExtractSummary {
        if !forceStreamableZip && UnrarBackend.handles(url) {
            return try UnrarBackend.extract(url, options: options, listing: nil, progress: progress, ask: ask)
        }
        let reader = try ArchiveReader(url: url, password: options.password, forceStreamableZip: forceStreamableZip)
        guard let disk = archive_write_disk_new() else { throw ArchiveError.message("Not enough memory") }
        defer { archive_write_free(disk) }
        archive_write_disk_set_options(disk, ARCHIVE_EXTRACT_TIME | ARCHIVE_EXTRACT_PERM | ARCHIVE_EXTRACT_UNLINK
                                       | ARCHIVE_EXTRACT_SECURE_SYMLINKS | ARCHIVE_EXTRACT_SECURE_NODOTDOT)
        archive_write_disk_set_standard_lookup(disk)

        let fm = FileManager.default
        var options = options
        try fm.createDirectory(at: options.destination, withIntermediateDirectories: true)
        // Secure-symlink checks reject paths through symlinks such as /tmp or /var.
        options.destination = realURL(options.destination)
        var summary = ExtractSummary()
        var overwrite = options.overwrite
        progress.total = max(totalBytes, 1)
        let strip = options.stripPrefix.isEmpty ? "" : options.stripPrefix + "/"
        var buf = [UInt8](repeating: 0, count: 1 << 16)

        do {
            while true {
                try progress.check()
                guard let (e, path) = try reader.next(onRecoverableError: { summary.errors.append($0) }) else { break }
                if let sel = options.selection, !pathMatches(path, selection: sel) {
                    archive_read_data_skip(reader.a); continue
                }
                var rel = path
                if !strip.isEmpty {
                    guard path.hasPrefix(strip) else { archive_read_data_skip(reader.a); continue }
                    rel = String(path.dropFirst(strip.count))
                }
                var target = options.destination.appendingPathComponent(rel)
                let type = archive_entry_filetype(e) & mode_t(UNZIP_AE_IFMT)
                let isDir = type == mode_t(UNZIP_AE_IFDIR) || (entryPath(e)?.hasSuffix("/") ?? false)

                if isDir {
                    try? fm.createDirectory(at: target, withIntermediateDirectories: true)
                    summary.folders += 1
                    archive_read_data_skip(reader.a)
                    continue
                }

                let archivedDate = archive_entry_mtime_is_set(e) != 0 ? Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(e))) : nil
                let exists = fm.fileExists(atPath: target.path) || (try? fm.destinationOfSymbolicLink(atPath: target.path)) != nil
                let existingDate = (try? fm.attributesOfItem(atPath: target.path)[.modificationDate]) as? Date

                // Update mode (WinRAR "Extract and update" / "Freshen existing files only").
                if options.update == .freshen && !exists { summary.skipped += 1; archive_read_data_skip(reader.a); continue }
                if options.update != .replace && exists, let a = archivedDate, let d = existingDate, a <= d {
                    summary.skipped += 1; archive_read_data_skip(reader.a); continue
                }

                if exists {
                    var decision: OverwriteDecision
                    switch overwrite {
                    case .overwrite: decision = .replace
                    case .skip: decision = .skip
                    case .rename: decision = .rename
                    case .ask:
                        let info = ArchiveEntryInfo(path: path, size: archive_entry_size(e), modified: archivedDate)
                        decision = ask(target, info)
                    }
                    switch decision {
                    case .cancel: throw ArchiveError.cancelled
                    case .skip, .skipAll:
                        if decision == .skipAll { overwrite = .skip }
                        summary.skipped += 1; archive_read_data_skip(reader.a); continue
                    case .replaceAll: overwrite = .overwrite
                    case .rename: target = uniqueURL(for: target)
                    case .replace: break
                    }
                }

                try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                archive_entry_set_pathname_utf8(e, target.path)
                if let hl = archive_entry_hardlink_utf8(e) ?? archive_entry_hardlink(e) {
                    let link = String(cString: hl)
                    if let norm = normalizeArchivePath(link), strip.isEmpty || norm.hasPrefix(strip) {
                        let relLink = strip.isEmpty ? norm : String(norm.dropFirst(strip.count))
                        archive_entry_set_hardlink_utf8(e, options.destination.appendingPathComponent(relLink).path)
                    } else {
                        summary.errors.append("\(path): hard link target is outside the selection"); archive_read_data_skip(reader.a); continue
                    }
                }

                if archive_write_header(disk, e) < ARCHIVE_WARN {
                    summary.errors.append("Cannot create \(target.path): \(String(cString: archive_error_string(disk)))")
                    archive_read_data_skip(reader.a)
                    continue
                }
                var failed: ArchiveError?
                while true {
                    try progress.check()
                    let n = archive_read_data(reader.a, &buf, buf.count)
                    if n == 0 { break }
                    if n < 0 { failed = ArchiveError.from(reader.a, "Checksum error in \(path). The file is corrupt"); break }
                    if archive_write_data(disk, buf, n) < 0 {
                        failed = .message("Write error in the file \(target.path)"); break
                    }
                    progress.advance(Int64(n), file: path)
                }
                archive_write_finish_entry(disk)
                if let f = failed {
                    if case .needsPassword = f { try? fm.removeItem(at: target); throw f }
                    if case .wrongPassword = f, summary.files == 0, !options.keepBroken { try? fm.removeItem(at: target); throw f }
                    if !options.keepBroken { try? fm.removeItem(at: target) }
                    summary.errors.append("\(path): \(f.localizedDescription)")
                } else {
                    summary.files += 1
                    summary.written.append(target)
                }
                progress.advance(0, file: path, force: true)
            }
        } catch let err as ArchiveError {
            switch err {
            case .cancelled, .needsPassword: throw err
            case .wrongPassword where summary.files == 0 && summary.errors.isEmpty: throw err
            default:
                if summary.files > 0 || !summary.errors.isEmpty {
                    let msg = err.localizedDescription
                    if summary.errors.last?.contains(msg) != true { summary.errors.append(msg) }
                } else {
                    throw err
                }
            }
        }
        if !summary.errors.isEmpty && UnrarBackend.isRAR(url) {
            summary.errors.append("This RAR archive needs the UnRAR helper (UnZip.app/Contents/Helpers/unrar). Rebuild with ./build.sh.")
        }
        return summary
    }

    // MARK: test

    static func test(_ url: URL, password: String?, totalBytes: Int64, progress: OperationProgress) throws -> (files: Int, errors: [String]) {
        if UnrarBackend.handles(url) { return try UnrarBackend.test(url, password: password, progress: progress) }
        let reader = try ArchiveReader(url: url, password: password)
        progress.total = max(totalBytes, 1)
        var files = 0
        var errors: [String] = []
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        while let (e, path) = try reader.next() {
            try progress.check()
            if archive_entry_filetype(e) & mode_t(UNZIP_AE_IFMT) == mode_t(UNZIP_AE_IFDIR) { continue }
            var ok = true
            while true {
                try progress.check()
                let n = archive_read_data(reader.a, &buf, buf.count)
                if n == 0 { break }
                if n < 0 {
                    let err = ArchiveError.from(reader.a, "Checksum error in \(path). The file is corrupt")
                    if case .needsPassword = err { throw err }
                    errors.append("\(path): \(err.localizedDescription)")
                    ok = false
                    break
                }
                progress.advance(Int64(n), file: path)
            }
            if ok { files += 1 }
        }
        return (files, errors)
    }

    // MARK: create / update

    struct SourceItem {
        let url: URL
        let archivePath: String
        let isDirectory: Bool
        let size: Int64
        let modified: Date?
    }

    /// Expand selected files/folders into archive items placed under `prefix`.
    static func collect(_ urls: [URL], prefix: String, excludeMacJunk: Bool) -> [SourceItem] {
        let fm = FileManager.default
        var out: [SourceItem] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        func add(_ u: URL, _ path: String) {
            let v = try? u.resourceValues(forKeys: Set(keys))
            let isDir = (v?.isDirectory ?? false) && !(v?.isSymbolicLink ?? false)
            out.append(SourceItem(url: u, archivePath: path, isDirectory: isDir,
                                  size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate))
        }
        let base = prefix.isEmpty ? "" : prefix + "/"
        for root in urls {
            let rootName = root.lastPathComponent
            if excludeMacJunk && isMacJunk(rootName) { continue }
            add(root, base + rootName)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue,
                  (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else { continue }
            let rootPath = realURL(root).path
            for case let u as URL in en {
                if excludeMacJunk && isMacJunk(u.lastPathComponent) {
                    // skipDescendants() applies to the last *directory* returned, so only call it for one.
                    if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { en.skipDescendants() }
                    continue
                }
                let full = realURL(u.deletingLastPathComponent()).appendingPathComponent(u.lastPathComponent).path
                guard full.hasPrefix(rootPath + "/") else { continue }
                add(u, base + rootName + "/" + String(full.dropFirst(rootPath.count + 1)))
            }
        }
        return out
    }

    static func isMacJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name == "__MACOSX" || name.hasPrefix("._") || name == ".Spotlight-V100" || name == ".Trashes" || name == ".fseventsd"
    }

    private static func makeWriter(_ url: URL, _ opt: CreateOptions) throws -> OpaquePointer {
        guard let w = archive_write_new() else { throw ArchiveError.message("Not enough memory") }
        var options: [String] = []
        switch opt.format {
        case .zip:
            archive_write_set_format_zip(w)
            if opt.level == .store { options.append("zip:compression=store") }
            else { options.append("zip:compression=deflate"); options.append("zip:compression-level=\(opt.level.rawValue)") }
            if let p = opt.password, !p.isEmpty {
                options.append("zip:encryption=aes256")
                archive_write_set_passphrase(w, p)
            }
        case .sevenZip:
            archive_write_set_format_7zip(w)
            if opt.level == .store { options.append("7zip:compression=store") }
            else { options.append("7zip:compression=lzma2"); options.append("7zip:compression-level=\(opt.level.rawValue)") }
        case .iso:
            archive_write_set_format_iso9660(w)
            options.append("iso9660:rockridge")
            options.append("iso9660:joliet")
        case .tar:
            archive_write_set_format_pax_restricted(w); archive_write_add_filter_none(w)
        case .tarGz:
            archive_write_set_format_pax_restricted(w); archive_write_add_filter_gzip(w)
            options.append("gzip:compression-level=\(max(1, opt.level.rawValue))")
        case .tarBz2:
            archive_write_set_format_pax_restricted(w); archive_write_add_filter_bzip2(w)
            options.append("bzip2:compression-level=\(max(1, opt.level.rawValue))")
        case .tarXz:
            archive_write_set_format_pax_restricted(w); archive_write_add_filter_xz(w)
            options.append("xz:compression-level=\(opt.level.rawValue)")
        }
        for o in options where archive_write_set_options(w, o) < ARCHIVE_WARN {
            let msg = String(cString: archive_error_string(w))
            archive_write_free(w)
            throw ArchiveError.message("Cannot set option \(o): \(msg)")
        }
        if archive_write_open_filename(w, url.path) != ARCHIVE_OK {
            let msg = String(cString: archive_error_string(w))
            archive_write_free(w)
            throw ArchiveError.message("Cannot create \(url.path): \(msg)")
        }
        return w
    }

    private static func writeSource(_ w: OpaquePointer, _ item: SourceItem, progress: OperationProgress) throws {
        var st = stat()
        guard lstat(item.url.path, &st) == 0 else { throw ArchiveError.message("Cannot open \(item.url.path)") }
        guard let e = archive_entry_new() else { throw ArchiveError.message("Not enough memory") }
        defer { archive_entry_free(e) }
        archive_entry_copy_stat(e, &st)
        archive_entry_set_pathname_utf8(e, item.archivePath)
        let type = st.st_mode & S_IFMT
        if type == S_IFLNK, let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: item.url.path) {
            archive_entry_set_symlink_utf8(e, dest)
            archive_entry_set_size(e, 0)
        } else if type != S_IFREG {
            archive_entry_set_size(e, 0)
        }
        if archive_write_header(w, e) < ARCHIVE_WARN {
            throw ArchiveError.message("Cannot add \(item.archivePath): \(String(cString: archive_error_string(w)))")
        }
        if type == S_IFREG {
            guard let fh = FileHandle(forReadingAtPath: item.url.path) else { throw ArchiveError.message("Cannot open \(item.url.path)") }
            defer { try? fh.close() }
            while true {
                try progress.check()
                let data = fh.readData(ofLength: 1 << 16)
                if data.isEmpty { break }
                let n = data.withUnsafeBytes { archive_write_data(w, $0.baseAddress, data.count) }
                if n < 0 { throw ArchiveError.message("Write error: \(String(cString: archive_error_string(w)))") }
                progress.advance(Int64(data.count), file: item.archivePath)
            }
        }
        archive_write_finish_entry(w)
    }

    /// Create a brand new archive from files on disk.
    static func create(_ archive: URL, sources: [SourceItem], options: CreateOptions, progress: OperationProgress) throws {
        progress.total = max(1, sources.reduce(0) { $0 + $1.size })
        let tmp = archive.deletingLastPathComponent().appendingPathComponent(".\(archive.lastPathComponent).unzip-\(UUID().uuidString.prefix(8))")
        do {
            let w = try makeWriter(tmp, options)
            defer { archive_write_free(w) }
            for s in sources {
                try progress.check()
                try writeSource(w, s, progress: progress)
            }
            if archive_write_close(w) != ARCHIVE_OK {
                throw ArchiveError.message("Cannot finish \(archive.lastPathComponent): \(String(cString: archive_error_string(w)))")
            }
            try replace(archive, with: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    /// Rewrite an existing archive (copying entries through libarchive), optionally dropping,
    /// renaming, and adding entries. Used for add/update, delete, rename and convert.
    static func rewrite(source: URL, sourcePassword: String?, destination: URL, options: CreateOptions,
                        keep: (String) -> Bool = { _ in true },
                        rename: (String) -> String = { $0 },
                        add: [SourceItem] = [], addMode: UpdateMode = .replace,
                        progress: OperationProgress) throws {
        if UnrarBackend.handles(source) {
            // RAR can only be read by UnRAR: unpack to a temporary folder, then pack into the new format.
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("unzip-convert-\(UUID().uuidString.prefix(8))")
            defer { try? fm.removeItem(at: tmp) }
            _ = try UnrarBackend.extract(source, options: ExtractOptions(destination: tmp, overwrite: .overwrite, password: sourcePassword),
                                         listing: nil, progress: progress) { _, _ in .replace }
            let top = (try? fm.contentsOfDirectory(at: realURL(tmp), includingPropertiesForKeys: nil)) ?? []
            let items = collect(top, prefix: "", excludeMacJunk: false)
                .filter { keep($0.archivePath) }
                .map { SourceItem(url: $0.url, archivePath: rename($0.archivePath), isDirectory: $0.isDirectory, size: $0.size, modified: $0.modified) }
            try create(destination, sources: items + add, options: options, progress: progress)
            return
        }
        let listing = try list(source, password: sourcePassword, progress: progress)
        let existingDates = Dictionary(uniqueKeysWithValues: listing.entries.filter { !$0.implicit }.map { ($0.path, $0.modified) })

        // Decide which new items win over existing entries.
        var newItems: [SourceItem] = []
        var replaced = Set<String>()
        for item in add {
            let exists = existingDates.keys.contains(item.archivePath)
            if item.isDirectory {
                if !exists { newItems.append(item) }
                continue
            }
            switch addMode {
            case .replace:
                newItems.append(item); if exists { replaced.insert(item.archivePath) }
            case .update, .freshen:
                if exists {
                    let old = existingDates[item.archivePath] ?? nil
                    if let o = old, let n = item.modified, n <= o.addingTimeInterval(1) { continue }
                    newItems.append(item); replaced.insert(item.archivePath)
                } else if addMode == .update {
                    newItems.append(item)
                }
            }
        }

        progress.total = max(1, listing.totalSize + newItems.reduce(0) { $0 + $1.size })
        let tmp = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).unzip-\(UUID().uuidString.prefix(8))")
        do {
            let reader = try ArchiveReader(url: source, password: sourcePassword)
            let w = try makeWriter(tmp, options)
            defer { archive_write_free(w) }
            var buf = [UInt8](repeating: 0, count: 1 << 16)
            while let (e, path) = try reader.next() {
                try progress.check()
                if !keep(path) || replaced.contains(path) { archive_read_data_skip(reader.a); continue }
                archive_entry_set_pathname_utf8(e, rename(path))
                if let hl = archive_entry_hardlink_utf8(e), let n = normalizeArchivePath(String(cString: hl)) {
                    archive_entry_set_hardlink_utf8(e, rename(n))
                }
                if archive_write_header(w, e) < ARCHIVE_WARN {
                    throw ArchiveError.message("Cannot copy \(path): \(String(cString: archive_error_string(w)))")
                }
                while true {
                    try progress.check()
                    let n = archive_read_data(reader.a, &buf, buf.count)
                    if n == 0 { break }
                    if n < 0 { throw ArchiveError.from(reader.a, "Checksum error in \(path). The file is corrupt") }
                    if archive_write_data(w, buf, n) < 0 {
                        throw ArchiveError.message("Write error: \(String(cString: archive_error_string(w)))")
                    }
                    progress.advance(Int64(n), file: path)
                }
                archive_write_finish_entry(w)
            }
            for item in newItems {
                try progress.check()
                try writeSource(w, item, progress: progress)
            }
            if archive_write_close(w) != ARCHIVE_OK {
                throw ArchiveError.message("Cannot finish \(destination.lastPathComponent): \(String(cString: archive_error_string(w)))")
            }
            try replace(destination, with: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    /// Repair a damaged archive into `destinationFolder`.
    /// Uses RARLAB's `rar r` when installed for RAR archives, or salvages all recoverable entries
    /// (including streamable ZIP recovery when the central directory is damaged) and rebuilds a clean archive.
    static func repair(source: URL, destinationFolder: URL, treatAs: RepairTreatAs = .auto,
                       password: String?, keepBroken: Bool = false, progress: OperationProgress) throws -> RepairResult {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)

        let isRAR = treatAs == .rar || (treatAs == .auto && UnrarBackend.handles(source))
        if isRAR, let rarExe = findNativeRAR() {
            let outURL = uniqueURL(for: destinationFolder.appendingPathComponent("fixed.\(source.lastPathComponent)"))
            let (status, output) = try runNativeRARRepair(rarExe: rarExe, source: source, destinationFolder: destinationFolder,
                                                          outputURL: outURL, password: password, progress: progress)
            if fm.fileExists(atPath: outURL.path) {
                let count = (try? UnrarBackend.list(outURL, password: password, progress: progress).files.count) ?? 0
                let errs = status == 0 ? [] : [output.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }
                return RepairResult(outputURL: outURL, recoveredFiles: count, errors: errs, usedNativeRAR: true)
            }
        }

        let staging = fm.temporaryDirectory.appendingPathComponent("unzip-repair-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var summary: ExtractSummary
        if isRAR {
            summary = try UnrarBackend.extract(source,
                                               options: ExtractOptions(destination: staging, overwrite: .overwrite, keepBroken: keepBroken, password: password),
                                               listing: nil, progress: progress) { _, _ in .replace }
        } else {
            do {
                summary = try extract(source,
                                      options: ExtractOptions(destination: staging, overwrite: .overwrite, keepBroken: keepBroken, password: password),
                                      totalBytes: 0, progress: progress, forceStreamableZip: false) { _, _ in .replace }
            } catch let err as ArchiveError {
                if case .cancelled = err { throw err }
                if case .needsPassword = err { throw err }
                if case .wrongPassword = err { throw err }
                // Fallback to streamable ZIP reader when central directory is corrupt/truncated.
                if treatAs == .zip || source.pathExtension.lowercased() == "zip" {
                    summary = try extract(source,
                                          options: ExtractOptions(destination: staging, overwrite: .overwrite, keepBroken: keepBroken, password: password),
                                          totalBytes: 0, progress: progress, forceStreamableZip: true) { _, _ in .replace }
                } else {
                    throw err
                }
            }
        }

        let top = (try? fm.contentsOfDirectory(at: realURL(staging), includingPropertiesForKeys: nil)) ?? []
        let items = collect(top, prefix: "", excludeMacJunk: false)
        guard !items.isEmpty else {
            let detail = summary.errors.first ?? "No recoverable files were found in \(source.lastPathComponent)."
            throw ArchiveError.message(detail)
        }

        let targetFmt = isRAR ? .zip : (ArchiveFormat.detect(source) ?? .zip)
        let baseName = targetFmt.archiveName(for: source.lastPathComponent)
        let prefix = isRAR ? "rebuilt." : "fixed."
        let outURL = uniqueURL(for: destinationFolder.appendingPathComponent(prefix + baseName))
        let opts = CreateOptions(format: targetFmt, level: .normal, password: targetFmt.supportsPassword ? password : nil, excludeMacJunk: false)
        try create(outURL, sources: items, options: opts, progress: progress)
        return RepairResult(outputURL: outURL, recoveredFiles: summary.files, errors: summary.errors, usedNativeRAR: false)
    }

    private static func findNativeRAR() -> URL? {
        let candidates = [
            ProcessInfo.processInfo.environment["UNZIP_RAR"],
            "/opt/homebrew/bin/rar",
            "/usr/local/bin/rar",
        ].compactMap { $0 }.map { URL(fileURLWithPath: $0) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func runNativeRARRepair(rarExe: URL, source: URL, destinationFolder: URL, outputURL: URL,
                                           password: String?, progress: OperationProgress) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = rarExe
        let pw = (password?.isEmpty == false) ? "-p\(password!)" : "-p-"
        p.arguments = ["r", "-y", pw, "--", source.path, destinationFolder.path + "/"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        while p.isRunning {
            if progress.cancelled {
                p.terminate()
                for _ in 0..<6 where p.isRunning { Thread.sleep(forTimeInterval: 0.05) }
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                p.waitUntilExit()
                throw ArchiveError.cancelled
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        // `rar r` writes fixed.<name>; if it wrote a different fixed.* name, rename if needed.
        let defaultFixed = destinationFolder.appendingPathComponent("fixed.\(source.lastPathComponent)")
        if defaultFixed != outputURL && FileManager.default.fileExists(atPath: defaultFixed.path) {
            try? FileManager.default.moveItem(at: defaultFixed, to: outputURL)
        }
        return (p.terminationStatus, text)
    }

    private static func replace(_ dest: URL, with tmp: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: dest)
        }
    }
}

struct ArchiveEntryInfo {
    let path: String
    let size: Int64
    let modified: Date?
}

func uniqueURL(for url: URL) -> URL {
    let fm = FileManager.default
    guard fm.fileExists(atPath: url.path) else { return url }
    let dir = url.deletingLastPathComponent()
    let ext = url.pathExtension
    let base = url.deletingPathExtension().lastPathComponent
    var i = 1
    while true {
        let name = ext.isEmpty ? "\(base)(\(i))" : "\(base)(\(i)).\(ext)"
        let candidate = dir.appendingPathComponent(name)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        i += 1
    }
}

/// Canonical path via realpath(3) (Foundation's resolver strips /private, which libarchive then rejects).
func realURL(_ url: URL) -> URL {
    guard let p = realpath(url.path, nil) else { return url.standardizedFileURL }
    defer { free(p) }
    return URL(fileURLWithPath: String(cString: p))
}
