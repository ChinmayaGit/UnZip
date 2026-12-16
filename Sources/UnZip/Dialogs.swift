import AppKit

// MARK: - Base sheet

class SheetDialog: NSWindowController {
    var completion: ((Bool) -> Void)?
    private weak var parentWindow: NSWindow?
    private var selfRetain: SheetDialog?

    init(title: String, size: NSSize) {
        let w = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        w.title = title
        super.init(window: w)
    }
    required init?(coder: NSCoder) { fatalError() }

    func present(on parent: NSWindow, completion: @escaping (Bool) -> Void) {
        self.completion = completion
        parentWindow = parent
        selfRetain = self
        parent.beginSheet(window!) { _ in }
    }

    @objc func ok(_ sender: Any?) {
        guard validate() else { return }
        finish(true)
    }
    @objc func cancel(_ sender: Any?) { finish(false) }

    func validate() -> Bool { true }

    private func finish(_ result: Bool) {
        if let w = window, let p = parentWindow { p.endSheet(w) }
        completion?(result)
        completion = nil
        selfRetain = nil
    }

    /// OK / Cancel / Help row, right aligned like a Windows dialog.
    func buttonRow(okTitle: String = "OK", extra: [NSView] = []) -> NSStackView {
        let okB = button(okTitle, self, #selector(ok(_:)))
        okB.keyEquivalent = "\r"
        let cancelB = button("Cancel", self, #selector(cancel(_:)))
        cancelB.keyEquivalent = "\u{1b}"
        let help = NSButton(title: "", target: NSApp.delegate, action: #selector(AppDelegate.showHelp(_:)))
        help.bezelStyle = .helpButton
        let row = hstack(extra + [spacer(), okB, cancelB, help])
        return row
    }

    func setContent(_ view: NSView, margins: CGFloat = 16) {
        let root = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margins),
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margins),
            view.topAnchor.constraint(equalTo: root.topAnchor, constant: margins),
            view.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -margins),
        ])
        window?.contentView = root
    }
}

// MARK: - Archive name and parameters (WinRAR "GETARC")

struct AddRequest {
    var archive: URL
    var options: CreateOptions
    var updateMode: UpdateMode
    var deleteAfter: Bool
    var testAfter: Bool
    var excludeMask: String
}

final class AddDialog: SheetDialog, NSComboBoxDelegate {
    private let nameBox = NSComboBox()
    private var formatRadios: [ArchiveFormat: NSButton] = [:]
    private let methodPopup = NSPopUpButton()
    private let updatePopup = NSPopUpButton()
    private let deleteAfter = checkbox("Delete files after archiving")
    private let testAfter = checkbox("Test archived files")
    private let excludeJunk = checkbox("Exclude Mac metadata (.DS_Store, __MACOSX)", Settings.excludeMacJunk)
    private let passwordButton = NSButton()
    private let excludeField = NSTextField()
    private let passwordState = label("", size: NSFont.smallSystemFontSize, color: .secondaryLabelColor)
    private var password: String?
    private var format: ArchiveFormat
    private let baseFolder: URL
    private let lockedFormat: Bool
    private(set) var request: AddRequest?

