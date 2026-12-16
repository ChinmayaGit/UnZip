import AppKit
import UniformTypeIdentifiers

// MARK: - Formatting

enum Fmt {
    static let bytesFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        return f
    }()
    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static func bytes(_ n: Int64) -> String { bytesFormatter.string(from: NSNumber(value: n)) ?? "\(n)" }
    static func date(_ d: Date?) -> String { d.map { dateFormatter.string(from: $0) } ?? "" }
    static func crc(_ c: UInt32?) -> String { c.map { String(format: "%08X", $0) } ?? "" }
    static func human(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func typeName(forName name: String, isDirectory: Bool) -> String {
        if isDirectory { return "Folder" }
        let ext = (name as NSString).pathExtension
        if ext.isEmpty { return "File" }
        if let t = UTType(filenameExtension: ext), let d = t.localizedDescription { return d }
        return "\(ext.uppercased()) File"
    }

    static func elapsed(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }
}

// MARK: - Icons

enum Icons {
    private static var cache: [String: NSImage] = [:]

    static func forArchiveEntry(name: String, isDirectory: Bool) -> NSImage {
        if isDirectory { return folder }
        let ext = (name as NSString).pathExtension.lowercased()
        if let i = cache[ext] { return i }
        let type = UTType(filenameExtension: ext) ?? .data
        let img = NSWorkspace.shared.icon(for: type)
        cache[ext] = img
        return img
    }

    static var folder: NSImage { NSWorkspace.shared.icon(for: .folder) }

    static var parent: NSImage {
        let img = NSImage(systemSymbolName: "arrowshape.turn.up.left.fill", accessibilityDescription: "Up one level")!
        return img.withSymbolConfiguration(.init(paletteColors: [.systemYellow])) ?? img
    }

    /// Colorful toolbar glyphs (WinRAR-style big buttons, drawn with SF Symbols).
    static func toolbar(_ symbol: String, _ colors: [NSColor]) -> NSImage {
        let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
        let cfg = NSImage.SymbolConfiguration(pointSize: 24, weight: .regular)
            .applying(.init(paletteColors: colors))
        let img = base.withSymbolConfiguration(cfg) ?? base
        img.isTemplate = false
        return img
    }
}

// MARK: - View modes

enum FileViewMode: String, CaseIterable {
    case detailed = "detailed"
    case list = "list"
    case smallIcons = "smallIcons"
    case grid = "grid"
    case largeIcons = "largeIcons"
    case gallery = "gallery"

    var title: String {
        switch self {
        case .detailed: return "Detailed"
        case .list: return "List"
        case .smallIcons: return "Small Icons"
        case .grid: return "Grid"
        case .largeIcons: return "Large Icons"
        case .gallery: return "Gallery"
        }
    }

    var symbolName: String {
        switch self {
        case .detailed: return "tablecells"
        case .list: return "list.bullet"
        case .smallIcons: return "square.grid.4x3.fill"
        case .grid: return "square.grid.2x2"
        case .largeIcons: return "rectangle.grid.1x2"
        case .gallery: return "squares.below.rectangle"
        }
    }

    var isCollectionView: Bool { self == .smallIcons || self == .grid || self == .largeIcons }
}

// MARK: - Settings

enum Settings {
    static let d = UserDefaults.standard
    static var viewMode: FileViewMode {
        get { FileViewMode(rawValue: d.string(forKey: "viewMode") ?? "") ?? .detailed }
        set { d.set(newValue.rawValue, forKey: "viewMode") }
    }
    static var showHidden: Bool { get { d.bool(forKey: "showHidden") } set { d.set(newValue, forKey: "showHidden") } }
    static var excludeMacJunk: Bool {
        get { d.object(forKey: "excludeMacJunk") as? Bool ?? true } set { d.set(newValue, forKey: "excludeMacJunk") }
    }
    static var extractToSubfolder: Bool {
        get { d.object(forKey: "extractToSubfolder") as? Bool ?? true } set { d.set(newValue, forKey: "extractToSubfolder") }
    }
    static var revealAfterExtract: Bool { get { d.bool(forKey: "revealAfterExtract") } set { d.set(newValue, forKey: "revealAfterExtract") } }
    static var defaultFormat: ArchiveFormat {
        get { ArchiveFormat(rawValue: d.string(forKey: "defaultFormat") ?? "") ?? .zip } set { d.set(newValue.rawValue, forKey: "defaultFormat") }
    }
    static var defaultLevel: CompressionLevel {
        get { CompressionLevel(rawValue: d.object(forKey: "defaultLevel") as? Int ?? 6) ?? .normal } set { d.set(newValue.rawValue, forKey: "defaultLevel") }
    }
    static var lastFolder: URL? {
        get { d.string(forKey: "lastFolder").map { URL(fileURLWithPath: $0) } }
        set {
            // Never remember temporary locations (nested archives, previews).
            if let p = newValue?.path, p.hasPrefix(FileManager.default.temporaryDirectory.path) || p.hasPrefix("/private/tmp") || p.hasPrefix("/tmp") { return }
            d.set(newValue?.path, forKey: "lastFolder")
        }
    }
    /// Off by default: every new window starts in Downloads, like WinRAR starts in its default folder.
    static var reopenLastFolder: Bool { get { d.bool(forKey: "reopenLastFolder") } set { d.set(newValue, forKey: "reopenLastFolder") } }

    static var downloadsFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    static var startFolder: URL {
        var isDir: ObjCBool = false
        if reopenLastFolder, let last = lastFolder, FileManager.default.fileExists(atPath: last.path, isDirectory: &isDir), isDir.boolValue { return last }
        return downloadsFolder
    }

