import Foundation

/// RAR support through RARLAB's UnRAR (bundled in UnZip.app/Contents/Helpers/unrar).
/// The system libarchive cannot read RAR 7 ("v6" method) data or RAR encryption, so every
/// RAR archive is listed, extracted and tested with UnRAR whenever it is available.
enum UnrarBackend {

    // MARK: Locating the tool

    static let executable: URL? = {
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["UNZIP_UNRAR"] { candidates.append(URL(fileURLWithPath: env)) }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/unrar"))
        // Development builds (.build/release/UnZip) next to the vendored source.
        let exeDir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        candidates.append(exeDir.appendingPathComponent("../../ThirdParty/unrar/unrar").standardizedFileURL)
        candidates += ["/opt/homebrew/bin/unrar", "/usr/local/bin/unrar"].map { URL(fileURLWithPath: $0) }
        return candidates.first { u in
            FileManager.default.isExecutableFile(atPath: u.path) && !isQuarantined(u)
        }
    }()

    /// A quarantined command-line tool blocks on a Gatekeeper check (it never prints anything).
    private static func isQuarantined(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }

    static var isAvailable: Bool { executable != nil }

    /// RAR signature check ("Rar!\x1a\x07"), independent of the file extension.
    static func isRAR(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 7) else { return false }
        return head.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07])
    }

    static func handles(_ url: URL) -> Bool { isAvailable && isRAR(url) }

    // MARK: Running UnRAR

    private struct RunResult { let status: Int32; let output: String }

    private static func passwordSwitch(_ password: String?) -> String {
        if let p = password, !p.isEmpty { return "-p\(p)" }
        return "-p-"    // never prompt: there is no terminal
    }

    /// Runs unrar, streaming its console output to `onOutput`. Honors pause/cancel.
    private static func run(_ args: [String], progress: OperationProgress?, onOutput: ((String) -> Void)? = nil) throws -> RunResult {
        guard let exe = executable else { throw ArchiveError.message("UnRAR is not available.") }
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice

        let lock = NSLock()
        var collected = Data()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            lock.lock(); collected.append(d); lock.unlock()
            if let s = String(data: d, encoding: .utf8) { onOutput?(s) }
        }
        try p.run()
        var stopped = false
        while p.isRunning {
            if let progress {
                if progress.cancelled {
                    if stopped { kill(p.processIdentifier, SIGCONT); stopped = false }
                    p.terminate()
                    for _ in 0..<6 where p.isRunning { Thread.sleep(forTimeInterval: 0.05) }
                    if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                    break
                }
                if progress.paused && !stopped { kill(p.processIdentifier, SIGSTOP); stopped = true }
                if !progress.paused && stopped { kill(p.processIdentifier, SIGCONT); stopped = false }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if stopped { kill(p.processIdentifier, SIGCONT) }
        p.waitUntilExit()
        out.fileHandleForReading.readabilityHandler = nil
        if progress?.cancelled == true { throw ArchiveError.cancelled }
        let rest = out.fileHandleForReading.readDataToEndOfFile()
        lock.lock(); collected.append(rest); lock.unlock()
        return RunResult(status: p.terminationStatus, output: String(decoding: collected, as: UTF8.self))
    }

    /// Maps UnRAR exit codes and messages to UnZip errors.
    private static func error(for r: RunResult, password: String?) -> ArchiveError? {
        let text = r.output.lowercased()
        let passwordIssue = r.status == 11 || text.contains("incorrect password") || text.contains("wrong password")
            || text.contains("password is incorrect") || text.contains("enter password")
        if passwordIssue { return (password?.isEmpty ?? true) ? .needsPassword : .wrongPassword }
        switch r.status {
        case 0, 1: return nil
        case 255: return .cancelled
        default:
            let lines = r.output.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("UNRAR ") && !$0.hasPrefix("Extracting") && !$0.hasPrefix("Testing") && !$0.contains("\u{8}") }
            let detail = lines.suffix(4).joined(separator: "\n")
            return .message(detail.isEmpty ? "UnRAR failed with exit code \(r.status)" : detail)
        }
    }

    // MARK: List

    static func list(_ url: URL, password: String?, progress: OperationProgress? = nil) throws -> ArchiveListing {
        let r = try run(["lt", "-idcdp", "-scul", passwordSwitch(password), "--", url.path], progress: progress)
        if let e = error(for: r, password: password) { throw e }

        var entries: [ArchiveEntry] = []
        var byPath: [String: ArchiveEntry] = [:]
        var fields: [String: String] = [:]
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.dateFormat = "yyyy-MM-dd HH:mm:ss"

        func flush() {
            defer { fields = [:] }
            guard let name = fields["Name"], let type = fields["Type"], type == "File" || type == "Directory",
                  let path = normalizeArchivePath(name), byPath[path] == nil else { return }
            let isDir = type == "Directory"
            let mtime = fields["mtime"].flatMap { dateFmt.date(from: String($0.prefix(19))) }
            let e = ArchiveEntry(path: path, isDirectory: isDir, size: Int64(fields["Size"] ?? "") ?? 0, modified: mtime,
                                 encrypted: (fields["Flags"] ?? "").contains("encrypted"))
            e.rawPath = name
            if !isDir {
                e.packed = Int64(fields["Packed size"] ?? "")
                e.crc = fields["CRC32"].flatMap { UInt32($0, radix: 16) }
            }
            entries.append(e)
            byPath[path] = e
        }

        var inEntries = false
        for line in r.output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let colon = trimmed.range(of: ": ") ?? (trimmed.hasSuffix(":") ? trimmed.range(of: ":", options: .backwards) : nil) else {
                if trimmed.isEmpty && inEntries { flush() }
                continue
            }
            let key = String(trimmed[..<colon.lowerBound])
            let value = String(trimmed[colon.upperBound...])
            if key == "Name" { flush(); inEntries = true }
            if inEntries { fields[key] = value }
        }
        flush()

        // Synthesize parent folders and the children index, like the libarchive path.
        for e in entries {
            var p = e.parent
            while !p.isEmpty && p != "." {
                if byPath[p] == nil {
                    let f = ArchiveEntry(path: p, isDirectory: true, size: 0, modified: nil, encrypted: false, implicit: true)
                    byPath[p] = f
                    entries.append(f)
                }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        var children: [String: [ArchiveEntry]] = [:]
        for e in entries { children[e.parent == "." ? "" : e.parent, default: []].append(e) }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
        let details = r.output.components(separatedBy: "\n").first { $0.hasPrefix("Details: ") }.map { String($0.dropFirst(9)) }
        let version = details?.trimmingCharacters(in: .whitespaces) ?? "RAR"
        return ArchiveListing(url: url, formatName: version, filterNames: [], entries: entries, byPath: byPath,
                              children: children, comment: nil, archiveSize: size)
    }

    // MARK: Progress parsing

    /// Turns UnRAR's console stream ("Extracting  name   \b\b\b\b 42%") into progress updates.
    private final class ProgressParser {
        private var buffer = ""
        private var currentFile = ""
        let progress: OperationProgress
        init(_ p: OperationProgress) { progress = p }

        func feed(_ s: String) {
            buffer += s
            // Percentages are written after backspaces; file names start a new line.
            let parts = buffer.components(separatedBy: CharacterSet(charactersIn: "\n\u{8}"))
            buffer = parts.last ?? ""
            for raw in parts.dropLast() {
                let t = raw.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("Extracting  ") || t.hasPrefix("Testing     ") {
                    let name = String(t.dropFirst(12)).trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { currentFile = name.replacingOccurrences(of: "  OK", with: "") }
                } else if t.hasSuffix("%"), let n = Int(t.dropLast().trimmingCharacters(in: .whitespaces)) {
                    progress.onUpdate?(currentFile, Double(n) / 100)
                }
            }
        }
    }

    // MARK: Extract

    /// Extracts with UnRAR into a hidden staging folder inside the destination (same volume),
    /// then moves files into place applying UnZip's update/overwrite rules and path stripping.
    static func extract(_ url: URL, options: ExtractOptions, listing: ArchiveListing?, progress: OperationProgress,
                        ask: @escaping (URL, ArchiveEntryInfo) -> OverwriteDecision) throws -> ExtractSummary {
        let fm = FileManager.default
        var options = options
        try fm.createDirectory(at: options.destination, withIntermediateDirectories: true)
        options.destination = realURL(options.destination)
        let listing = try listing ?? list(url, password: options.password, progress: progress)

        let strip = options.stripPrefix.isEmpty ? "" : options.stripPrefix + "/"
        let selected = listing.entries.filter { e in
            !e.implicit && (options.selection.map { pathMatches(e.path, selection: $0) } ?? true)
                && (strip.isEmpty || e.path.hasPrefix(strip))
        }
        func target(_ e: ArchiveEntry) -> URL {
            options.destination.appendingPathComponent(strip.isEmpty ? e.path : String(e.path.dropFirst(strip.count)))
        }

        // Decide per file before running UnRAR (it cannot ask through a GUI).
        var summary = ExtractSummary()
        var plan: [(ArchiveEntry, URL)] = []
        var overwrite = options.overwrite
        for e in selected where !e.isDirectory {
            var t = target(e)
            let exists = fm.fileExists(atPath: t.path)
            if options.update == .freshen && !exists { summary.skipped += 1; continue }
            if options.update != .replace && exists,
               let existing = (try? fm.attributesOfItem(atPath: t.path)[.modificationDate]) as? Date,
               let archived = e.modified, archived <= existing {
                summary.skipped += 1; continue
            }
            if exists {
                var decision: OverwriteDecision
                switch overwrite {
                case .overwrite: decision = .replace
                case .skip: decision = .skip
                case .rename: decision = .rename
                case .ask: decision = ask(t, ArchiveEntryInfo(path: e.path, size: e.size, modified: e.modified))
                }
                switch decision {
                case .cancel: throw ArchiveError.cancelled
                case .skip: summary.skipped += 1; continue
                case .skipAll: overwrite = .skip; summary.skipped += 1; continue
                case .replaceAll: overwrite = .overwrite
                case .rename: t = uniqueURL(for: t)
                case .replace: break
                }
            }
            plan.append((e, t))
        }
        let dirs = selected.filter { $0.isDirectory }
        for d in dirs { try? fm.createDirectory(at: target(d), withIntermediateDirectories: true) }
        summary.folders = dirs.count
        if plan.isEmpty { return summary }

        let staging = options.destination.appendingPathComponent(".unzip-staging-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var args = ["x", "-idcd", "-y", "-o+", "-scul", passwordSwitch(options.password)]
        if options.keepBroken { args.append("-kb") }
        args += ["--", url.path]
        let allFiles = listing.entries.filter { !$0.isDirectory && !$0.implicit }.count
        if plan.count != allFiles {
            let lf = staging.appendingPathComponent(".unzip-list.txt")
            try plan.map { $0.0.rawPath ?? $0.0.path }.joined(separator: "\n").write(to: lf, atomically: true, encoding: .utf8)
            args.append("@" + lf.path)
        }
        args.append(staging.path + "/")

        let parser = ProgressParser(progress)
        let r = try run(args, progress: progress) { parser.feed($0) }
        if let e = error(for: r, password: options.password) {
            if case .message(let m) = e { summary.errors.append(m) } else { throw e }
        }

        for (e, t) in plan {
            try progress.check()
            let staged = staging.appendingPathComponent(e.path)
            guard fm.fileExists(atPath: staged.path) else { continue }
            do {
                try fm.createDirectory(at: t.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: t.path) { try fm.removeItem(at: t) }
                try fm.moveItem(at: staged, to: t)
                summary.files += 1
                summary.written.append(t)
            } catch {
                summary.errors.append("Cannot create \(t.path): \(error.localizedDescription)")
            }
        }
        progress.onUpdate?("", 1)
        return summary
    }

    // MARK: Test

    static func test(_ url: URL, password: String?, progress: OperationProgress) throws -> (files: Int, errors: [String]) {
        let parser = ProgressParser(progress)
        let r = try run(["t", "-idcd", "-scul", passwordSwitch(password), "--", url.path], progress: progress) { parser.feed($0) }
        if let e = error(for: r, password: password) {
            if case .message(let m) = e { return (0, [m]) }
            throw e
        }
        let ok = r.output.components(separatedBy: "\n").filter { $0.hasPrefix("Testing ") && $0.contains("OK") }.count
        return (ok, [])
    }
}