    init(defaultArchive: URL, existingArchive: Bool = false) {
        baseFolder = defaultArchive.deletingLastPathComponent()
        format = ArchiveFormat.detect(defaultArchive) ?? Settings.defaultFormat
        lockedFormat = existingArchive
        super.init(title: "Archive name and parameters", size: NSSize(width: 660, height: 430))
        build(defaultArchive)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build(_ archive: URL) {
        // Archive name row
        nameBox.stringValue = archive.path == baseFolder.appendingPathComponent(archive.lastPathComponent).path && !lockedFormat
            ? archive.lastPathComponent : archive.path
        nameBox.addItems(withObjectValues: Settings.history.filter { ArchiveFormat.detect(URL(fileURLWithPath: $0)) != nil })
        nameBox.completes = true
        nameBox.delegate = self
        nameBox.isEnabled = !lockedFormat
        let browse = button("Browse…", self, #selector(browse))
        browse.isEnabled = !lockedFormat
        let nameHeader = hstack([label("Archive name"), spacer(), browse])

        // Left column
        var radios: [NSView] = []
        for f in ArchiveFormat.allCases {
            let r = radio(f.displayName, self, #selector(formatChanged(_:)))
            r.identifier = NSUserInterfaceItemIdentifier(f.rawValue)
            r.state = f == format ? .on : .off
            r.isEnabled = !lockedFormat
            formatRadios[f] = r
            radios.append(r)
        }
        var rows: [[NSView]] = []
        for i in stride(from: 0, to: radios.count, by: 3) {
            var row = Array(radios[i..<min(i + 3, radios.count)])
            while row.count < 3 { row.append(NSView()) }
            rows.append(row)
        }
        let formatGrid = NSGridView(views: rows)
        formatGrid.columnSpacing = 18
        formatGrid.rowSpacing = 4
        let formatBox = groupBox("Archive format", [formatGrid])

        for l in CompressionLevel.allCases { methodPopup.addItem(withTitle: l.displayName); methodPopup.lastItem?.tag = l.rawValue }
        methodPopup.selectItem(withTag: Settings.defaultLevel.rawValue)

        let left = vstack([formatBox, label("Compression method"), methodPopup], spacing: 6)
        methodPopup.widthAnchor.constraint(equalToConstant: 200).isActive = true
        formatBox.widthAnchor.constraint(equalToConstant: 280).isActive = true
        formatGrid.setContentHuggingPriority(.required, for: .vertical)
        for v in [left, formatBox] { v.setContentHuggingPriority(.required, for: .vertical) }

        // Right column
        for t in ["Add and replace files", "Add and update files", "Freshen existing files only"] { updatePopup.addItem(withTitle: t) }
        let optionsBox = groupBox("Archiving options", [deleteAfter, testAfter, excludeJunk])
        passwordButton.title = "Set password…"
        passwordButton.bezelStyle = .rounded
        passwordButton.target = self
        passwordButton.action = #selector(setPassword)
        let right = vstack([label("Update mode"), updatePopup, optionsBox, hstack([passwordButton, passwordState])], spacing: 6)
        updatePopup.widthAnchor.constraint(equalToConstant: 290).isActive = true
        optionsBox.widthAnchor.constraint(equalToConstant: 290).isActive = true

        right.setContentHuggingPriority(.required, for: .vertical)
        let columns = hstack([left, right], spacing: 20)
        columns.alignment = .top
        columns.distribution = .fill

        let general = vstack([nameHeader, nameBox, columns], spacing: 8)
        nameBox.widthAnchor.constraint(equalTo: general.widthAnchor).isActive = true
        nameHeader.widthAnchor.constraint(equalTo: general.widthAnchor).isActive = true

        // Files tab
        excludeField.placeholderString = "*.tmp; *.bak"
        let filesTab = vstack([label("Files to exclude"), excludeField,
                               label("Separate masks with ';'. Masks match file names, e.g. *.log", size: NSFont.smallSystemFontSize, color: .secondaryLabelColor)])
        excludeField.widthAnchor.constraint(equalToConstant: 520).isActive = true

        let tabs = NSTabView()
        for (title, view) in [("General", general), ("Files", filesTab)] {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            let host = NSView()
            view.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
                view.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor, constant: -14),
                view.topAnchor.constraint(equalTo: host.topAnchor, constant: 12),
            ])
            if view === general { view.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -14).isActive = true }
            item.view = host
            tabs.addTabViewItem(item)
        }
        tabs.heightAnchor.constraint(equalToConstant: 340).isActive = true

        let root = vstack([tabs, buttonRow()], spacing: 12, alignment: .leading)
        tabs.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        root.arrangedSubviews.last!.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        setContent(root, margins: 14)
        refreshPasswordState()
    }

    private func refreshPasswordState() {
        passwordButton.isEnabled = format.supportsPassword
        passwordState.stringValue = !format.supportsPassword ? "(ZIP only)" : (password?.isEmpty == false ? "🔑 AES-256" : "")
        methodPopup.isEnabled = format.supportsLevels
    }

    @objc private func formatChanged(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let f = ArchiveFormat(rawValue: id) else { return }
        format = f
        for (k, r) in formatRadios { r.state = k == f ? .on : .off }
        let current = nameBox.stringValue
        let dir = (current as NSString).deletingLastPathComponent
        let newName = f.archiveName(for: (current as NSString).lastPathComponent)
        nameBox.stringValue = dir.isEmpty ? newName : (dir as NSString).appendingPathComponent(newName)
        refreshPasswordState()
    }

    @objc private func browse() {
        let p = NSSavePanel()
        p.nameFieldStringValue = (nameBox.stringValue as NSString).lastPathComponent
        p.directoryURL = baseFolder
        p.beginSheetModal(for: window!) { [self] r in
            if r == .OK, let u = p.url {
                nameBox.stringValue = u.path
                if let f = ArchiveFormat.detect(u), let r = formatRadios[f] { formatChanged(r) }
            }
        }
    }

    @objc private func setPassword() {
        let dlg = PasswordDialog(confirm: true)
        dlg.present(on: window!) { [self] ok in
            if ok { password = dlg.password }
            refreshPasswordState()
        }
    }

    override func validate() -> Bool {
        let raw = nameBox.stringValue.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { NSSound.beep(); return false }
        var url = raw.hasPrefix("/") || raw.hasPrefix("~") ? URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
                                                           : baseFolder.appendingPathComponent(raw)
        if ArchiveFormat.detect(url) == nil { url = url.deletingLastPathComponent().appendingPathComponent(format.archiveName(for: url.lastPathComponent)) }
        let fmt = ArchiveFormat.detect(url) ?? format
        let level = CompressionLevel(rawValue: methodPopup.selectedTag()) ?? .normal
        Settings.defaultLevel = level
        if !lockedFormat { Settings.defaultFormat = fmt }
        Settings.excludeMacJunk = excludeJunk.state == .on
        request = AddRequest(
            archive: url,
            options: CreateOptions(format: fmt, level: level, password: fmt.supportsPassword ? password : nil, excludeMacJunk: excludeJunk.state == .on),
            updateMode: UpdateMode(rawValue: updatePopup.indexOfSelectedItem) ?? .replace,
            deleteAfter: deleteAfter.state == .on,
            testAfter: testAfter.state == .on,
            excludeMask: excludeField.stringValue)
        return true
    }
}

