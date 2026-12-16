import Foundation

/// `UnZip --selftest [archive...]` exercises the archive engine without UI.
enum SelfTest {
    static func run(_ extra: [String]) -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("unzip-selftest-\(UUID().uuidString.prefix(6))")
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src/Project")
        try? fm.createDirectory(at: src.appendingPathComponent("sub/deeper"), withIntermediateDirectories: true)
        try? "hello world\n".write(to: src.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? String(repeating: "lorem ipsum ", count: 20000).write(to: src.appendingPathComponent("sub/big.txt"), atomically: true, encoding: .utf8)
        try? "ünïcødé".write(to: src.appendingPathComponent("sub/deeper/naïve file.txt"), atomically: true, encoding: .utf8)
        try? "junk".write(to: src.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)

        for fmt in ArchiveFormat.allCases {
            let arc = root.appendingPathComponent("t.\(fmt.fileExtension)")
            do {
                let items = ArchiveEngine.collect([src], prefix: "", excludeMacJunk: true)
                try ArchiveEngine.create(arc, sources: items, options: CreateOptions(format: fmt, level: .best), progress: OperationProgress())
                var l = try ArchiveEngine.list(arc)
                check(l.files.count == 3 && l.byPath["Project/.DS_Store"] == nil, "\(fmt.displayName) create+list (\(l.files.count) files, \(l.formatName))")
                check(l.byPath["Project/sub/deeper/naïve file.txt"] != nil, "\(fmt.displayName) unicode names")
                if fmt == .zip { check(l.byPath["Project/a.txt"]?.crc == 0xAF083B2D && l.packedSize != nil, "ZIP CRC32/packed columns") }
                let t = try ArchiveEngine.test(arc, password: nil, totalBytes: l.totalSize, progress: OperationProgress())
                check(t.errors.isEmpty && t.files == 3, "\(fmt.displayName) test")
                let out = root.appendingPathComponent("out-\(fmt.rawValue)")
                let s = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: out, selection: ["Project/sub"], stripPrefix: "Project"),
                                                  totalBytes: 0, progress: OperationProgress()) { _, _ in .replace }
                let big = try? String(contentsOf: out.appendingPathComponent("sub/big.txt"))
                check(s.files == 2 && big?.count == 240000 && !fm.fileExists(atPath: out.appendingPathComponent("a.txt").path), "\(fmt.displayName) selective extract + strip prefix")
                // overwrite: skip mode keeps existing
                try "changed".write(to: out.appendingPathComponent("sub/big.txt"), atomically: true, encoding: .utf8)
                let s2 = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: out, selection: ["Project/sub"], stripPrefix: "Project", overwrite: .skip),
                                                   totalBytes: 0, progress: OperationProgress()) { _, _ in .replace }
                check(s2.skipped == 2 && (try? String(contentsOf: out.appendingPathComponent("sub/big.txt"))) == "changed", "\(fmt.displayName) skip existing")
                let s3 = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: out, selection: ["Project/a.txt"], stripPrefix: "Project", overwrite: .rename),
                                                   totalBytes: 0, progress: OperationProgress()) { _, _ in .replace }
                _ = s3
                let s4 = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: out, selection: ["Project/a.txt"], stripPrefix: "Project", overwrite: .rename),
                                                   totalBytes: 0, progress: OperationProgress()) { _, _ in .replace }
                check(s4.written.first?.lastPathComponent == "a(1).txt", "\(fmt.displayName) rename automatically")
                // delete + rename + add via rewrite
                try ArchiveEngine.rewrite(source: arc, sourcePassword: nil, destination: arc, options: CreateOptions(format: fmt),
                                          keep: { !pathMatches($0, selection: ["Project/sub/deeper"]) },
                                          rename: { $0 == "Project/a.txt" ? "Project/b.txt" : $0 },
                                          add: ArchiveEngine.collect([src.appendingPathComponent("a.txt")], prefix: "Project/sub", excludeMacJunk: true),
                                          progress: OperationProgress())
                l = try ArchiveEngine.list(arc)
                check(l.byPath["Project/b.txt"] != nil && l.byPath["Project/a.txt"] == nil && l.byPath["Project/sub/deeper/naïve file.txt"] == nil
                      && l.byPath["Project/sub/a.txt"] != nil, "\(fmt.displayName) delete/rename/add rewrite")
            } catch { check(false, "\(fmt.displayName): \(error.localizedDescription)") }
        }

        // Encrypted ZIP
        do {
            let arc = root.appendingPathComponent("secret.zip")
            try ArchiveEngine.create(arc, sources: ArchiveEngine.collect([src], prefix: "", excludeMacJunk: true),
                                     options: CreateOptions(format: .zip, level: .normal, password: "s3cret"), progress: OperationProgress())
            let l = try ArchiveEngine.list(arc)
            check(l.hasEncrypted, "encrypted ZIP flagged")
            do {
                _ = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: root.appendingPathComponent("e1")), totalBytes: 0, progress: OperationProgress()) { _, _ in .replace }
                check(false, "encrypted ZIP without password should fail")
            } catch ArchiveError.needsPassword { check(true, "encrypted ZIP asks for password") }
            catch { check(false, "unexpected error \(error)") }
            do {
                _ = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: root.appendingPathComponent("e2"), password: "nope"), totalBytes: 0, progress: OperationProgress()) { _, _ in .replace }
                check(false, "wrong password should fail")
            } catch ArchiveError.wrongPassword { check(true, "wrong password detected") }
            catch { check(false, "unexpected error \(error)") }
            let ok = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: root.appendingPathComponent("e3"), password: "s3cret"), totalBytes: 0, progress: OperationProgress()) { _, _ in .replace }
            check(ok.files == 3 && ok.errors.isEmpty, "encrypted ZIP with password")
        } catch { check(false, "encrypted zip: \(error.localizedDescription)") }

        // Zip-slip protection
        check(normalizeArchivePath("../../etc/passwd") == nil && normalizeArchivePath("/abs/./x") == "abs/x", "path traversal rejected")

        // Partial extraction when one file in a ZIP is corrupt
        do {
            let arc = root.appendingPathComponent("partial-corrupt.zip")
            try ArchiveEngine.create(arc, sources: ArchiveEngine.collect([src.appendingPathComponent("a.txt"), src.appendingPathComponent("sub/big.txt")], prefix: "", excludeMacJunk: true),
                                     options: CreateOptions(format: .zip, level: .store), progress: OperationProgress())
            var data = try Data(contentsOf: arc)
            if let range = data.range(of: Data("hello world".utf8)) {
                data[range.lowerBound] ^= 0xFF
                try data.write(to: arc)
            }
            let out = root.appendingPathComponent("partial-out")
            let s = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: out), totalBytes: 0, progress: OperationProgress()) { _, _ in .replace }
            check(s.files == 1 && s.errors.count == 1 && fm.fileExists(atPath: out.appendingPathComponent("big.txt").path),
                  "partial ZIP extraction continues past corrupt entry (files=\(s.files), errors=\(s.errors.count))")

            let repDir = root.appendingPathComponent("repair-out")
            let rep = try ArchiveEngine.repair(source: arc, destinationFolder: repDir, treatAs: .zip, password: nil, progress: OperationProgress())
            let repList = try ArchiveEngine.list(rep.outputURL)
            check(rep.recoveredFiles == 1 && rep.errors.count == 1 && repList.files.count == 1 && repList.byPath["big.txt"] != nil,
                  "repair ZIP salvages intact files into \(rep.outputURL.lastPathComponent)")
        } catch { check(false, "partial corrupt zip: \(error.localizedDescription)") }

        // Cancellation
        do {
            let arc = root.appendingPathComponent("cancel.zip")
            try ArchiveEngine.create(arc, sources: ArchiveEngine.collect([src], prefix: "", excludeMacJunk: true),
                                     options: CreateOptions(format: .zip), progress: OperationProgress())
            let prog = OperationProgress()
            prog.cancel()
            do {
                _ = try ArchiveEngine.extract(arc, options: ExtractOptions(destination: root.appendingPathComponent("cancel-out")), totalBytes: 0, progress: prog) { _, _ in .replace }
                check(false, "cancelled extract should throw")
            } catch ArchiveError.cancelled { check(true, "cancelled extract throws ArchiveError.cancelled") }
        } catch { check(false, "cancel test: \(error.localizedDescription)") }

        // External archives (e.g. RAR)
        for p in extra {
            let u = URL(fileURLWithPath: p)
            do {
                let l = try ArchiveEngine.list(u)
                print("     \(u.lastPathComponent): \(l.formatName) \(l.filterNames) files=\(l.files.count) size=\(l.totalSize)")
                let t = try ArchiveEngine.test(u, password: nil, totalBytes: l.totalSize, progress: OperationProgress())
                check(t.errors.isEmpty && t.files == l.files.count, "\(u.lastPathComponent) list+test")
                let out = root.appendingPathComponent("ext-\(u.lastPathComponent)")
                let s = try ArchiveEngine.extract(u, options: ExtractOptions(destination: out), totalBytes: l.totalSize, progress: OperationProgress()) { _, _ in .replace }
                check(s.files == l.files.count && s.errors.isEmpty, "\(u.lastPathComponent) extract all \(s.files) \(s.errors.prefix(2))")
                let conv = root.appendingPathComponent("conv.7z")
                try ArchiveEngine.rewrite(source: u, sourcePassword: nil, destination: conv, options: CreateOptions(format: .sevenZip), progress: OperationProgress())
                check(try ArchiveEngine.list(conv).files.count == l.files.count, "\(u.lastPathComponent) convert to 7Z")
            } catch { check(false, "\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURE(S)")
        return failures == 0 ? 0 : 1
    }
}
