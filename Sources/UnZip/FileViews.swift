import AppKit
import QuickLookThumbnailing

/// Collection view with Finder-like keyboard navigation, double-click open, and context menu.
final class FileCollectionView: NSCollectionView {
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

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 {
            let pt = convert(event.locationInWindow, from: nil)
            if let ip = indexPathForItem(at: pt) {
                owner?.openSelection(row: ip.item)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: pt), !selectionIndexPaths.contains(ip) {
            selectionIndexPaths = [ip]
            delegate?.collectionView?(self, didSelectItemsAt: [ip])
        }
        return owner?.contextMenu()
    }
}

/// Reusable grid/gallery item showing a file/folder icon (or QuickLook thumbnail) and name.
final class FileGridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileGridItem")

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let selectionBox = NSView()
    private var iconWidthConstraint: NSLayoutConstraint!
    private var iconHeightConstraint: NSLayoutConstraint!
    private var currentToken: UUID?

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true

        selectionBox.wantsLayer = true
        selectionBox.layer?.cornerRadius = 8
        selectionBox.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(selectionBox)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(iconView)

        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: 11)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 2
        nameLabel.cell?.wraps = true
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(nameLabel)

        iconWidthConstraint = iconView.widthAnchor.constraint(equalToConstant: 48)
        iconHeightConstraint = iconView.heightAnchor.constraint(equalToConstant: 48)

        NSLayoutConstraint.activate([
            selectionBox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            selectionBox.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
            selectionBox.topAnchor.constraint(equalTo: root.topAnchor, constant: 2),
            selectionBox.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -2),

            iconView.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            iconView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            iconWidthConstraint,
            iconHeightConstraint,

            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -4),
        ])

        self.view = root
    }

    override var isSelected: Bool {
        didSet { updateSelectionAppearance() }
    }

    private func updateSelectionAppearance() {
        if isSelected {
            selectionBox.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
            selectionBox.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
            selectionBox.layer?.borderWidth = 1
        } else {
            selectionBox.layer?.backgroundColor = NSColor.clear.cgColor
            selectionBox.layer?.borderWidth = 0
        }
    }

    func configure(row: Row, iconSize: CGFloat, singleLine: Bool = false) {
        _ = self.view
        iconWidthConstraint.constant = iconSize
        iconHeightConstraint.constant = iconSize
        nameLabel.stringValue = row.name + (row.encrypted ? "*" : "")
        nameLabel.maximumNumberOfLines = singleLine ? 1 : 2
        nameLabel.cell?.wraps = !singleLine
        let img = (row.icon.copy() as? NSImage) ?? row.icon
        img.size = NSSize(width: iconSize, height: iconSize)
        iconView.image = img
        updateSelectionAppearance()

        let token = UUID()
        currentToken = token
        if row.kind == .file, let url = row.url, iconSize >= 48 {
            let scale = view.window?.backingScaleFactor ?? 2
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: iconSize, height: iconSize),
                                                   scale: scale, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
                guard let self, let rep else { return }
                DispatchQueue.main.async {
                    guard self.currentToken == token else { return }
                    self.iconView.image = rep.nsImage
                }
            }
        }
    }
}

/// Finder-style Gallery view: large preview + metadata on top, horizontal thumbnail strip below.
final class GalleryPaneView: NSView {
    let stripScroll = NSScrollView()
    let strip = FileCollectionView()

    private let previewImage = NSImageView()
    private let titleLabel = label("", bold: true, size: 15)
    private let subtitleLabel = label("", size: 12, color: .secondaryLabelColor)
    private let detailsLabel = label("", size: 12)
    private var previewToken: UUID?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        previewImage.imageScaling = .scaleProportionallyUpOrDown
        previewImage.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        detailsLabel.maximumNumberOfLines = 8
        detailsLabel.cell?.wraps = true
        detailsLabel.isSelectable = true

        let infoStack = vstack([titleLabel, subtitleLabel, detailsLabel], spacing: 6)
        infoStack.alignment = .leading
        infoStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let topContent = hstack([previewImage, infoStack], spacing: 24)
        topContent.alignment = .centerY
        topContent.translatesAutoresizingMaskIntoConstraints = false

        let topHost = NSView()
        topHost.addSubview(topContent)
        NSLayoutConstraint.activate([
            previewImage.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            previewImage.heightAnchor.constraint(lessThanOrEqualToConstant: 240),
            previewImage.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            previewImage.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            topContent.centerYAnchor.constraint(equalTo: topHost.centerYAnchor),
            topContent.leadingAnchor.constraint(greaterThanOrEqualTo: topHost.leadingAnchor, constant: 24),
            topContent.trailingAnchor.constraint(lessThanOrEqualTo: topHost.trailingAnchor, constant: -24),
            topContent.centerXAnchor.constraint(equalTo: topHost.centerXAnchor),
        ])

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = NSSize(width: 96, height: 84)
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        strip.collectionViewLayout = layout
        strip.isSelectable = true
        strip.allowsMultipleSelection = true
        strip.register(FileGridItem.self, forItemWithIdentifier: FileGridItem.identifier)

        stripScroll.documentView = strip
        stripScroll.hasHorizontalScroller = true
        stripScroll.hasVerticalScroller = false
        stripScroll.translatesAutoresizingMaskIntoConstraints = false

        topHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topHost)
        addSubview(divider)
        addSubview(stripScroll)

        NSLayoutConstraint.activate([
            topHost.topAnchor.constraint(equalTo: topAnchor),
            topHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            topHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            topHost.bottomAnchor.constraint(equalTo: divider.topAnchor),

            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: stripScroll.topAnchor),

            stripScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            stripScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stripScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stripScroll.heightAnchor.constraint(equalToConstant: 98),
        ])
    }

    func updatePreview(for row: Row?) {
        guard let row else {
            previewImage.image = nil
            titleLabel.stringValue = "No selection"
            subtitleLabel.stringValue = ""
            detailsLabel.stringValue = ""
            return
        }
        titleLabel.stringValue = row.name + (row.encrypted ? " *" : "")
        subtitleLabel.stringValue = row.kind == .parent ? "Parent folder" : row.type

        var lines: [String] = []
        if let s = row.size { lines.append("Size: \(Fmt.human(s)) (\(Fmt.bytes(s)) bytes)") }
        if let p = row.packed { lines.append("Packed: \(Fmt.human(p)) (\(Fmt.bytes(p)) bytes)") }
        if let m = row.modified { lines.append("Modified: \(Fmt.date(m))") }
        if row.kind == .file, let c = row.crc { lines.append("CRC32: \(Fmt.crc(c))") }
        if row.encrypted { lines.append("Encrypted: Yes") }
        detailsLabel.stringValue = lines.joined(separator: "\n")

        let img = (row.icon.copy() as? NSImage) ?? row.icon
        img.size = NSSize(width: 220, height: 220)
        previewImage.image = img

        let token = UUID()
        previewToken = token
        if row.kind == .file, let url = row.url {
            let scale = window?.backingScaleFactor ?? 2
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 240, height: 240),
                                                   scale: scale, representationTypes: .all)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
                guard let self, let rep else { return }
                DispatchQueue.main.async {
                    guard self.previewToken == token else { return }
                    self.previewImage.image = rep.nsImage
                }
            }
        }
    }
}