// MARK: - Password

final class PasswordDialog: SheetDialog {
    private let field1 = NSSecureTextField()
    private let field2 = NSSecureTextField()
    private let plain = NSTextField()
    private let show = checkbox("Show password")
    private let confirmMode: Bool
    private(set) var password = ""

    init(confirm: Bool, archiveName: String? = nil) {
        confirmMode = confirm
        super.init(title: confirm ? "Archiving with password" : "Enter password", size: NSSize(width: 400, height: confirm ? 210 : 150))
        show.target = self
        show.action = #selector(toggle)
        plain.isHidden = true
        var rows: [NSView] = []
        if let archiveName { rows.append(label("Enter password for the encrypted file \(archiveName)", size: NSFont.smallSystemFontSize)) }
        rows.append(label("Enter password"))
        rows.append(field1)
        rows.append(plain)
        if confirm { rows.append(label("Reenter password for verification")); rows.append(field2) }
        rows.append(show)
        rows.append(buttonRow())
        let s = vstack(rows, spacing: 6)
        for f in [field1, field2, plain, rows.last!] { f.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        setContent(s)
        window?.initialFirstResponder = field1
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggle() {
        if show.state == .on { plain.stringValue = field1.stringValue; plain.isHidden = false; field1.isHidden = true; field2.isEnabled = false }
        else { field1.stringValue = plain.stringValue; plain.isHidden = true; field1.isHidden = false; field2.isEnabled = true }
    }

    override func validate() -> Bool {
        let p = show.state == .on ? plain.stringValue : field1.stringValue
        if confirmMode && show.state == .off && p != field2.stringValue {
            let a = NSAlert(); a.messageText = "Passwords do not match"; a.beginSheetModal(for: window!)
            return false
        }
        password = p
        return true
    }

    /// Blocking prompt used from background operations.
    static func ask(for archive: String, window: NSWindow?) -> String? {
        prompt("Enter password", "Enter password for the encrypted file \(archive)", secure: true, window: window)
    }
}

// MARK: - Extraction path and options (WinRAR "GETEXTRPATH")

struct ExtractRequest {
    var destination: URL
    var update: UpdateMode
    var overwrite: OverwriteMode
    var keepBroken: Bool
    var reveal: Bool
}

final class ExtractDialog: SheetDialog, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let pathBox = NSComboBox()
    private let outline = NSOutlineView()
    private var updateRadios: [NSButton] = []
    private var overwriteRadios: [NSButton] = []
    private let keepBroken = checkbox("Keep broken files")
    private let reveal = checkbox("Display files in Finder", Settings.revealAfterExtract)
    private let roots: [FolderNode]
    private(set) var request: ExtractRequest?

    init(defaultDestination: URL) {
        var r: [FolderNode] = [FolderNode(url: Settings.downloadsFolder, title: "Downloads"),
                               FolderNode(url: FileManager.default.homeDirectoryForCurrentUser, title: "Home")]
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey], options: [.skipHiddenVolumes]) ?? [] {
            let name = (try? v.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? v.path
            r.append(FolderNode(url: v, title: name))
        }
        roots = r
        super.init(title: "Extraction path and options", size: NSSize(width: 720, height: 500))
        build(defaultDestination)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build(_ dest: URL) {
        pathBox.stringValue = dest.path
        pathBox.addItems(withObjectValues: (UserDefaults.standard.stringArray(forKey: "extractHistory") ?? []))
        let display = button("Display", self, #selector(displayPath))
        let newFolder = button("New folder", self, #selector(makeFolder))
        let header = vstack([label("Destination path (will be created if does not exist)"), hstack([pathBox, display, newFolder])], spacing: 4)
        pathBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 480).isActive = true

        func radios(_ titles: [String], _ sel: Int, into arr: inout [NSButton]) -> [NSView] {
            titles.enumerated().map { i, t in
                let r = radio(t, self, #selector(radioClicked(_:)))
                r.state = i == sel ? .on : .off
                arr.append(r)
                return r
            }
        }
        let upd = groupBox("Update mode", radios(["Extract and replace files", "Extract and update files", "Freshen existing files only"], 0, into: &updateRadios))
        let ovr = groupBox("Overwrite mode", radios(["Ask before overwrite", "Overwrite without prompt", "Skip existing files", "Rename automatically"], 0, into: &overwriteRadios))
        let misc = groupBox("Miscellaneous", [keepBroken, reveal])
        let save = button("Save settings", self, #selector(saveSettings))
        let left = vstack([upd, ovr, misc, spacer(), save], spacing: 8)
        for b in [upd, ovr, misc] { b.widthAnchor.constraint(equalToConstant: 300).isActive = true }

        // Folder tree
        let col = NSTableColumn(identifier: .init("folder"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.dataSource = self
        outline.delegate = self
        outline.rowSizeStyle = .small
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        outline.reloadData()
        outline.expandItem(roots.first)
        if let restored = UserDefaults.standard.array(forKey: "extractDefaults") as? [Int], restored.count == 3 {
            select(updateRadios, restored[0]); select(overwriteRadios, restored[1]); keepBroken.state = restored[2] == 1 ? .on : .off
        }

        let body = hstack([left, scroll], spacing: 14)
        body.alignment = .top
        left.heightAnchor.constraint(equalTo: scroll.heightAnchor).isActive = true

        let root = vstack([header, body, buttonRow()], spacing: 12)
        for v in [header, body, root.arrangedSubviews.last!] { v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
        setContent(root)
    }

    private func select(_ arr: [NSButton], _ i: Int) { for (k, b) in arr.enumerated() { b.state = k == i ? .on : .off } }

    @objc private func radioClicked(_ sender: NSButton) {
        let group = updateRadios.contains(sender) ? updateRadios : overwriteRadios
        for b in group { b.state = b === sender ? .on : .off }
    }

    @objc private func saveSettings() {
        UserDefaults.standard.set([index(updateRadios), index(overwriteRadios), keepBroken.state == .on ? 1 : 0], forKey: "extractDefaults")
        Settings.revealAfterExtract = reveal.state == .on
    }

    private func index(_ arr: [NSButton]) -> Int { arr.firstIndex { $0.state == .on } ?? 0 }

    @objc private func displayPath() {
        let url = URL(fileURLWithPath: (pathBox.stringValue as NSString).expandingTildeInPath)
        var node: FolderNode?
        for r in roots where url.path.hasPrefix(r.url.path) {
            if node == nil || r.url.path.count > node!.url.path.count { node = r }
        }
        guard var current = node else { return }
        outline.expandItem(current)
        let rest = url.path.dropFirst(current.url.path.count).split(separator: "/")
        for comp in rest {
            guard let child = current.children.first(where: { $0.url.lastPathComponent == comp }) else { break }
            outline.expandItem(current)
            current = child
        }
        let row = outline.row(forItem: current)
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false); outline.scrollRowToVisible(row) }
    }

    @objc private func makeFolder() {
        guard let name = prompt("New folder", "Select new folder name", value: "New folder", window: window), !name.isEmpty else { return }
        let base = URL(fileURLWithPath: (pathBox.stringValue as NSString).expandingTildeInPath)
        let target = base.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            pathBox.stringValue = target.path
            if let n = outline.item(atRow: outline.selectedRow) as? FolderNode { n.reset(); outline.reloadItem(n, reloadChildren: true) }
        } catch { showError(error, in: window) }
    }

    override func validate() -> Bool {
        let raw = pathBox.stringValue.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { NSSound.beep(); return false }
        let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        var hist = UserDefaults.standard.stringArray(forKey: "extractHistory") ?? []
        hist.removeAll { $0 == url.path }
        hist.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(hist.prefix(12)), forKey: "extractHistory")
        request = ExtractRequest(destination: url,
                                 update: UpdateMode(rawValue: index(updateRadios)) ?? .replace,
                                 overwrite: OverwriteMode(rawValue: index(overwriteRadios)) ?? .ask,
                                 keepBroken: keepBroken.state == .on, reveal: reveal.state == .on)
        return true
    }

    // Outline
    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? FolderNode)?.children.count ?? roots.count
    }
    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? FolderNode)?.children[index] ?? roots[index]
    }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? FolderNode)?.mightHaveChildren ?? false }
    func outlineView(_ o: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? FolderNode else { return nil }
        let cell = NSTableCellView()
        let iv = NSImageView(image: NSWorkspace.shared.icon(forFile: n.url.path))
        let tf = NSTextField(labelWithString: n.title)
        tf.lineBreakMode = .byTruncatingTail
        cell.imageView = iv; cell.textField = tf
        let s = hstack([iv, tf], spacing: 4)
        iv.widthAnchor.constraint(equalToConstant: 16).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 16).isActive = true
        s.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(s)
        NSLayoutConstraint.activate([s.leadingAnchor.constraint(equalTo: cell.leadingAnchor), s.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                     s.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor)])
        return cell
    }
    func outlineViewSelectionDidChange(_ notification: Notification) {
        if let n = outline.item(atRow: outline.selectedRow) as? FolderNode { pathBox.stringValue = n.url.path }
    }
}