    static var history: [String] {
        get { d.stringArray(forKey: "history") ?? [] } set { d.set(Array(newValue.prefix(10)), forKey: "history") }
    }
    static func remember(_ url: URL) {
        var h = history.filter { $0 != url.path }
        h.insert(url.path, at: 0)
        history = h
        NotificationCenter.default.post(name: .historyChanged, object: nil)
    }

    /// Favorites are stored as "path" or "path\u{1}innerFolder" for archive folders.
    static var favorites: [String] {
        get { d.stringArray(forKey: "favorites") ?? [] }
        set { d.set(newValue, forKey: "favorites"); NotificationCenter.default.post(name: .historyChanged, object: nil) }
    }
}

extension Notification.Name {
    static let historyChanged = Notification.Name("UnZipHistoryChanged")
}

// MARK: - Log

final class Log {
    static let shared = Log()
    private(set) var lines: [String] = []
    func add(_ s: String) {
        let stamp = Fmt.dateFormatter.string(from: Date())
        lines.append("\(stamp)  \(s)")
        NotificationCenter.default.post(name: .logChanged, object: nil)
    }
    func clear() { lines.removeAll(); NotificationCenter.default.post(name: .logChanged, object: nil) }
}

extension Notification.Name { static let logChanged = Notification.Name("UnZipLogChanged") }

// MARK: - Small layout helpers

func label(_ s: String, bold: Bool = false, size: CGFloat? = nil, color: NSColor? = nil) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    if let size { l.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size) }
    else if bold { l.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }
    if let color { l.textColor = color }
    return l
}

func button(_ title: String, _ target: AnyObject?, _ action: Selector?) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.bezelStyle = .rounded
    return b
}

func checkbox(_ title: String, _ on: Bool = false) -> NSButton {
    let b = NSButton(checkboxWithTitle: title, target: nil, action: nil)
    b.state = on ? .on : .off
    return b
}

func radio(_ title: String, _ target: AnyObject?, _ action: Selector?) -> NSButton {
    NSButton(radioButtonWithTitle: title, target: target, action: action)
}

/// A titled group box (like a Win32 GROUPBOX): caption above a rounded frame holding a vertical stack.
func groupBox(_ title: String, _ views: [NSView], spacing: CGFloat = 6) -> NSView {
    let container = NSView()
    container.translatesAutoresizingMaskIntoConstraints = false
    let caption = label(title, size: NSFont.smallSystemFontSize, color: .secondaryLabelColor)
    let frame = NSBox()
    frame.boxType = .custom
    frame.titlePosition = .noTitle
    frame.borderColor = .separatorColor
    frame.borderWidth = 1
    frame.cornerRadius = 6
    frame.fillColor = NSColor.labelColor.withAlphaComponent(0.03)
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = spacing
    for v in [caption, frame, stack] as [NSView] {
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
    }
    NSLayoutConstraint.activate([
        caption.topAnchor.constraint(equalTo: container.topAnchor),
        caption.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
        frame.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 3),
        frame.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        frame.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        frame.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        stack.topAnchor.constraint(equalTo: frame.topAnchor, constant: 8),
        stack.leadingAnchor.constraint(equalTo: frame.leadingAnchor, constant: 10),
        stack.trailingAnchor.constraint(lessThanOrEqualTo: frame.trailingAnchor, constant: -10),
        stack.bottomAnchor.constraint(equalTo: frame.bottomAnchor, constant: -8),
        container.widthAnchor.constraint(greaterThanOrEqualTo: stack.widthAnchor, constant: 20),
    ])
    return container
}

func vstack(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .vertical
    s.alignment = alignment
    s.spacing = spacing
    return s
}

func hstack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .horizontal
    s.alignment = .centerY
    s.spacing = spacing
    return s
}

func spacer() -> NSView {
    let v = NSView()
    v.setContentHuggingPriority(.init(1), for: .horizontal)
    v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    return v
}

func showError(_ error: Error, in window: NSWindow?) {
    if case ArchiveError.cancelled = error { return }
    Log.shared.add(error.localizedDescription)
    let a = NSAlert()
    a.alertStyle = .warning
    a.messageText = "UnZip: diagnostic messages"
    a.informativeText = error.localizedDescription
    if let window { a.beginSheetModal(for: window) } else { a.runModal() }
}

func confirm(_ title: String, _ text: String, ok: String = "OK", in window: NSWindow, then: @escaping () -> Void) {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = text
    a.addButton(withTitle: ok)
    a.addButton(withTitle: "Cancel")
    a.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { then() } }
}

/// Simple modal text prompt. Returns nil if cancelled.
func prompt(_ title: String, _ text: String, value: String = "", secure: Bool = false, window: NSWindow?) -> String? {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = text
    a.addButton(withTitle: "OK")
    a.addButton(withTitle: "Cancel")
    let field: NSTextField = secure ? NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
                                    : NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.stringValue = value
    a.accessoryView = field
    a.window.initialFirstResponder = field
    return a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
}

/// fnmatch-style mask matching ("*.txt;*.md").
func matchesMask(_ name: String, _ mask: String) -> Bool {
    let masks = mask.split(whereSeparator: { $0 == ";" || $0 == "," || $0 == " " }).map(String.init)
    if masks.isEmpty { return true }
    return masks.contains { m in
        let pattern = m == "*.*" ? "*" : m
        return fnmatch(pattern.lowercased(), name.lowercased(), 0) == 0
    }
}
