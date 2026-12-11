import AppKit

/// `UnZip --snapshot <file-or-folder> <outdir>` renders the main window and key dialogs to PNG (for docs/QA).
enum Snapshot {
    static func run(target: URL, out: URL) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let c = MainWindowController(start: target)
        c.showWindow(nil)
        c.window?.setFrame(NSRect(x: 80, y: 80, width: 980, height: 600), display: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if let first = (0..<c.windowRowCount).first(where: { $0 > 0 }) { c.selectForSnapshot(first) }
            save(c.window!, out.appendingPathComponent("main.png"))
            let dialogs: [(String, NSWindowController)] = [
                ("extract.png", ExtractDialog(defaultDestination: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Sample"))),
                ("add.png", AddDialog(defaultArchive: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Archive.zip"))),
                ("wizard.png", WizardDialog()),
            ]
            for (name, d) in dialogs {
                d.window?.layoutIfNeeded()
                d.window?.orderFront(nil)
                save(d.window!, out.appendingPathComponent(name))
            }
            if let s = c.currentSession { let i = InfoPanel(listing: s.listing); i.window?.orderFront(nil); save(i.window!, out.appendingPathComponent("info.png")) }
            exit(0)
        }
    }

    private static func save(_ w: NSWindow, _ url: URL) {
        guard let view = w.contentView?.superview else { return }
        view.layoutSubtreeIfNeeded()
        view.display()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

extension MainWindowController {
    var windowRowCount: Int { numberOfRows(in: NSTableView()) }
    func selectForSnapshot(_ row: Int) {
        (window?.contentView?.subviews.compactMap { $0 as? NSSplitView }.first?.arrangedSubviews.last as? NSScrollView)
            .flatMap { $0.documentView as? NSTableView }?.selectRowIndexes([row], byExtendingSelection: false)
    }
}