final class FolderNode {
    let url: URL
    let title: String
    private var _children: [FolderNode]?
    init(url: URL, title: String? = nil) { self.url = url; self.title = title ?? url.lastPathComponent }
    func reset() { _children = nil }
    var mightHaveChildren: Bool { true }
    var children: [FolderNode] {
        if let c = _children { return c }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                                 options: Settings.showHidden ? [] : [.skipsHiddenFiles])) ?? []
        let c = items.filter {
            let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return v?.isDirectory == true && v?.isPackage != true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
         .map { FolderNode(url: $0) }
        _children = c
        return c
    }
}

// MARK: - Confirm file replace

enum ReplacePrompt {
    static func ask(target: URL, incoming: ArchiveEntryInfo, window: NSWindow?) -> OverwriteDecision {
        let a = NSAlert()
        a.messageText = "Confirm file replace"
        let attrs = try? FileManager.default.attributesOfItem(atPath: target.path)
        let existingSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let existingDate = attrs?[.modificationDate] as? Date
        a.informativeText = """
        The following file already exists:
        \(target.path)

        Would you like to replace the existing file
            \(Fmt.bytes(existingSize)) bytes, modified on \(Fmt.date(existingDate))
        with this one?
            \(Fmt.bytes(incoming.size)) bytes, modified on \(Fmt.date(incoming.modified))
        """
        for t in ["Yes", "Yes to All", "No", "No to All", "Rename", "Cancel"] { a.addButton(withTitle: t) }
        switch a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue {
        case 0: return .replace
        case 1: return .replaceAll
        case 2: return .skip
        case 3: return .skipAll
        case 4: return .rename
        default: return .cancel
        }
    }
}

