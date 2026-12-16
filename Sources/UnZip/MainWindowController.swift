import AppKit
import Quartz
import UniformTypeIdentifiers

// MARK: - Model

final class ArchiveSession {
    let url: URL
    var listing: ArchiveListing
    var password: String?
    let returnTo: Location?      // where "up" from the archive root goes (nested archives)
    lazy var tempDir: URL = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("UnZip-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    init(url: URL, listing: ArchiveListing, password: String?, returnTo: Location?) {
        self.url = url; self.listing = listing; self.password = password; self.returnTo = returnTo
    }
    func cleanup() { try? FileManager.default.removeItem(at: tempDir) }
}

indirect enum Location {
    case disk(URL)
    case archive(ArchiveSession, String)   // session, folder inside archive ("" = root)
}

struct Row {
    enum Kind { case parent, folder, file }
    let kind: Kind
    let name: String
    let size: Int64?
    let packed: Int64?
    let type: String
    let modified: Date?
    let crc: UInt32?
    let url: URL?            // disk rows
    let archivePath: String? // archive rows
    let encrypted: Bool
    let icon: NSImage
    var isDir: Bool { kind != .file }
}

final class FileTableView: NSTableView {
    weak var owner: MainWindowController?
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: owner?.openSelection()                                  // Return
        case 49: owner?.viewFile(nil)                                        // Space: Quick Look
        case 51 where event.modifierFlags.contains(.command): owner?.deleteFiles(nil)
        case 51: owner?.goUp(nil)                                            // Backspace: up one level
        case 117: owner?.deleteFiles(nil)                                    // Forward delete
        case 120: owner?.renameFile(nil)                                     // F2
        default:
            if event.characters == "+" { owner?.selectGroup(nil) }
            else if event.characters == "-" { owner?.deselectGroup(nil) }
            else if event.characters == "*" { owner?.invertSelection(nil) }
            else { super.keyDown(with: event) }
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 && !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return owner?.contextMenu()
    }
}

// MARK: - Main window