// MARK: - Progress window

final class ProgressSheet: NSWindowController {
    let progress = OperationProgress()
    private let titleLabel = label("", bold: true)
    private let fileLabel = label("")
    private let elapsedLabel = label("Elapsed time  00:00:00", size: NSFont.smallSystemFontSize, color: .secondaryLabelColor)
    private let percentLabel = label("Processed  0%", size: NSFont.smallSystemFontSize, color: .secondaryLabelColor)
    private let bar = NSProgressIndicator()
    private let pauseButton = NSButton()
    private let cancelButton = NSButton()
    private var start = Date()
    private var timer: Timer?
    private weak var parentWindow: NSWindow?
    private var onClosed: (() -> Void)?

    init(title: String) {
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 170), styleMask: [.titled], backing: .buffered, defer: true)
        super.init(window: w)
        w.title = title
        titleLabel.stringValue = title
        fileLabel.lineBreakMode = .byTruncatingMiddle
        bar.isIndeterminate = false
        bar.minValue = 0; bar.maxValue = 1
        pauseButton.title = "Pause"
        pauseButton.bezelStyle = .rounded
        pauseButton.target = self
        pauseButton.action = #selector(togglePause)
        cancelButton.title = "Cancel"
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelOp)
        cancelButton.keyEquivalent = "\u{1b}"
        let s = vstack([titleLabel, fileLabel, hstack([elapsedLabel, spacer(), percentLabel]), bar, hstack([spacer(), pauseButton, cancelButton])], spacing: 8)
        for v in s.arrangedSubviews { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        let root = NSView()
        s.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(s)
        NSLayoutConstraint.activate([s.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18), s.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
                                     s.topAnchor.constraint(equalTo: root.topAnchor, constant: 16)])
        w.contentView = root
        progress.onUpdate = { [weak self] file, fraction in
            DispatchQueue.main.async {
                self?.fileLabel.stringValue = file
                self?.bar.doubleValue = fraction
                self?.percentLabel.stringValue = "Processed  \(Int(fraction * 100))%"
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(on parent: NSWindow) {
        parentWindow = parent
        start = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, !self.progress.paused else { return }
            self.elapsedLabel.stringValue = "Elapsed time  " + Fmt.elapsed(Date().timeIntervalSince(self.start))
        }
        parent.beginSheet(window!) { [weak self] _ in
            self?.onClosed?()
            self?.onClosed = nil
        }
    }

    func close(_ done: (() -> Void)? = nil) {
        timer?.invalidate()
        if let p = parentWindow, let w = window, p.sheets.contains(w) {
            onClosed = done
            p.endSheet(w)
        } else {
            done?()
        }
    }

    @objc private func togglePause() {
        progress.paused.toggle()
        pauseButton.title = progress.paused ? "Continue" : "Pause"
        titleLabel.stringValue = progress.paused ? "Paused" : (window?.title ?? "")
    }
    @objc private func cancelOp() {
        progress.cancel()
        progress.paused = false
        titleLabel.stringValue = "Cancelling…"
        cancelButton.isEnabled = false
        pauseButton.isEnabled = false
    }
}

// MARK: - Wizard

final class WizardDialog: SheetDialog {
    enum Choice { case unpack, create, addExisting }
    private var radios: [NSButton] = []
    private(set) var choice: Choice = .unpack

    init() {
        super.init(title: "Wizard", size: NSSize(width: 460, height: 240))
        let r1 = radio("Unpack an archive", self, #selector(pick(_:)))
        let r2 = radio("Create a new archive", self, #selector(pick(_:)))
        let r3 = radio("Add files to an existing archive", self, #selector(pick(_:)))
        radios = [r1, r2, r3]
        r1.state = .on
        let icon = NSImageView(image: Icons.toolbar("wand.and.stars", [.systemPurple, .systemYellow]))
        let intro = label("What would you like to do?\nChoose an operation and press Next.")
        let s = vstack([hstack([icon, intro], spacing: 12), r1, r2, r3, buttonRow(okTitle: "Next >")], spacing: 10)
        s.arrangedSubviews.last!.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
        setContent(s, margins: 20)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func pick(_ sender: NSButton) {
        for r in radios { r.state = r === sender ? .on : .off }
        choice = [.unpack, .create, .addExisting][radios.firstIndex(of: sender) ?? 0]
    }
}

// MARK: - Info panel (WinRAR "INFO")

final class InfoPanel: SheetDialog {
    init(listing: ArchiveListing) {
        super.init(title: "Archive \(listing.url.lastPathComponent)", size: NSSize(width: 520, height: 470))
        let files = listing.files
        let folders = listing.folders
        let total = listing.totalSize
        let packed = listing.packedSize ?? listing.archiveSize
        let ratio = total > 0 ? Int((Double(packed) / Double(total) * 100).rounded()) : 0
        let fmt = ([listing.formatName] + listing.filterNames).joined(separator: " + ")
        let rows: [(String, String)] = [
            ("Archive", listing.url.lastPathComponent),
            ("Location", listing.url.deletingLastPathComponent().path),
            ("Format", fmt),
            ("", ""),
            ("Total folders", Fmt.bytes(Int64(folders.count))),
            ("Total files", Fmt.bytes(Int64(files.count))),
            ("Total size", "\(Fmt.bytes(total)) bytes"),
            ("Packed size", "\(Fmt.bytes(packed)) bytes"),
            ("Ratio", "\(ratio)%"),
            ("", ""),
            ("Archive size", "\(Fmt.bytes(listing.archiveSize)) bytes"),
            ("Main comment", listing.comment == nil ? "absent" : "present"),
            ("Encryption", listing.hasEncrypted ? "present" : "absent"),
            ("Writable", listing.writableFormat == nil ? "no (read-only format)" : "yes"),
        ]
        let grid = NSGridView(numberOfColumns: 2, rows: 0)
        grid.rowSpacing = 5
        grid.columnSpacing = 18
        for (k, v) in rows {
            if k.isEmpty { let b = NSBox(); b.boxType = .separator; grid.addRow(with: [b, NSGridCell.emptyContentView]); grid.cell(for: b)?.row?.mergeCells(in: NSRange(location: 0, length: 2)); continue }
            let val = label(v); val.isSelectable = true; val.lineBreakMode = .byTruncatingMiddle
            grid.addRow(with: [label(k, color: .secondaryLabelColor), val])
        }
        grid.column(at: 1).width = 300
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: listing.url.path))
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        var parts: [NSView] = [hstack([icon, grid], spacing: 14)]
        if let c = listing.comment, !c.isEmpty {
            let tv = NSTextView()
            tv.string = c
            tv.isEditable = false
            tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            let sc = NSScrollView(); sc.documentView = tv; sc.hasVerticalScroller = true; sc.borderType = .bezelBorder
            sc.heightAnchor.constraint(equalToConstant: 70).isActive = true
            tv.autoresizingMask = [.width]
            parts.append(label("Comment", bold: true)); parts.append(sc)
        }
        let okRow = hstack([spacer(), {
            let b = button("OK", self, #selector(ok(_:))); b.keyEquivalent = "\r"; return b
        }()])
        parts.append(okRow)
        let s = vstack(parts, spacing: 10)
        for v in s.arrangedSubviews where v !== parts.first { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        setContent(s, margins: 18)
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Find

final class FindDialog: SheetDialog {
    let maskField = NSTextField()
    let textField = NSTextField()
    let subfolders = checkbox("Search in subfolders", true)
    let caseSensitive = checkbox("Match case")

    init(scope: String) {
        super.init(title: "Find files", size: NSSize(width: 460, height: 250))
        maskField.stringValue = "*.*"
        textField.placeholderString = "Optional: only names containing this text"
        let s = vstack([label("Search in: \(scope)", size: NSFont.smallSystemFontSize, color: .secondaryLabelColor),
                        label("File names to find"), maskField,
                        label("String to find"), textField,
                        hstack([subfolders, caseSensitive], spacing: 18), buttonRow(okTitle: "Find")], spacing: 6)
        for v in [maskField, textField, s.arrangedSubviews.last!] { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        setContent(s)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Results list, shown as a utility window. Double-click jumps to the item.
final class FindResultsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    struct Hit { let display: String; let folder: String; let name: String; let size: Int64; let modified: Date? }
    private let hits: [Hit]
    private let table = NSTableView()
    var onOpen: ((Hit) -> Void)?
    static var open: [FindResultsWindow] = []

    init(title: String, hits: [Hit]) {
        self.hits = hits
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        w.title = title
        super.init(window: w)
        for (id, title, width) in [("name", "Name", 380.0), ("size", "Size", 100.0), ("modified", "Modified", 140.0)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = width; table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(openHit)
        let sc = NSScrollView(); sc.documentView = table; sc.hasVerticalScroller = true
        let status = label("\(hits.count) file(s) found", size: NSFont.smallSystemFontSize, color: .secondaryLabelColor)
        let s = vstack([sc, status], spacing: 6)
        sc.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
        let root = NSView(); s.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(s)
        NSLayoutConstraint.activate([s.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8), s.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
                                     s.topAnchor.constraint(equalTo: root.topAnchor, constant: 8), s.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8)])
        w.contentView = root
        FindResultsWindow.open.append(self)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            FindResultsWindow.open.removeAll { $0 === self }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func numberOfRows(in tableView: NSTableView) -> Int { hits.count }
    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let h = hits[row]
        switch col?.identifier.rawValue {
        case "name": return label(h.display)
        case "size": let l = label(Fmt.bytes(h.size)); l.alignment = .right; return l
        default: return label(Fmt.date(h.modified))
        }
    }
    @objc private func openHit() {
        guard table.clickedRow >= 0 else { return }
        onOpen?(hits[table.clickedRow])
    }
}

// MARK: - Log & favorites windows

final class LogWindow: NSWindowController {
    static let shared = LogWindow()
    private let text = NSTextView()

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 320), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        w.title = "UnZip: diagnostic messages"
        super.init(window: w)
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.autoresizingMask = [.width]
        let sc = NSScrollView(); sc.documentView = text; sc.hasVerticalScroller = true
        w.contentView = sc
        w.center()
        NotificationCenter.default.addObserver(forName: .logChanged, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func reload() { text.string = Log.shared.lines.isEmpty ? "The log is empty." : Log.shared.lines.joined(separator: "\n") }
}

final class FavoritesWindow: SheetDialog, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private var items = Settings.favorites

    init() {
        super.init(title: "Organize favorites", size: NSSize(width: 520, height: 320))
        let c = NSTableColumn(identifier: .init("p")); c.title = "Location"; c.width = 460; table.addTableColumn(c)
        table.headerView = nil
        table.dataSource = self; table.delegate = self
        let sc = NSScrollView(); sc.documentView = table; sc.hasVerticalScroller = true; sc.borderType = .bezelBorder
        let remove = button("Remove", self, #selector(removeItem))
        let up = button("Move up", self, #selector(moveItemUp))
        let s = vstack([sc, buttonRow(okTitle: "Close", extra: [remove, up])], spacing: 10)
        for v in s.arrangedSubviews { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        sc.heightAnchor.constraint(equalToConstant: 220).isActive = true
        setContent(s)
    }
    required init?(coder: NSCoder) { fatalError() }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        label(items[row].replacingOccurrences(of: "\u{1}", with: " ▸ "))
    }
    @objc private func removeItem() {
        guard table.selectedRow >= 0 else { return }
        items.remove(at: table.selectedRow); table.reloadData()
    }
    @objc private func moveItemUp() {
        let r = table.selectedRow
        guard r > 0 else { return }
        items.swapAt(r, r - 1); table.reloadData(); table.selectRowIndexes([r - 1], byExtendingSelection: false)
    }
    override func validate() -> Bool { Settings.favorites = items; return true }
}

// MARK: - Settings window

final class SettingsWindow: NSWindowController {
    static let shared = SettingsWindow()
    private let hidden = checkbox("Show hidden files")
    private let reopen = checkbox("Reopen the last folder at launch (otherwise start in Downloads)")
    private let junk = checkbox("Exclude Mac metadata (.DS_Store, __MACOSX) when archiving")
    private let sub = checkbox("Extract to a subfolder named after the archive")
    private let reveal = checkbox("Show extracted files in Finder")
    private let format = NSPopUpButton()
    private let level = NSPopUpButton()

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 340), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        w.title = "Settings"
        super.init(window: w)
        for f in ArchiveFormat.allCases { format.addItem(withTitle: f.displayName) }
        for l in CompressionLevel.allCases { level.addItem(withTitle: l.displayName); level.lastItem?.tag = l.rawValue }
        for b in [hidden, reopen, junk, sub, reveal] { b.target = self; b.action = #selector(save) }
        format.target = self; format.action = #selector(save)
        level.target = self; level.action = #selector(save)
        let grid = NSGridView(views: [[label("Default archive format"), format], [label("Default compression"), level]])
        grid.rowSpacing = 8
        let s = vstack([groupBox("File list", [hidden, reopen]),
                        groupBox("Compression", [grid, junk]),
                        groupBox("Extraction", [sub, reveal])], spacing: 12)
        for v in s.arrangedSubviews { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        let root = NSView(); s.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(s)
        NSLayoutConstraint.activate([s.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18), s.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
                                     s.topAnchor.constraint(equalTo: root.topAnchor, constant: 18)])
        w.contentView = root
        w.center()
        load()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func load() {
        hidden.state = Settings.showHidden ? .on : .off
        reopen.state = Settings.reopenLastFolder ? .on : .off
        junk.state = Settings.excludeMacJunk ? .on : .off
        sub.state = Settings.extractToSubfolder ? .on : .off
        reveal.state = Settings.revealAfterExtract ? .on : .off
        format.selectItem(at: ArchiveFormat.allCases.firstIndex(of: Settings.defaultFormat) ?? 0)
        level.selectItem(withTag: Settings.defaultLevel.rawValue)
    }

    @objc private func save() {
        let hiddenChanged = Settings.showHidden != (hidden.state == .on)
        Settings.showHidden = hidden.state == .on
        Settings.reopenLastFolder = reopen.state == .on
        Settings.excludeMacJunk = junk.state == .on
        Settings.extractToSubfolder = sub.state == .on
        Settings.revealAfterExtract = reveal.state == .on
        Settings.defaultFormat = ArchiveFormat.allCases[max(0, format.indexOfSelectedItem)]
        Settings.defaultLevel = CompressionLevel(rawValue: level.selectedTag()) ?? .normal
        if hiddenChanged { NotificationCenter.default.post(name: .refreshAll, object: nil) }
    }
}

// MARK: - Repair archive (WinRAR "Repairing")

struct RepairRequest {
    var destinationFolder: URL
    var treatAs: RepairTreatAs
    var keepBroken: Bool
}

final class RepairDialog: SheetDialog {
    private let folderField = NSTextField()
    private var typeRadios: [NSButton] = []
    private let keepBroken = checkbox("Keep broken files")
    private(set) var request: RepairRequest?

    init(archive: URL) {
        super.init(title: "Repairing \(archive.lastPathComponent)", size: NSSize(width: 480, height: 265))
        folderField.stringValue = archive.deletingLastPathComponent().path
        let browse = button("Browse…", self, #selector(browse))
        let folderRow = hstack([folderField, browse], spacing: 8)
        folderField.widthAnchor.constraint(greaterThanOrEqualToConstant: 340).isActive = true

        let titles = ["Auto-detect", "Treat the corrupt archive as RAR", "Treat the corrupt archive as ZIP"]
        typeRadios = titles.enumerated().map { i, t in
            let r = radio(t, self, #selector(typeChanged(_:)))
            r.state = i == 0 ? .on : .off
            return r
        }
        let typeBox = groupBox("Archive type", typeRadios)
        let s = vstack([
            label("Folder to put the repaired archive"),
            folderRow,
            typeBox,
            keepBroken,
            buttonRow(),
        ], spacing: 10)
        folderRow.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
        typeBox.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
        s.arrangedSubviews.last!.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
        setContent(s)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func typeChanged(_ sender: NSButton) {
        for r in typeRadios { r.state = r === sender ? .on : .off }
    }

    @objc private func browse() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.directoryURL = URL(fileURLWithPath: (folderField.stringValue as NSString).expandingTildeInPath)
        p.beginSheetModal(for: window!) { [self] r in
            if r == .OK, let u = p.url { folderField.stringValue = u.path }
        }
    }

    override func validate() -> Bool {
        let raw = folderField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { NSSound.beep(); return false }
        let dest = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        let idx = typeRadios.firstIndex { $0.state == .on } ?? 0
        request = RepairRequest(destinationFolder: dest,
                                treatAs: RepairTreatAs(rawValue: idx) ?? .auto,
                                keepBroken: keepBroken.state == .on)
        return true
    }
}

extension Notification.Name { static let refreshAll = Notification.Name("UnZipRefreshAll") }