final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSTableViewDataSource, NSTableViewDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate,
    NSComboBoxDelegate, NSMenuItemValidation,
    NSOutlineViewDataSource, NSOutlineViewDelegate, NSFilePromiseProviderDelegate,
    QLPreviewPanelDataSource, QLPreviewPanelDelegate {

    private(set) var location: Location = .disk(FileManager.default.homeDirectoryForCurrentUser)
    private var rows: [Row] = []
    private var flatView = false
    private var defaultPassword: String?
    private var previewURLs: [URL] = []
    private var viewMode: FileViewMode = Settings.viewMode

    private let contentContainer = NSView()
    private let table = FileTableView()
    private let tableScroll = NSScrollView()
    private let grid = FileCollectionView()
    private let gridScroll = NSScrollView()
    private let gallery = GalleryPaneView()
    private weak var viewModeToolbarItem: NSMenuToolbarItem?
    private let pathBox = NSComboBox()
    private let pathIcon = NSImageView()
    private let pathInfo = label("", size: NSFont.smallSystemFontSize, color: .secondaryLabelColor)
    private let upButton = NSButton()
    private let statusLeft = label("", size: NSFont.smallSystemFontSize)
    private let statusRight = label("", size: NSFont.smallSystemFontSize)
    private let keyIcon = NSImageView()
    private let split = NSSplitView()
    private let tree = NSOutlineView()
    private let treeScroll = NSScrollView()
    private var treeRoots: [AnyObject] = []
    private let promiseQueue: OperationQueue = { let q = OperationQueue(); q.qualityOfService = .userInitiated; q.maxConcurrentOperationCount = 1; return q }()

    static var all: [MainWindowController] = []

    convenience init(start: URL?) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.minSize = NSSize(width: 640, height: 380)
        w.setFrameAutosaveName("UnZipMain")
        self.init(window: w)
        w.delegate = self
        buildUI()
        MainWindowController.all.append(self)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh(_:)), name: .refreshAll, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: .historyChanged, object: nil)
        if let start { open(start) }
        else { navigate(.disk(Settings.startFolder)) }
    }

    // MARK: UI construction

    private func buildUI() {
        guard let w = window else { return }
        w.toolbarStyle = .expanded
        let tb = NSToolbar(identifier: "UnZipToolbar")
        tb.delegate = self
        tb.displayMode = .iconAndLabel
        tb.allowsUserCustomization = true
        tb.autosavesConfiguration = true
        w.toolbar = tb

        // Address bar: [up] [icon] [path combo] [info]
        upButton.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: "Up one level")?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular).applying(.init(paletteColors: [.white, .systemGreen])))
        upButton.isBordered = false
        upButton.target = self
        upButton.action = #selector(goUp(_:))
        upButton.toolTip = "Up one level"
        pathIcon.imageScaling = .scaleProportionallyUpOrDown
        pathBox.delegate = self
        pathBox.target = self
        pathBox.action = #selector(pathEntered(_:))
        pathBox.completes = true
        pathBox.numberOfVisibleItems = 12
        pathInfo.lineBreakMode = .byTruncatingTail
        pathInfo.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let address = hstack([upButton, pathIcon, pathBox, pathInfo], spacing: 6)
        address.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        pathIcon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        pathIcon.heightAnchor.constraint(equalToConstant: 18).isActive = true
        pathBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        pathInfo.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true

        // File list
        table.owner = self
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.rowSizeStyle = .small
        table.style = .fullWidth
        table.gridStyleMask = []
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.autosaveName = "UnZipColumns"
        table.autosaveTableColumns = true
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask(.every, forLocal: true)
        for (id, title, width, right) in [("name", "Name", 300.0, false), ("size", "Size", 110.0, true), ("packed", "Packed", 110.0, true),
                                          ("type", "Type", 150.0, false), ("modified", "Modified", 140.0, false), ("crc", "CRC32", 80.0, false)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            c.minWidth = 40
            c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            if right { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true

        // Grid / Icon view
        let gridLayout = NSCollectionViewFlowLayout()
        gridLayout.minimumInteritemSpacing = 8
        gridLayout.minimumLineSpacing = 8
        gridLayout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        grid.collectionViewLayout = gridLayout
        grid.owner = self
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.register(FileGridItem.self, forItemWithIdentifier: FileGridItem.identifier)
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true

        // Gallery view
        gallery.strip.owner = self
        gallery.strip.dataSource = self
        gallery.strip.delegate = self

        for v in [tableScroll, gridScroll, gallery] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                v.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                v.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            ])
        }

        // Folder tree (Options ▸ Folder tree)
        let tc = NSTableColumn(identifier: .init("tree"))
        tree.addTableColumn(tc)
        tree.outlineTableColumn = tc
        tree.headerView = nil
        tree.dataSource = self
        tree.delegate = self
        tree.rowSizeStyle = .small
        tree.style = .sourceList
        treeScroll.documentView = tree
        treeScroll.hasVerticalScroller = true

        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(treeScroll)
        split.addArrangedSubview(contentContainer)
        treeScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        treeScroll.isHidden = !UserDefaults.standard.bool(forKey: "showTree")
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)

        // Status bar
        keyIcon.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: "Encrypted")?
            .withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
        keyIcon.toolTip = "The archive contains encrypted files"
        let driveIcon = NSImageView(image: NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil)!)
        let sep = NSBox(); sep.boxType = .separator
        let status = hstack([driveIcon, keyIcon, statusLeft, spacer(), sep, statusRight], spacing: 6)
        status.edgeInsets = NSEdgeInsets(top: 3, left: 8, bottom: 3, right: 10)
        sep.heightAnchor.constraint(equalToConstant: 14).isActive = true

        let topLine = NSBox(); topLine.boxType = .separator
        let bottomLine = NSBox(); bottomLine.boxType = .separator
        let root = NSStackView(views: [address, topLine, split, bottomLine, status])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .leading
        for v in root.arrangedSubviews { v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
        split.setContentHuggingPriority(.init(1), for: .vertical)
        w.contentView = root
        w.center()
        applyViewMode(viewMode, preserveSelection: false)
        historyChanged()
    }

    // MARK: Toolbar (button set recovered from WinRAR's toolbar string table)

    private struct Tool { let id: String; let label: String; let symbol: String; let colors: [NSColor]; let action: Selector; let tip: String }
    private lazy var tools: [Tool] = [
        Tool(id: "add", label: "Add", symbol: "archivebox.fill", colors: [.systemBrown, .systemYellow], action: #selector(addFiles(_:)), tip: "Add files to archive"),
        Tool(id: "extract", label: "Extract To", symbol: "arrow.down.doc.fill", colors: [.systemBlue, .systemTeal], action: #selector(extractTo(_:)), tip: "Extract files from archive"),
        Tool(id: "test", label: "Test", symbol: "checkmark.seal.fill", colors: [.white, .systemGreen], action: #selector(testArchive(_:)), tip: "Test archived files"),
        Tool(id: "view", label: "View", symbol: "eye.fill", colors: [.systemIndigo], action: #selector(viewFile(_:)), tip: "View file"),
        Tool(id: "delete", label: "Delete", symbol: "trash.fill", colors: [.systemRed], action: #selector(deleteFiles(_:)), tip: "Delete files"),
        Tool(id: "find", label: "Find", symbol: "magnifyingglass.circle.fill", colors: [.white, .systemCyan], action: #selector(findFiles(_:)), tip: "Find files"),
        Tool(id: "wizard", label: "Wizard", symbol: "wand.and.stars", colors: [.systemPurple, .systemYellow], action: #selector(wizard(_:)), tip: "Wizard"),
        Tool(id: "info", label: "Info", symbol: "info.circle.fill", colors: [.white, .systemBlue], action: #selector(showInfo(_:)), tip: "Show information"),
        Tool(id: "convert", label: "Convert", symbol: "arrow.triangle.2.circlepath.circle.fill", colors: [.white, .systemOrange], action: #selector(convertArchive(_:)), tip: "Convert archives"),
        Tool(id: "repair", label: "Repair", symbol: "wrench.and.screwdriver.fill", colors: [.white, .systemTeal], action: #selector(repairArchive(_:)), tip: "Repair archive"),
        Tool(id: "report", label: "Report", symbol: "doc.text.fill", colors: [.systemGray], action: #selector(generateReport(_:)), tip: "Generate report"),
    ]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ["add", "extract", "test", "view", "delete", "find", "wizard", "info", "convert", "repair", "flexibleSpace", "viewmode"].map {
            $0 == "flexibleSpace" ? .flexibleSpace : .init($0)
        }
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        tools.map { .init($0.id) } + [.init("viewmode"), .space, .flexibleSpace]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id.rawValue == "viewmode" {
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "View"
            item.paletteLabel = "View"
            item.toolTip = "Change file view mode"
            item.showsIndicator = true
            item.image = NSImage(systemSymbolName: viewMode.symbolName, accessibilityDescription: "View")
            let m = NSMenu()
            for mode in FileViewMode.allCases {
                let mi = NSMenuItem(title: mode.title, action: #selector(selectViewMode(_:)), keyEquivalent: "")
                mi.target = self
                mi.representedObject = mode.rawValue
                mi.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: mode.title)
                m.addItem(mi)
            }
            item.menu = m
            viewModeToolbarItem = item
            return item
        }
        guard let t = tools.first(where: { $0.id == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = t.label
        item.paletteLabel = t.label
        item.toolTip = t.tip
        item.image = Icons.toolbar(t.symbol, t.colors)
        item.target = self
        item.action = t.action
        return item
    }

    // MARK: Navigation

    var currentSession: ArchiveSession? { if case .archive(let s, _) = location { return s }; return nil }
    var currentFolderURL: URL? { if case .disk(let u) = location { return u }; return nil }
    var archiveFolder: String { if case .archive(_, let f) = location { return f }; return "" }

    func navigate(_ loc: Location, select name: String? = nil) {
        location = loc
        reload(select: name)
        rebuildTree()
    }

    @objc func refresh(_ sender: Any?) { reload(keepSelection: true) }

    func reload(select: String? = nil, keepSelection: Bool = false) {
        let previouslySelected = Set(selectedRows().map { $0.name })
        rows = buildRows()
        sortRows()
        reloadActiveView()
        updateColumns()
        updateAddressBar()
        updateStatus()
        if let select, let i = rows.firstIndex(where: { $0.name == select }) {
            setSelectedIndices([i])
            scrollToItem(i)
        } else if keepSelection {
            setSelectedIndices(IndexSet(rows.indices.filter { previouslySelected.contains(rows[$0].name) }))
        } else if !rows.isEmpty {
            if viewMode == .gallery { setSelectedIndices([0]) }
            scrollToItem(0)
        }
        if viewMode == .gallery {
            let idx = currentSelectedIndices().first ?? (rows.isEmpty ? nil : 0)
            gallery.updatePreview(for: idx.flatMap { $0 < rows.count ? rows[$0] : nil })
        }
    }

    private func buildRows() -> [Row] {
        switch location {
        case .disk(let url):
            var out: [Row] = []
            if url.path != "/" {
                out.append(Row(kind: .parent, name: "..", size: nil, packed: nil, type: "", modified: nil, crc: nil, url: url.deletingLastPathComponent(), archivePath: nil, encrypted: false, icon: Icons.parent))
            }
            let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey]
            let items: [URL]
            do {
                items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                   options: Settings.showHidden ? [] : [.skipsHiddenFiles])
            } catch {
                items = []
                DispatchQueue.main.async { [weak self] in self?.reportUnreadableFolder(url, error) }
            }
            for u in items {
                let v = try? u.resourceValues(forKeys: Set(keys))
                let dir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
                out.append(Row(kind: dir ? .folder : .file, name: u.lastPathComponent, size: dir ? nil : Int64(v?.fileSize ?? 0), packed: nil,
                               type: v?.localizedTypeDescription ?? Fmt.typeName(forName: u.lastPathComponent, isDirectory: dir),
                               modified: v?.contentModificationDate, crc: nil, url: u, archivePath: nil, encrypted: false,
                               icon: NSWorkspace.shared.icon(forFile: u.path)))
            }
            return out
        case .archive(let s, let folder):
            var out: [Row] = [Row(kind: .parent, name: "..", size: nil, packed: nil, type: "", modified: nil, crc: nil, url: nil, archivePath: nil, encrypted: false, icon: Icons.parent)]
            let entries: [ArchiveEntry]
            if flatView {
                entries = s.listing.files.filter { folder.isEmpty || $0.path.hasPrefix(folder + "/") }
            } else {
                entries = s.listing.children[folder] ?? []
            }
            for e in entries {
                let display = flatView ? (folder.isEmpty ? e.path : String(e.path.dropFirst(folder.count + 1))) : e.name
                out.append(Row(kind: e.isDirectory ? .folder : .file, name: display, size: e.isDirectory ? nil : e.size, packed: e.isDirectory ? nil : e.packed,
                               type: Fmt.typeName(forName: e.name, isDirectory: e.isDirectory), modified: e.modified, crc: e.crc,
                               url: nil, archivePath: e.path, encrypted: e.encrypted, icon: Icons.forArchiveEntry(name: e.name, isDirectory: e.isDirectory)))
            }
            return out
        }
    }

    private func sortRows() {
        guard let sd = table.sortDescriptors.first, let key = sd.key else { return }
        let parent = rows.filter { $0.kind == .parent }
        var rest = rows.filter { $0.kind != .parent }
        rest.sort { a, b in
            if a.isDir != b.isDir { return a.isDir }   // folders first, like WinRAR
            let r: ComparisonResult
            switch key {
            case "size": r = compare(a.size ?? -1, b.size ?? -1)
            case "packed": r = compare(a.packed ?? -1, b.packed ?? -1)
            case "type": r = a.type.localizedStandardCompare(b.type)
            case "modified": r = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case "crc": r = compare(a.crc ?? 0, b.crc ?? 0)
            default: r = a.name.localizedStandardCompare(b.name)
            }
            let ordered = r == .orderedSame ? a.name.localizedStandardCompare(b.name) == .orderedAscending : r == .orderedAscending
            return sd.ascending ? ordered : !ordered
        }
        rows = parent + rest
    }

    private func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame) }

    private func updateColumns() {
        let inArchive = currentSession != nil
        let detailed = viewMode == .detailed
        table.tableColumn(withIdentifier: .init("packed"))?.isHidden = !(detailed && inArchive)
        table.tableColumn(withIdentifier: .init("crc"))?.isHidden = !(detailed && inArchive)
        table.tableColumn(withIdentifier: .init("type"))?.isHidden = !detailed
        table.tableColumn(withIdentifier: .init("modified"))?.isHidden = !detailed
    }

    private func updateAddressBar() {
        switch location {
        case .disk(let u):
            pathBox.stringValue = u.path
            pathIcon.image = NSWorkspace.shared.icon(forFile: u.path)
            pathInfo.stringValue = ""
            window?.title = "\(u.lastPathComponent.isEmpty ? "/" : u.lastPathComponent) - UnZip"
            window?.representedURL = u
            Settings.lastFolder = u
        case .archive(let s, let folder):
            pathBox.stringValue = folder.isEmpty ? s.url.path : s.url.path + "/" + folder
            pathIcon.image = NSWorkspace.shared.icon(forFile: s.url.path)
            let kind = ([s.listing.formatName] + s.listing.filterNames).joined(separator: "+")
            pathInfo.stringValue = "\(kind) archive, unpacked size \(Fmt.bytes(s.listing.totalSize)) bytes"
            window?.title = "\(s.url.lastPathComponent) - UnZip"
            window?.representedURL = s.url
        }
    }

    private func updateStatus() {
        let content = rows.filter { $0.kind != .parent }
        let files = content.filter { $0.kind == .file }
        let folders = content.filter { $0.kind == .folder }
        let total = files.reduce(0) { $0 + ($1.size ?? 0) }
        statusRight.stringValue = "Total " + (folders.isEmpty ? "" : "\(folders.count) folder\(folders.count == 1 ? "" : "s") and ")
            + "\(Fmt.bytes(total)) bytes in \(files.count) file\(files.count == 1 ? "" : "s")"
        let sel = selectedRows()
        if sel.isEmpty {
            statusLeft.stringValue = ""
        } else {
            let sf = sel.filter { $0.kind == .file }
            let sd = sel.filter { $0.kind == .folder }
            let bytes = sf.reduce(0) { $0 + ($1.size ?? 0) }
            statusLeft.stringValue = "Selected " + (sd.isEmpty ? "" : "\(sd.count) folder\(sd.count == 1 ? "" : "s") and ")
                + "\(Fmt.bytes(bytes)) bytes in \(sf.count) file\(sf.count == 1 ? "" : "s")"
        }
        keyIcon.isHidden = !(currentSession?.listing.hasEncrypted ?? false)
    }

    private var reportedUnreadable: Set<String> = []

    /// macOS privacy protection (Downloads, Desktop, Documents, removable volumes) makes a folder look empty.
    private func reportUnreadableFolder(_ url: URL, _ error: Error) {
        statusLeft.stringValue = "Cannot read folder \(url.lastPathComponent)"
        guard window?.isVisible == true, !reportedUnreadable.contains(url.path) else { return }
        reportedUnreadable.insert(url.path)
        let ns = error as NSError
        let denied = ns.code == NSFileReadNoPermissionError || (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EPERM)
            || (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EACCES)
        let a = NSAlert()
        a.messageText = "UnZip cannot read \"\(url.lastPathComponent)\""
        if denied {
            a.informativeText = "macOS has not given UnZip access to this folder.\n\nOpen System Settings ▸ Privacy & Security ▸ Files and Folders (or Full Disk Access), turn on UnZip, then press Refresh (⇧⌘R)."
            a.addButton(withTitle: "Open Privacy Settings")
            a.addButton(withTitle: "Cancel")
            a.beginSheetModal(for: window!) { r in
                if r == .alertFirstButtonReturn,
                   let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                    NSWorkspace.shared.open(u)
                }
            }
        } else {
            a.informativeText = error.localizedDescription
            a.beginSheetModal(for: window!)
        }
    }

    @objc private func historyChanged() {
        pathBox.removeAllItems()
        pathBox.addItems(withObjectValues: Settings.history)
    }

    private var activeCollectionView: FileCollectionView? {
        if viewMode.isCollectionView { return grid }
        if viewMode == .gallery { return gallery.strip }
        return nil
    }

    private func reloadActiveView() {
        if let cv = activeCollectionView { cv.reloadData() }
        else { table.reloadData() }
    }

    private func currentSelectedIndices() -> IndexSet {
        if let cv = activeCollectionView { return IndexSet(cv.selectionIndexPaths.map { $0.item }) }
        return table.selectedRowIndexes
    }

    private func setSelectedIndices(_ indices: IndexSet, byExtending: Bool = false) {
        let valid = IndexSet(indices.filter { $0 >= 0 && $0 < rows.count })
        if let cv = activeCollectionView {
            let paths = Set(valid.map { IndexPath(item: $0, section: 0) })
            cv.selectionIndexPaths = byExtending ? cv.selectionIndexPaths.union(paths) : paths
            if viewMode == .gallery {
                let first = valid.first ?? (rows.isEmpty ? nil : 0)
                gallery.updatePreview(for: first.flatMap { $0 < rows.count ? rows[$0] : nil })
            }
        } else {
            table.selectRowIndexes(valid, byExtendingSelection: byExtending)
        }
        updateStatus()
    }

    private func scrollToItem(_ index: Int) {
        guard index >= 0 && index < rows.count else { return }
        if let cv = activeCollectionView {
            cv.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .nearestHorizontalEdge)
        } else {
            table.scrollRowToVisible(index)
        }
    }

    func selectedRows() -> [Row] {
        currentSelectedIndices().compactMap { $0 < rows.count ? rows[$0] : nil }.filter { $0.kind != .parent }
    }

    @objc func goUp(_ sender: Any?) {
        switch location {
        case .disk(let u):
            guard u.path != "/" else { return }
            navigate(.disk(u.deletingLastPathComponent()), select: u.lastPathComponent)
        case .archive(let s, let folder):
            if folder.isEmpty {
                closeSession(s)
                if let back = s.returnTo { navigate(back, select: s.url.lastPathComponent) }
                else { navigate(.disk(s.url.deletingLastPathComponent()), select: s.url.lastPathComponent) }
            } else {
                let parent = (folder as NSString).deletingLastPathComponent
                navigate(.archive(s, parent), select: (folder as NSString).lastPathComponent)
            }
        }
    }

    private func closeSession(_ s: ArchiveSession) {
        // Only clean temp files when no other location keeps the session alive.
        if s.returnTo == nil { s.cleanup() }
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
        openSelection(row: table.clickedRow)
    }

    func openSelection(row: Int? = nil) {
        guard let i = row ?? currentSelectedIndices().first, i < rows.count else { return }
        let r = rows[i]
        switch (r.kind, location) {
        case (.parent, _): goUp(nil)
        case (.folder, .disk): navigate(.disk(r.url!))
        case (.folder, .archive(let s, _)): navigate(.archive(s, r.archivePath!))
        case (.file, .disk):
            if looksLikeArchive(r.url!) { openArchive(r.url!, returnTo: nil) }
            else { NSWorkspace.shared.open(r.url!) }
        case (.file, .archive(let s, let folder)):
            extractToTemp(session: s, paths: [r.archivePath!]) { [weak self] urls in
                guard let self, let u = urls.first else { return }
                if looksLikeArchive(u) { self.openArchive(u, returnTo: .archive(s, folder)) }
                else { NSWorkspace.shared.open(u) }
            }
        }
    }

    /// Open a file or folder: folders browse, archives open inside UnZip.
    func open(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue && !(NSWorkspace.shared.isFilePackage(atPath: url.path)) { navigate(.disk(url)) }
        else { openArchive(url, returnTo: nil) }
    }

    func openArchive(_ url: URL, returnTo: Location?, folder: String = "", completion: (() -> Void)? = nil) {
        let pw = defaultPassword
        run("Reading archive \(url.lastPathComponent)", work: { _ in try ArchiveEngine.list(url, password: pw) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let listing):
                Settings.remember(url)
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
                let s = ArchiveSession(url: url, listing: listing, password: pw, returnTo: returnTo)
                self.navigate(.archive(s, listing.byPath[folder]?.isDirectory == true ? folder : ""))
                completion?()
            case .failure(let e):
                showError(ArchiveError.message("\(url.lastPathComponent): \(e.localizedDescription)"), in: self.window)
            }
        }
    }

    /// Re-read the archive after modifying it.
    private func reloadSession(_ s: ArchiveSession, select: String? = nil) {
        let folder = archiveFolder
        run("Reading archive \(s.url.lastPathComponent)", work: { _ in try ArchiveEngine.list(s.url, password: s.password) }) { [weak self] r in
            guard let self else { return }
            if case .success(let l) = r {
                s.listing = l
                let f = (l.byPath[folder]?.isDirectory == true) ? folder : ""
                self.location = .archive(s, f)
                self.reload(select: select, keepSelection: select == nil)
                self.rebuildTree()
            } else if case .failure(let e) = r { showError(e, in: self.window) }
        }
    }

    @objc private func pathEntered(_ sender: Any?) {
        let raw = (pathBox.stringValue.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        guard !raw.isEmpty else { return }
        // Walk up the typed path until an existing file system item is found;
        // the remainder is a folder inside an archive.
        var probe = URL(fileURLWithPath: raw)
        var inner: [String] = []
        var isDir: ObjCBool = false
        while !FileManager.default.fileExists(atPath: probe.path, isDirectory: &isDir) && probe.path != "/" {
            inner.insert(probe.lastPathComponent, at: 0)
            probe = probe.deletingLastPathComponent()
        }
        if isDir.boolValue && inner.isEmpty { navigate(.disk(probe)) }
        else if !isDir.boolValue {
            if let s = currentSession, s.url == probe {
                let f = inner.joined(separator: "/")
                navigate(.archive(s, s.listing.byPath[f]?.isDirectory == true ? f : ""))
            } else {
                openArchive(probe, returnTo: nil, folder: inner.joined(separator: "/"))
            }
        } else {
            NSSound.beep()
            updateAddressBar()
        }
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [self] in
            if let v = pathBox.objectValueOfSelectedItem as? String { pathBox.stringValue = v; pathEntered(nil) }
        }
    }

    // MARK: Table data

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        guard let id = col?.identifier.rawValue else { return nil }
        let r = rows[row]
        let cellID = NSUserInterfaceItemIdentifier("cell-\(id)")
        let cell = (tableView.makeView(withIdentifier: cellID, owner: nil) as? NSTableCellView) ?? makeCell(cellID, withImage: id == "name")
        let text: String
        switch id {
        case "name": text = r.name + (r.encrypted ? "*" : "")      // WinRAR marks encrypted files with '*'
        case "size": text = r.size.map(Fmt.bytes) ?? ""
        case "packed": text = r.packed.map(Fmt.bytes) ?? ""
        case "type": text = r.kind == .parent ? "" : r.type
        case "modified": text = Fmt.date(r.modified)
        case "crc": text = r.kind == .file ? Fmt.crc(r.crc) : ""
        default: text = ""
        }
        cell.textField?.stringValue = text
        cell.textField?.alignment = (id == "size" || id == "packed") ? .right : .left
        cell.textField?.font = id == "crc" ? .monospacedSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: 12)
        cell.imageView?.image = r.icon
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withImage: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = .byTruncatingMiddle
        tf.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(tf)
        cell.textField = tf
        if withImage {
            let iv = NSImageView()
            iv.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(iv)
            cell.imageView = iv
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 16), iv.heightAnchor.constraint(equalToConstant: 16),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 5),
            ])
        } else {
            tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
        }
        NSLayoutConstraint.activate([tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                                     tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        let sel = Set(selectedRows().map { $0.name })
        sortRows()
        reloadActiveView()
        setSelectedIndices(IndexSet(rows.indices.filter { sel.contains(rows[$0].name) }))
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateStatus()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { viewFile(nil) }
    }

    // MARK: Collection view (Grid / Icons / Gallery strip)

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        rows.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FileGridItem.identifier, for: indexPath)
        if let gridItem = item as? FileGridItem, indexPath.item < rows.count {
            let isStrip = collectionView === gallery.strip
            let iconSize: CGFloat
            if isStrip { iconSize = 48 }
            else {
                switch viewMode {
                case .smallIcons: iconSize = 32
                case .largeIcons: iconSize = 80
                default: iconSize = 48
                }
            }
            gridItem.configure(row: rows[indexPath.item], iconSize: iconSize, singleLine: isStrip)
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        collectionSelectionChanged(collectionView)
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        collectionSelectionChanged(collectionView)
    }

    private func collectionSelectionChanged(_ collectionView: NSCollectionView) {
        updateStatus()
        if viewMode == .gallery, collectionView === gallery.strip {
            let idx = collectionView.selectionIndexPaths.map { $0.item }.sorted().first
            gallery.updatePreview(for: idx.flatMap { $0 < rows.count ? rows[$0] : nil })
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { viewFile(nil) }
    }

    @objc func selectViewMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = FileViewMode(rawValue: raw) else { return }
        applyViewMode(mode)
    }

    func applyViewMode(_ mode: FileViewMode, preserveSelection: Bool = true) {
        let selNames = preserveSelection ? Set(selectedRows().map { $0.name }) : []
        viewMode = mode
        Settings.viewMode = mode

        tableScroll.isHidden = (mode != .detailed && mode != .list)
        gridScroll.isHidden = !mode.isCollectionView
        gallery.isHidden = (mode != .gallery)

        if mode.isCollectionView, let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout {
            switch mode {
            case .smallIcons: layout.itemSize = NSSize(width: 112, height: 76)
            case .grid: layout.itemSize = NSSize(width: 136, height: 102)
            case .largeIcons: layout.itemSize = NSSize(width: 172, height: 138)
            default: break
            }
            layout.invalidateLayout()
        }

        updateColumns()
        reloadActiveView()

        if preserveSelection && !selNames.isEmpty {
            setSelectedIndices(IndexSet(rows.indices.filter { selNames.contains(rows[$0].name) }))
        } else if mode == .gallery && !rows.isEmpty {
            setSelectedIndices([0])
        }
        if mode == .gallery {
            let idx = currentSelectedIndices().first ?? (rows.isEmpty ? nil : 0)
            gallery.updatePreview(for: idx.flatMap { $0 < rows.count ? rows[$0] : nil })
        }

        viewModeToolbarItem?.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: mode.title)
        let responder: NSView = mode == .gallery ? gallery.strip : (mode.isCollectionView ? grid : table)
        window?.makeFirstResponder(responder)
    }

    // MARK: Drag out

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let r = rows[row]
        guard r.kind != .parent else { return nil }
        if let u = r.url { return u as NSURL }
        let type = r.isDir ? UTType.folder.identifier : (UTType(filenameExtension: (r.name as NSString).pathExtension) ?? .data).identifier
        let p = NSFilePromiseProvider(fileType: type, delegate: self)
        p.userInfo = r.archivePath
        return p
    }

    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        ((p.userInfo as? String ?? "file") as NSString).lastPathComponent
    }

    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        // Runs on promiseQueue (background). UI work hops to the main thread.
        var session: ArchiveSession?
        DispatchQueue.main.sync { session = self.currentSession }
        guard let s = session, let path = p.userInfo as? String else { completionHandler(nil); return }
        let parent = (path as NSString).deletingLastPathComponent
        let total: Int64 = s.listing.files.filter { pathMatches($0.path, selection: [path]) }.reduce(0) { $0 + $1.size }
        var sheet: ProgressSheet!
        DispatchQueue.main.sync {
            sheet = ProgressSheet(title: "Extracting from \(s.url.lastPathComponent)")
            if let w = self.window { sheet.show(on: w) }
        }
        do {
            let (summary, pw) = try withPassword(s.password, archive: s.url.lastPathComponent) { pw in
                try ArchiveEngine.extract(s.url, options: ExtractOptions(destination: url.deletingLastPathComponent(), selection: [path],
                                                                         stripPrefix: parent == "." ? "" : parent, overwrite: .ask, password: pw),
                                          totalBytes: total, progress: sheet.progress, ask: askReplace)
            }
            s.password = pw
            DispatchQueue.main.async {
                sheet.close {
                    Log.shared.add("Extracted \(summary.files) file(s) to \(url.deletingLastPathComponent().path)")
                    if !summary.errors.isEmpty {
                        summary.errors.forEach { Log.shared.add($0) }
                        let header = summary.files > 0
                            ? "\(summary.files) file(s) extracted successfully, \(summary.errors.count) error(s):"
                            : "\(summary.errors.count) error(s) while extracting:"
                        self.alert(header + "\n" + summary.errors.prefix(8).joined(separator: "\n"))
                    } else if summary.files == 0 && total > 0 {
                        self.alert("Nothing was extracted from \(s.url.lastPathComponent).")
                    }
                }
            }
            completionHandler(nil)
        } catch {
            DispatchQueue.main.async { sheet.close(); showError(error, in: self.window) }
            completionHandler(error)
        }
    }

    func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { promiseQueue }

    // MARK: Drop in

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if (info.draggingSource as? NSTableView) === table { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        if currentSession != nil { addToCurrentArchive(urls); return true }
        if urls.count == 1, looksLikeArchive(urls[0]) { openArchive(urls[0], returnTo: nil); return true }
        showAddDialog(for: urls)
        return true
    }

    // MARK: Background operations

    func run<T>(_ title: String, work: @escaping (OperationProgress) throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        let sheet = ProgressSheet(title: title)
        var shown = false
        // Avoid flashing a sheet for instant operations.
        let showTimer = DispatchWorkItem { [weak self] in
            guard let w = self?.window else { return }
            shown = true
            sheet.show(on: w)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: showTimer)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work(sheet.progress) }
            DispatchQueue.main.async {
                showTimer.cancel()
                if shown { sheet.close { done(result) } }
                else { done(result) }
            }
        }
    }

    /// Runs `body` with the session's password, asking the user again if the archive wants one.
    private func withPassword<T>(_ initial: String?, archive: String, _ body: (String?) throws -> T) throws -> (T, String?) {
        var pw = initial
        while true {
            do { return (try body(pw), pw) }
            catch ArchiveError.needsPassword {
                guard let p = askPassword(archive) else { throw ArchiveError.cancelled }
                pw = p
            }
            catch ArchiveError.wrongPassword where pw != nil {
                DispatchQueue.main.sync { Log.shared.add("Wrong password for \(archive)") }
                pw = askPassword(archive)
                if pw == nil { throw ArchiveError.wrongPassword }
            }
        }
    }

    private func askPassword(_ archive: String) -> String? {
        var result: String?
        let ask = { result = PasswordDialog.ask(for: archive, window: self.window) }
        if Thread.isMainThread { ask() } else { DispatchQueue.main.sync(execute: ask) }
        return result
    }

    private func askReplace(_ target: URL, _ info: ArchiveEntryInfo) -> OverwriteDecision {
        var d = OverwriteDecision.cancel
        DispatchQueue.main.sync { d = ReplacePrompt.ask(target: target, incoming: info, window: self.window) }
        return d
    }

    private func extractToTemp(session s: ArchiveSession, paths: [String], done: @escaping ([URL]) -> Void) {
        let dest = s.tempDir.appendingPathComponent(UUID().uuidString.prefix(6).description)
        let parents = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        let strip = parents.count == 1 ? parents.first! : ""
        let total = paths.compactMap { s.listing.byPath[$0]?.size }.reduce(0, +)
        run("Extracting from \(s.url.lastPathComponent)", work: { [self] prog -> [URL] in
            let (_, pw) = try withPassword(s.password, archive: s.url.lastPathComponent) { pw in
                try ArchiveEngine.extract(s.url, options: ExtractOptions(destination: dest, selection: paths, stripPrefix: strip, overwrite: .overwrite, password: pw),
                                          totalBytes: total, progress: prog) { _, _ in .replace }
            }
            s.password = pw
            return paths.map { dest.appendingPathComponent(strip.isEmpty ? $0 : String($0.dropFirst(strip.count + 1))) }
        }) { [weak self] r in
            switch r {
            case .success(let urls): done(urls.filter { FileManager.default.fileExists(atPath: $0.path) })
            case .failure(let e): showError(e, in: self?.window)
            }
        }
    }

    // MARK: Commands ▸ Add

    @objc func addFiles(_ sender: Any?) {
        if currentSession != nil {
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.allowsMultipleSelection = true
            p.message = "Select files to add to \(currentSession!.url.lastPathComponent)"
            p.beginSheetModal(for: window!) { [weak self] r in
                if r == .OK { self?.addToCurrentArchive(p.urls) }
            }
            return
        }
        let sel = selectedRows().compactMap { $0.url }
        guard !sel.isEmpty else { alert("No files selected. You need to select files to add"); return }
        showAddDialog(for: sel)
    }

    func showAddDialog(for files: [URL]) {
        let folder = currentFolderURL ?? files[0].deletingLastPathComponent()
        let base = files.count == 1 ? ArchiveFormat.stripArchiveExtension(files[0].deletingPathExtension().lastPathComponent == "" ? files[0].lastPathComponent : (files[0].hasDirectoryPath ? files[0].lastPathComponent : files[0].deletingPathExtension().lastPathComponent))
                                    : (folder.lastPathComponent.isEmpty ? "Archive" : folder.lastPathComponent)
        let defaultURL = folder.appendingPathComponent("\(base).\(Settings.defaultFormat.fileExtension)")
        let dlg = AddDialog(defaultArchive: defaultURL)
        dlg.present(on: window!) { [weak self] ok in
            guard ok, let req = dlg.request, let self else { return }
            self.performAdd(req, files: files, prefix: "", into: nil)
        }
    }

    private func addToCurrentArchive(_ urls: [URL]) {
        guard let s = currentSession else { return }
        guard let fmt = s.listing.writableFormat else { alert(ArchiveError.readOnlyFormat(s.listing.formatName).localizedDescription); return }
        let dlg = AddDialog(defaultArchive: s.url, existingArchive: true)
        dlg.present(on: window!) { [weak self] ok in
            guard ok, var req = dlg.request, let self else { return }
            req.archive = s.url
            req.options.format = fmt
            if req.options.password == nil { req.options.password = s.password }
            self.performAdd(req, files: urls, prefix: self.flatView ? "" : self.archiveFolder, into: s)
        }
    }

    private func performAdd(_ req: AddRequest, files: [URL], prefix: String, into session: ArchiveSession?) {
        let existing = FileManager.default.fileExists(atPath: req.archive.path)
        if existing && ArchiveFormat.detect(req.archive) == nil {
            alert(ArchiveError.readOnlyFormat(req.archive.pathExtension.uppercased()).localizedDescription); return
        }
        if files.contains(where: { $0.standardizedFileURL == req.archive.standardizedFileURL }) {
            alert("Cannot add the archive to itself."); return
        }
        let title = existing ? "Updating archive \(req.archive.lastPathComponent)" : "Creating archive \(req.archive.lastPathComponent)"
        let sourcePassword = session?.password ?? req.options.password
        run(title, work: { [self] prog -> [String] in
            var sources = ArchiveEngine.collect(files, prefix: prefix, excludeMacJunk: req.options.excludeMacJunk)
            if !req.excludeMask.trimmingCharacters(in: .whitespaces).isEmpty {
                sources = sources.filter { item in !item.archivePath.split(separator: "/").contains { matchesMask(String($0), req.excludeMask) } }
            }
            if existing {
                _ = try withPassword(sourcePassword, archive: req.archive.lastPathComponent) { pw in
                    try ArchiveEngine.rewrite(source: req.archive, sourcePassword: pw, destination: req.archive, options: req.options,
                                              add: sources, addMode: req.updateMode, progress: prog)
                }
            } else {
                try ArchiveEngine.create(req.archive, sources: sources, options: req.options, progress: prog)
            }
            var problems: [String] = []
            if req.testAfter {
                let r = try ArchiveEngine.test(req.archive, password: req.options.password, totalBytes: 0, progress: OperationProgress())
                problems = r.errors
            }
            return problems
        }) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let problems):
                Log.shared.add("\(existing ? "Updated" : "Created") \(req.archive.path)")
                if !problems.isEmpty {
                    problems.forEach { Log.shared.add($0) }
                    self.alert("Test found errors in \(req.archive.lastPathComponent):\n" + problems.prefix(10).joined(separator: "\n"))
                } else if req.deleteAfter {
                    NSWorkspace.shared.recycle(files) { _, err in if let err { showError(err, in: self.window) }; self.reload() }
                }
                Settings.remember(req.archive)
                if let s = session { self.reloadSession(s) } else { self.reload(select: req.archive.lastPathComponent) }
            case .failure(let e):
                showError(e, in: self.window)
                if session == nil { self.reload() }
            }
        }
    }

    // MARK: Commands ▸ Extract

    private func defaultDestination(for archive: URL) -> URL {
        let dir = archive.deletingLastPathComponent()
        let isTemp = dir.path.hasPrefix(FileManager.default.temporaryDirectory.path)
        let base = isTemp ? (Settings.lastFolder ?? FileManager.default.homeDirectoryForCurrentUser) : dir
        return Settings.extractToSubfolder ? base.appendingPathComponent(ArchiveFormat.stripArchiveExtension(archive.lastPathComponent)) : base
    }

    @objc func extractTo(_ sender: Any?) { extract(confirm: true) }
    @objc func extractWithoutConfirmation(_ sender: Any?) { extract(confirm: false) }

    private func extract(confirm: Bool) {
        let archives: [URL]
        if let s = currentSession { archives = [s.url] }
        else {
            archives = selectedRows().compactMap { $0.url }.filter { !$0.hasDirectoryPath && looksLikeArchive($0) }
            guard !archives.isEmpty else { alert("No files selected. You need to select files for this operation"); return }
        }
        let defaultDest = archives.count == 1 ? defaultDestination(for: archives[0]) : (currentFolderURL ?? archives[0].deletingLastPathComponent())
        let go: (ExtractRequest) -> Void = { [weak self] req in self?.performExtract(archives, req) }
        if !confirm {
            go(ExtractRequest(destination: defaultDest, update: .replace, overwrite: .ask, keepBroken: false, reveal: Settings.revealAfterExtract))
            return
        }
        let dlg = ExtractDialog(defaultDestination: defaultDest)
        dlg.present(on: window!) { ok in if ok, let r = dlg.request { go(r) } }
    }

    private func performExtract(_ archives: [URL], _ req: ExtractRequest) {
        let session = currentSession
        var selection: [String]? = nil
        var strip = ""
        if let s = session {
            let sel = selectedRows().compactMap { $0.archivePath }
            if !sel.isEmpty {
                selection = sel
                strip = flatView ? "" : archiveFolder
            }
            _ = s
        }
        let title = "Extracting from \(archives.count == 1 ? archives[0].lastPathComponent : "\(archives.count) archives")"
        run(title, work: { [self] prog -> ExtractSummary in
            var total = ExtractSummary()
            for a in archives {
                try prog.check()
                let dest = archives.count > 1 ? req.destination.appendingPathComponent(ArchiveFormat.stripArchiveExtension(a.lastPathComponent)) : req.destination
                let listing = session?.url == a ? session!.listing : try ArchiveEngine.list(a, password: defaultPassword, progress: prog)
                let bytes = listing.files.filter { selection == nil || pathMatches($0.path, selection: selection!) }.reduce(0) { $0 + $1.size }
                let (sum, pw) = try withPassword(session?.password ?? defaultPassword, archive: a.lastPathComponent) { pw in
                    try ArchiveEngine.extract(a, options: ExtractOptions(destination: dest, selection: selection, stripPrefix: strip, update: req.update,
                                                                         overwrite: req.overwrite, keepBroken: req.keepBroken, password: pw),
                                              totalBytes: bytes, progress: prog, ask: askReplace)
                }
                if let s = session, s.url == a { s.password = pw }
                total.files += sum.files; total.folders += sum.folders; total.skipped += sum.skipped
                total.errors += sum.errors; total.written += sum.written
            }
            return total
        }) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let sum):
                Log.shared.add("Extracted \(sum.files) file(s) to \(req.destination.path)")
                if !sum.errors.isEmpty {
                    sum.errors.forEach { Log.shared.add($0) }
                    let header = sum.files > 0
                        ? "\(sum.files) file(s) extracted successfully, \(sum.errors.count) error(s):"
                        : "\(sum.errors.count) error(s) while extracting:"
                    self.alert(header + "\n" + sum.errors.prefix(8).joined(separator: "\n"))
                }
                if req.reveal { NSWorkspace.shared.activateFileViewerSelecting(sum.written.isEmpty ? [req.destination] : Array(sum.written.prefix(50))) }
                if session == nil { self.reload(keepSelection: true) }
            case .failure(let e):
                showError(e, in: self.window)
            }
        }
    }

    // MARK: Commands ▸ Test

    @objc func testArchive(_ sender: Any?) {
        let archives: [URL]
        if let s = currentSession { archives = [s.url] }
        else {
            archives = selectedRows().compactMap { $0.url }.filter { looksLikeArchive($0) }
            guard !archives.isEmpty else { alert("No files selected. You need to select files for this operation"); return }
        }
        let session = currentSession
        run("Testing \(archives.count == 1 ? archives[0].lastPathComponent : "archives")", work: { [self] prog -> (Int, [String]) in
            var files = 0
            var errors: [String] = []
            for a in archives {
                let total = (session?.url == a ? session!.listing : try ArchiveEngine.list(a, progress: prog)).totalSize
                let (r, pw) = try withPassword(session?.password ?? defaultPassword, archive: a.lastPathComponent) { pw in
                    try ArchiveEngine.test(a, password: pw, totalBytes: total, progress: prog)
                }
                if let s = session, s.url == a { s.password = pw }
                files += r.files
                errors += r.errors.map { "\(a.lastPathComponent): \($0)" }
            }
            return (files, errors)
        }) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let (files, errors)):
                if errors.isEmpty {
                    Log.shared.add("Tested \(files) file(s): no errors")
                    let a = NSAlert()
                    a.messageText = "Testing archives"
                    a.informativeText = "No errors found in tested archives.\n\(files) file(s) tested."
                    a.icon = NSImage(systemSymbolName: "checkmark.seal.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 40, weight: .regular).applying(.init(paletteColors: [.white, .systemGreen])))
                    a.beginSheetModal(for: self.window!)
                } else {
                    errors.forEach { Log.shared.add($0) }
                    self.alert("Errors found in tested archives:\n" + errors.prefix(10).joined(separator: "\n"))
                }
            case .failure(let e): showError(e, in: self.window)
            }
        }
    }

    // MARK: Commands ▸ View (Quick Look)

    @objc func viewFile(_ sender: Any?) {
        let sel = selectedRows().filter { $0.kind == .file }
        guard !sel.isEmpty else { return }
        if let s = currentSession {
            extractToTemp(session: s, paths: sel.compactMap { $0.archivePath }) { [weak self] urls in self?.showPreview(urls) }
        } else {
            showPreview(sel.compactMap { $0.url })
        }
    }

    private func showPreview(_ urls: [URL]) {
        previewURLs = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self; panel.delegate = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { previewURLs[index] as NSURL }

    // MARK: Commands ▸ Delete / Rename

    @objc func deleteFiles(_ sender: Any?) {
        let sel = selectedRows()
        guard !sel.isEmpty else { alert("No files or folders selected. You need to select them for this operation"); return }
        let what = sel.count == 1 ? "\"\(sel[0].name)\"" : "\(sel.count) items"
        if let s = currentSession {
            guard let fmt = s.listing.writableFormat else { alert(ArchiveError.readOnlyFormat(s.listing.formatName).localizedDescription); return }
            let paths = sel.compactMap { $0.archivePath }
            confirm("Delete from archive", "Do you wish to delete \(what) from \(s.url.lastPathComponent)?", ok: "Delete", in: window!) { [weak self] in
                guard let self else { return }
                self.run("Deleting from \(s.url.lastPathComponent)", work: { [self] prog in
                    let (_, pw) = try self.withPassword(s.password, archive: s.url.lastPathComponent) { pw in
                        try ArchiveEngine.rewrite(source: s.url, sourcePassword: pw, destination: s.url,
                                                  options: CreateOptions(format: fmt, level: Settings.defaultLevel, password: pw),
                                                  keep: { !pathMatches($0, selection: paths) }, progress: prog)
                    }
                    s.password = pw
                }) { r in
                    if case .failure(let e) = r { showError(e, in: self.window) }
                    self.reloadSession(s)
                }
            }
        } else {
            let urls = sel.compactMap { $0.url }
            confirm("Delete", "Do you wish to move \(what) to the Trash?", ok: "Move to Trash", in: window!) { [weak self] in
                NSWorkspace.shared.recycle(urls) { _, err in
                    if let err { showError(err, in: self?.window) }
                    self?.reload()
                }
            }
        }
    }

    @objc func renameFile(_ sender: Any?) {
        guard let r = selectedRows().first else { return }
        guard let newName = prompt("Rename", "New name for \"\(r.name)\"", value: (r.name as NSString).lastPathComponent, window: window),
              !newName.isEmpty, newName != r.name, !newName.contains("/") else { return }
        if let s = currentSession, let old = r.archivePath {
            guard let fmt = s.listing.writableFormat else { alert(ArchiveError.readOnlyFormat(s.listing.formatName).localizedDescription); return }
            let parent = (old as NSString).deletingLastPathComponent
            let new = parent.isEmpty ? newName : parent + "/" + newName
            if s.listing.byPath[new] != nil { alert("\(newName) already exists"); return }
            run("Updating archive \(s.url.lastPathComponent)", work: { [self] prog in
                let (_, pw) = try withPassword(s.password, archive: s.url.lastPathComponent) { pw in
                    try ArchiveEngine.rewrite(source: s.url, sourcePassword: pw, destination: s.url,
                                              options: CreateOptions(format: fmt, level: Settings.defaultLevel, password: pw),
                                              rename: { p in p == old ? new : (p.hasPrefix(old + "/") ? new + p.dropFirst(old.count) : p) }, progress: prog)
                }
                s.password = pw
            }) { [weak self] res in
                if case .failure(let e) = res { showError(e, in: self?.window) }
                self?.reloadSession(s, select: newName)
            }
        } else if let u = r.url {
            do {
                try FileManager.default.moveItem(at: u, to: u.deletingLastPathComponent().appendingPathComponent(newName))
                reload(select: newName)
            } catch { showError(ArchiveError.message("Cannot rename \(r.name) to \(newName): \(error.localizedDescription)"), in: window) }
        }
    }

    // MARK: Tools

    @objc func wizard(_ sender: Any?) {
        let dlg = WizardDialog()
        dlg.present(on: window!) { [weak self] ok in
            guard ok, let self else { return }
            let p = NSOpenPanel()
            switch dlg.choice {
            case .unpack:
                p.message = "Select the archive to unpack"
                p.beginSheetModal(for: self.window!) { r in
                    guard r == .OK, let u = p.url else { return }
                    self.navigate(.disk(u.deletingLastPathComponent()), select: u.lastPathComponent)
                    self.extract(confirm: true)
                }
            case .create:
                p.message = "Select files and folders to archive"
                p.canChooseDirectories = true
                p.allowsMultipleSelection = true
                p.beginSheetModal(for: self.window!) { r in
                    guard r == .OK, !p.urls.isEmpty else { return }
                    self.navigate(.disk(p.urls[0].deletingLastPathComponent()))
                    self.showAddDialog(for: p.urls)
                }
            case .addExisting:
                p.message = "Select the archive to add files to"
                p.allowedContentTypes = ["zip", "7z", "tar", "gz", "tgz", "bz2", "xz"].compactMap { UTType(filenameExtension: $0) }
                p.beginSheetModal(for: self.window!) { r in
                    guard r == .OK, let u = p.url else { return }
                    self.openArchive(u, returnTo: nil) { self.addFiles(nil) }
                }
            }
        }
    }

    @objc func showInfo(_ sender: Any?) {
        if let s = currentSession { InfoPanel(listing: s.listing).present(on: window!) { _ in }; return }
        let sel = selectedRows()
        if sel.count == 1, let u = sel[0].url, looksLikeArchive(u) {
            run("Reading archive \(u.lastPathComponent)", work: { _ in try ArchiveEngine.list(u, password: self.defaultPassword) }) { [weak self] r in
                guard let self else { return }
                switch r {
                case .success(let l): InfoPanel(listing: l).present(on: self.window!) { _ in }
                case .failure(let e): showError(e, in: self.window)
                }
            }
            return
        }
        let targets = sel.isEmpty ? [currentFolderURL].compactMap { $0 } : sel.compactMap { $0.url }
        run("Calculating size", work: { prog -> (Int, Int, Int64) in
            var files = 0, folders = 0
            var bytes: Int64 = 0
            for t in targets {
                let items = ArchiveEngine.collect([t], prefix: "", excludeMacJunk: false)
                for i in items { try prog.check(); if i.isDirectory { folders += 1 } else { files += 1; bytes += i.size } }
            }
            return (files, folders, bytes)
        }) { [weak self] r in
            guard let self, case .success(let (files, folders, bytes)) = r else { return }
            let a = NSAlert()
            a.messageText = targets.count == 1 ? targets[0].lastPathComponent : "\(targets.count) items"
            a.informativeText = "Total folders: \(Fmt.bytes(Int64(folders)))\nTotal files: \(Fmt.bytes(Int64(files)))\nTotal size: \(Fmt.bytes(bytes)) bytes (\(Fmt.human(bytes)))"
            a.icon = targets.count == 1 ? NSWorkspace.shared.icon(forFile: targets[0].path) : nil
            a.beginSheetModal(for: self.window!)
        }
    }

    @objc func findFiles(_ sender: Any?) {
        let scope: String
        switch location {
        case .disk(let u): scope = u.path
        case .archive(let s, let f): scope = s.url.lastPathComponent + (f.isEmpty ? "" : "/" + f)
        }
        let dlg = FindDialog(scope: scope)
        dlg.present(on: window!) { [weak self] ok in
            guard ok, let self else { return }
            let mask = dlg.maskField.stringValue.isEmpty ? "*" : dlg.maskField.stringValue
            let text = dlg.textField.stringValue
            let deep = dlg.subfolders.state == .on
            let matchCase = dlg.caseSensitive.state == .on
            let loc = self.location
            func nameOK(_ n: String) -> Bool {
                guard matchesMask(n, mask) else { return false }
                if text.isEmpty { return true }
                return matchCase ? n.contains(text) : n.localizedCaseInsensitiveContains(text)
            }
            self.run("Finding files", work: { prog -> [FindResultsWindow.Hit] in
                var hits: [FindResultsWindow.Hit] = []
                switch loc {
                case .disk(let root):
                    let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
                    var opts: FileManager.DirectoryEnumerationOptions = []
                    if !Settings.showHidden { opts.insert(.skipsHiddenFiles) }
                    if !deep { opts.insert(.skipsSubdirectoryDescendants) }
                    if let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: opts) {
                        for case let u as URL in en {
                            try prog.check()
                            if hits.count >= 5000 { break }
                            guard nameOK(u.lastPathComponent) else { continue }
                            let v = try? u.resourceValues(forKeys: keys)
                            let rel = String(u.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            hits.append(.init(display: rel, folder: u.deletingLastPathComponent().path, name: u.lastPathComponent,
                                              size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate))
                        }
                    }
                case .archive(let s, let folder):
                    for e in s.listing.entries where !e.implicit || e.isDirectory {
                        let parent = e.parent == "." ? "" : e.parent
                        guard folder.isEmpty || e.path.hasPrefix(folder + "/") else { continue }
                        if !deep && parent != folder { continue }
                        guard nameOK(e.name) else { continue }
                        hits.append(.init(display: e.path, folder: parent, name: e.name, size: e.size, modified: e.modified))
                    }
                }
                return hits
            }) { [weak self] r in
                guard let self, case .success(let hits) = r else { return }
                let w = FindResultsWindow(title: "Search results: \(mask)", hits: hits)
                w.onOpen = { [weak self] hit in
                    guard let self else { return }
                    switch loc {
                    case .disk: self.navigate(.disk(URL(fileURLWithPath: hit.folder)), select: hit.name)
                    case .archive(let s, _): self.flatView = false; self.navigate(.archive(s, hit.folder), select: hit.name)
                    }
                    self.window?.makeKeyAndOrderFront(nil)
                }
                w.showWindow(nil)
                w.window?.center()
            }
        }
    }

    @objc func convertArchive(_ sender: Any?) {
        let source: URL
        if let s = currentSession { source = s.url }
        else {
            guard let u = selectedRows().compactMap({ $0.url }).first(where: { looksLikeArchive($0) }) else {
                alert("No archives found in selected files and folders"); return
            }
            source = u
        }
        let a = NSAlert()
        a.messageText = "Convert archives"
        a.informativeText = "Convert \(source.lastPathComponent) to:"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 26))
        for f in ArchiveFormat.allCases { popup.addItem(withTitle: f.displayName) }
        popup.selectItem(at: ArchiveFormat.allCases.firstIndex(of: Settings.defaultFormat == ArchiveFormat.detect(source) ? .sevenZip : Settings.defaultFormat) ?? 0)
        a.accessoryView = popup
        a.addButton(withTitle: "Convert")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            let fmt = ArchiveFormat.allCases[popup.indexOfSelectedItem]
            let dest = uniqueURL(for: source.deletingLastPathComponent().appendingPathComponent(fmt.archiveName(for: source.lastPathComponent)))
            let session = self.currentSession
            self.run("Converting \(source.lastPathComponent)", work: { [self] prog in
                _ = try self.withPassword(session?.password ?? self.defaultPassword, archive: source.lastPathComponent) { pw in
                    try ArchiveEngine.rewrite(source: source, sourcePassword: pw, destination: dest,
                                              options: CreateOptions(format: fmt, level: Settings.defaultLevel, password: fmt.supportsPassword ? pw : nil), progress: prog)
                }
            }) { r in
                switch r {
                case .success:
                    Log.shared.add("Converted \(source.lastPathComponent) to \(dest.lastPathComponent)")
                    if session == nil { self.reload(select: dest.lastPathComponent) }
                    else { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
                case .failure(let e): showError(e, in: self.window)
                }
            }
        }
    }

    @objc func repairArchive(_ sender: Any?) {
        let source: URL
        if let s = currentSession { source = s.url }
        else {
            guard let u = selectedRows().compactMap({ $0.url }).first(where: { !$0.hasDirectoryPath && looksLikeArchive($0) }) else {
                alert("No archives found in selected files and folders"); return
            }
            source = u
        }
        let session = currentSession
        let dlg = RepairDialog(archive: source)
        dlg.present(on: window!) { [weak self] ok in
            guard ok, let req = dlg.request, let self else { return }
            self.run("Repairing \(source.lastPathComponent)", work: { [self] prog -> RepairResult in
                let (res, pw) = try self.withPassword(session?.password ?? self.defaultPassword, archive: source.lastPathComponent) { pw in
                    try ArchiveEngine.repair(source: source, destinationFolder: req.destinationFolder, treatAs: req.treatAs,
                                             password: pw, keepBroken: req.keepBroken, progress: prog)
                }
                if let s = session, s.url == source { s.password = pw }
                return res
            }) { [weak self] r in
                guard let self else { return }
                switch r {
                case .success(let res):
                    Log.shared.add("Repaired \(source.lastPathComponent) -> \(res.outputURL.path) (\(res.recoveredFiles) file(s))")
                    res.errors.forEach { Log.shared.add($0) }
                    if session == nil, self.currentFolderURL?.path == req.destinationFolder.path {
                        self.reload(select: res.outputURL.lastPathComponent)
                    } else {
                        NSWorkspace.shared.activateFileViewerSelecting([res.outputURL])
                    }
                    var msg = "Repaired archive saved to:\n\(res.outputURL.lastPathComponent)\n\nRecovered \(res.recoveredFiles) file(s)."
                    if !res.usedNativeRAR && (req.treatAs == .rar || (req.treatAs == .auto && UnrarBackend.handles(source))) {
                        msg += "\n(Salvaged readable files into a new ZIP archive; RAR recovery-record repair requires RARLAB's rar CLI.)"
                    }
                    if !res.errors.isEmpty {
                        msg += "\n\n\(res.errors.count) error(s) in damaged entries:\n" + res.errors.prefix(6).joined(separator: "\n")
                    }
                    self.alert(msg)
                case .failure(let e):
                    showError(e, in: self.window)
                }
            }
        }
    }

    @objc func generateReport(_ sender: Any?) {
        var lines: [String] = []
        let pad: (String, Int) -> String = { s, n in s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }
        switch location {
        case .archive(let s, _):
            let l = s.listing
            lines.append("UnZip report for \(s.url.path)")
            lines.append("Format: \(([l.formatName] + l.filterNames).joined(separator: " + "))    Files: \(l.files.count)    Folders: \(l.folders.count)")
            lines.append("")
            lines.append("\(pad("Size", 15)) \(pad("Packed", 15))  \(pad("CRC32", 8))  \(pad("Modified", 18))  Name")
            lines.append(String(repeating: "-", count: 90))
            for e in l.entries.sorted(by: { $0.path < $1.path }) where !e.isDirectory {
                lines.append("\(pad(Fmt.bytes(e.size), 15)) \(pad(e.packed.map(Fmt.bytes) ?? "", 15))  \(pad(Fmt.crc(e.crc), 8))  \(pad(Fmt.date(e.modified), 18))  \(e.path)\(e.encrypted ? " *" : "")")
            }
            lines.append(String(repeating: "-", count: 90))
            lines.append("\(pad(Fmt.bytes(l.totalSize), 15)) \(pad(l.packedSize.map(Fmt.bytes) ?? "", 15))  Total \(l.files.count) files")
        case .disk(let u):
            lines.append("UnZip report for \(u.path)")
            lines.append("")
            for r in rows where r.kind != .parent {
                lines.append("\(pad(r.size.map(Fmt.bytes) ?? "<DIR>", 15))  \(pad(Fmt.date(r.modified), 18))  \(r.name)")
            }
        }
        let p = NSSavePanel()
        p.nameFieldStringValue = "Report.txt"
        p.allowedContentTypes = [.plainText]
        p.beginSheetModal(for: window!) { r in
            guard r == .OK, let u = p.url else { return }
            do { try lines.joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8); NSWorkspace.shared.open(u) }
            catch { showError(error, in: self.window) }
        }
    }

    // MARK: File menu

    @objc func openDocument(_ sender: Any?) {
        let p = NSOpenPanel()
        p.message = "Open archive"
        p.canChooseDirectories = false
        p.beginSheetModal(for: window!) { [weak self] r in if r == .OK, let u = p.url { self?.openArchive(u, returnTo: nil) } }
    }

    @objc func saveArchiveCopy(_ sender: Any?) {
        guard let s = currentSession else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = s.url.lastPathComponent
        p.beginSheetModal(for: window!) { r in
            guard r == .OK, let u = p.url else { return }
            do {
                if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
                try FileManager.default.copyItem(at: s.url, to: u)
            } catch { showError(error, in: self.window) }
        }
    }

    @objc func changeDrive(_ sender: Any?) { navigate(.disk(URL(fileURLWithPath: "/Volumes"))) }

    @objc func setDefaultPassword(_ sender: Any?) {
        let dlg = PasswordDialog(confirm: false)
        dlg.present(on: window!) { [weak self] ok in
            guard ok else { return }
            self?.defaultPassword = dlg.password.isEmpty ? nil : dlg.password
            if let s = self?.currentSession, !dlg.password.isEmpty { s.password = dlg.password }
        }
    }

    @objc func copy(_ sender: Any?) {
        let sel = selectedRows()
        guard !sel.isEmpty else { return }
        if let s = currentSession {
            extractToTemp(session: s, paths: sel.compactMap { $0.archivePath }) { urls in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(urls as [NSURL])
            }
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(sel.compactMap { $0.url } as [NSURL])
        }
    }

    @objc func paste(_ sender: Any?) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { NSSound.beep(); return }
        if currentSession != nil { addToCurrentArchive(urls); return }
        guard let folder = currentFolderURL else { return }
        for u in urls {
            let dest = uniqueURL(for: folder.appendingPathComponent(u.lastPathComponent))
            do { try FileManager.default.copyItem(at: u, to: dest) } catch { showError(error, in: window); break }
        }
        reload(select: urls.last?.lastPathComponent)
    }

    @objc func copyFullNames(_ sender: Any?) {
        let names: [String] = selectedRows().map { r in
            if let u = r.url { return u.path }
            if let s = currentSession, let p = r.archivePath { return s.url.path + "/" + p }
            return r.name
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
    }

    @objc override func selectAll(_ sender: Any?) {
        setSelectedIndices(IndexSet(rows.indices.filter { rows[$0].kind != .parent }))
    }

    @objc func selectGroup(_ sender: Any?) {
        guard let mask = prompt("Select group", "Enter a file mask to select", value: "*.*", window: window) else { return }
        let idx = IndexSet(rows.indices.filter { rows[$0].kind != .parent && matchesMask(rows[$0].name, mask) })
        setSelectedIndices(idx, byExtending: true)
    }

    @objc func deselectGroup(_ sender: Any?) {
        guard let mask = prompt("Deselect group", "Enter a file mask to deselect", value: "*.*", window: window) else { return }
        let remaining = IndexSet(currentSelectedIndices().filter { $0 < rows.count && !matchesMask(rows[$0].name, mask) })
        setSelectedIndices(remaining)
    }

    @objc func invertSelection(_ sender: Any?) {
        let cur = currentSelectedIndices()
        setSelectedIndices(IndexSet(rows.indices.filter { rows[$0].kind != .parent && !cur.contains($0) }))
    }

    // MARK: Favorites

    @objc func addToFavorites(_ sender: Any?) {
        let key: String
        switch location {
        case .disk(let u): key = u.path
        case .archive(let s, let f): key = f.isEmpty ? s.url.path : s.url.path + "\u{1}" + f
        }
        var favs = Settings.favorites
        if !favs.contains(key) { favs.append(key); Settings.favorites = favs }
    }

    @objc func organizeFavorites(_ sender: Any?) { FavoritesWindow().present(on: window!) { _ in } }

    func openFavorite(_ key: String) {
        let parts = key.components(separatedBy: "\u{1}")
        let url = URL(fileURLWithPath: parts[0])
        if parts.count > 1 { openArchive(url, returnTo: nil, folder: parts[1]) } else { open(url) }
    }

    @objc func openHistoryItem(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? String { open(URL(fileURLWithPath: p)) }
    }

    // MARK: Options

    @objc func toggleFlatView(_ sender: Any?) {
        flatView.toggle()
        reload()
    }

    @objc func toggleFolderTree(_ sender: Any?) {
        treeScroll.isHidden.toggle()
        UserDefaults.standard.set(!treeScroll.isHidden, forKey: "showTree")
        split.adjustSubviews()
        if !treeScroll.isHidden {
            split.setPosition(220, ofDividerAt: 0)
            rebuildTree()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let inArchive = currentSession != nil
        let hasSel = !selectedRows().isEmpty
        switch item.action {
        case #selector(selectViewMode(_:)):
            if let raw = item.representedObject as? String, let mode = FileViewMode(rawValue: raw) {
                item.state = viewMode == mode ? .on : .off
            }
            return true
        case #selector(toggleFlatView(_:)): item.state = flatView ? .on : .off; return inArchive
        case #selector(toggleFolderTree(_:)): item.state = treeScroll.isHidden ? .off : .on; return true
        case #selector(saveArchiveCopy(_:)): return inArchive
        case #selector(deleteFiles(_:)), #selector(renameFile(_:)), #selector(copy(_:)), #selector(copyFullNames(_:)), #selector(viewFile(_:)): return hasSel
        case #selector(extractTo(_:)), #selector(extractWithoutConfirmation(_:)), #selector(testArchive(_:)), #selector(convertArchive(_:)), #selector(repairArchive(_:)): return inArchive || hasSel
        case #selector(paste(_:)): return NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        default: return true
        }
    }

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        let items: [(String, Selector)] = currentSession != nil
            ? [("View file", #selector(viewFile(_:))), ("Extract to the specified folder…", #selector(extractTo(_:))), ("Extract without confirmation", #selector(extractWithoutConfirmation(_:))),
               ("-", #selector(goUp(_:))), ("Add files to archive…", #selector(addFiles(_:))), ("Delete files", #selector(deleteFiles(_:))), ("Rename", #selector(renameFile(_:))),
               ("-", #selector(goUp(_:))), ("Copy files to clipboard", #selector(copy(_:))), ("Show information", #selector(showInfo(_:)))]
            : [("Add files to archive…", #selector(addFiles(_:))), ("Extract to the specified folder…", #selector(extractTo(_:))), ("Extract here", #selector(extractWithoutConfirmation(_:))),
               ("Test archived files", #selector(testArchive(_:))), ("Repair archive…", #selector(repairArchive(_:))), ("-", #selector(goUp(_:))), ("View file", #selector(viewFile(_:))), ("Rename", #selector(renameFile(_:))),
               ("Move to Trash", #selector(deleteFiles(_:))), ("-", #selector(goUp(_:))), ("Copy", #selector(copy(_:))), ("Show information", #selector(showInfo(_:)))]
        for (t, s) in items {
            if t == "-" { m.addItem(.separator()); continue }
            let i = NSMenuItem(title: t, action: s, keyEquivalent: "")
            i.target = self
            m.addItem(i)
        }
        m.addItem(.separator())
        let viewMenu = NSMenu()
        for mode in FileViewMode.allCases {
            let vi = NSMenuItem(title: mode.title, action: #selector(selectViewMode(_:)), keyEquivalent: "")
            vi.target = self
            vi.representedObject = mode.rawValue
            vi.state = viewMode == mode ? .on : .off
            viewMenu.addItem(vi)
        }
        let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        viewItem.submenu = viewMenu
        m.addItem(viewItem)
        return m
    }

    func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = "UnZip"
        a.informativeText = text
        a.beginSheetModal(for: window!)
    }

    // MARK: Folder tree pane

    final class ArchiveTreeNode {
        let session: ArchiveSession
        let path: String
        let title: String
        init(session: ArchiveSession, path: String, title: String) { self.session = session; self.path = path; self.title = title }
        lazy var children: [ArchiveTreeNode] = (session.listing.children[path] ?? []).filter { $0.isDirectory }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { ArchiveTreeNode(session: session, path: $0.path, title: $0.name) }
    }

    private func rebuildTree() {
        guard !treeScroll.isHidden else { return }
        switch location {
        case .disk(let u):
            var roots: [FolderNode] = [FolderNode(url: Settings.downloadsFolder, title: "Downloads"),
                                       FolderNode(url: FileManager.default.homeDirectoryForCurrentUser, title: "Home")]
            for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey], options: [.skipHiddenVolumes]) ?? [] {
                roots.append(FolderNode(url: v, title: ((try? v.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? nil) ?? v.path))
            }
            treeRoots = roots
            tree.reloadData()
            // Expand down to the current folder.
            guard var node = roots.filter({ u.path.hasPrefix($0.url.path) }).max(by: { $0.url.path.count < $1.url.path.count }) else { return }
            tree.expandItem(node)
            for comp in u.path.dropFirst(node.url.path.count).split(separator: "/") {
                guard let c = node.children.first(where: { $0.url.lastPathComponent == comp }) else { break }
                tree.expandItem(node)
                node = c
            }
            let row = tree.row(forItem: node)
            if row >= 0 { tree.selectRowIndexes([row], byExtendingSelection: false); tree.scrollRowToVisible(row) }
        case .archive(let s, let folder):
            let root = ArchiveTreeNode(session: s, path: "", title: s.url.lastPathComponent)
            treeRoots = [root]
            tree.reloadData()
            tree.expandItem(root)
            var node = root
            for comp in folder.split(separator: "/") {
                guard let c = node.children.first(where: { $0.title == comp }) else { break }
                tree.expandItem(node)
                node = c
            }
            let row = tree.row(forItem: node)
            if row >= 0 { tree.selectRowIndexes([row], byExtendingSelection: false); tree.scrollRowToVisible(row) }
        }
    }

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let f = item as? FolderNode { return f.children.count }
        if let a = item as? ArchiveTreeNode { return a.children.count }
        return treeRoots.count
    }
    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let f = item as? FolderNode { return f.children[index] }
        if let a = item as? ArchiveTreeNode { return a.children[index] }
        return treeRoots[index]
    }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if let a = item as? ArchiveTreeNode { return !a.children.isEmpty }
        return true
    }
    func outlineView(_ o: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = makeCell(.init("treecell"), withImage: true)
        if let f = item as? FolderNode {
            cell.textField?.stringValue = f.title
            cell.imageView?.image = NSWorkspace.shared.icon(forFile: f.url.path)
        } else if let a = item as? ArchiveTreeNode {
            cell.textField?.stringValue = a.title
            cell.imageView?.image = a.path.isEmpty ? NSWorkspace.shared.icon(forFile: a.session.url.path) : Icons.folder
        }
        return cell
    }
    func outlineViewSelectionDidChange(_ notification: Notification) {
        let item = tree.item(atRow: tree.selectedRow)
        if let f = item as? FolderNode, currentFolderURL?.path != f.url.path {
            location = .disk(f.url); reload()
        } else if let a = item as? ArchiveTreeNode, archiveFolder != a.path || currentSession !== a.session {
            location = .archive(a.session, a.path); reload()
        }
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        if let s = currentSession { s.cleanup() }
        MainWindowController.all.removeAll { $0 === self }
    }
}
