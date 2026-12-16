import AppKit

/// Menu structure follows the MAIN_MENU resource recovered from WinRAR.exe with REA
/// (File, Commands, Tools, Favorites, Options, Help), adapted to macOS conventions.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var pendingOpen: [URL] = []
    private var launched = false
    private let favoritesMenu = NSMenu(title: "Favorites")
    private let fileMenu = NSMenu(title: "File")
    private var historyMarker: NSMenuItem?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        launched = true
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), args.count > i + 2 {
            Snapshot.run(target: URL(fileURLWithPath: args[i + 1]), out: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if pendingOpen.isEmpty {
            newWindow(nil)
        } else {
            pendingOpen.forEach { MainWindowController(start: $0).showWindow(nil) }
            pendingOpen.removeAll()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else { pendingOpen += urls; return }
        for u in urls {
            // Reuse an idle browsing window if there is one.
            if let w = MainWindowController.all.first(where: { $0.currentSession == nil }) {
                w.open(u); w.showWindow(nil)
            } else {
                MainWindowController(start: u).showWindow(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Actions handled at app level

    @objc func newWindow(_ sender: Any?) {
        let c = MainWindowController(start: nil)
        c.showWindow(nil)
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindow.shared.showWindow(nil) }
    @objc func showLog(_ sender: Any?) { LogWindow.shared.showWindow(nil) }
    @objc func clearLog(_ sender: Any?) { Log.shared.clear() }
    @objc func clearHistory(_ sender: Any?) {
        Settings.history = []
        UserDefaults.standard.removeObject(forKey: "extractHistory")
        NotificationCenter.default.post(name: .historyChanged, object: nil)
    }

    @objc func showHelp(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "UnZip help"
        a.informativeText = """
        • Double-click an archive to browse it; double-click a folder to enter it. Backspace or ".." goes up.
        • Add (⌥⌘A) packs the selected files into ZIP, 7Z or TAR archives. Drop files on the list to add them.
        • Extract To (⌥⌘E) unpacks RAR, RAR5, ZIP, 7Z, TAR, GZ, BZ2, XZ, ISO, CAB, LZH and more.
        • Test (⌥⌘T) checks archive integrity. Space shows a Quick Look preview.
        • Drag files out of an archive straight into Finder.
        • Encrypted files are marked with * and the key icon in the status bar.
        """
        a.runModal()
    }

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "UnZip",
            .credits: NSAttributedString(string: "An archive manager for macOS, laid out after the classic WinRAR interface.\nArchive formats are handled by libarchive.",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11)]),
        ])
    }

    @objc private func openFavorite(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let target = (NSApp.keyWindow?.windowController as? MainWindowController) ?? MainWindowController.all.first ?? { let c = MainWindowController(start: nil); c.showWindow(nil); return c }()
        target.openFavorite(key)
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? String else { return }
        let target = (NSApp.keyWindow?.windowController as? MainWindowController) ?? MainWindowController.all.first
        if let target { target.open(URL(fileURLWithPath: p)) } else { MainWindowController(start: URL(fileURLWithPath: p)).showWindow(nil) }
    }

    // MARK: Dynamic menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === favoritesMenu {
            while menu.items.count > 3 { menu.removeItem(at: 3) }
            for f in Settings.favorites {
                let title = f.replacingOccurrences(of: "\u{1}", with: " ▸ ")
                let i = NSMenuItem(title: (title as NSString).abbreviatingWithTildeInPath, action: #selector(openFavorite(_:)), keyEquivalent: "")
                i.representedObject = f
                i.target = self
                menu.addItem(i)
            }
        } else if menu === fileMenu, let marker = historyMarker {
            // Recent archives sit between the marker and the Close item, like WinRAR's File menu history.
            let start = menu.index(of: marker) + 1
            while menu.items.count > start, menu.items[start].representedObject is String { menu.removeItem(at: start) }
            for (n, p) in Settings.history.prefix(8).enumerated() {
                let i = NSMenuItem(title: "\(n + 1) \((p as NSString).abbreviatingWithTildeInPath)", action: #selector(openRecent(_:)), keyEquivalent: "")
                i.representedObject = p
                i.target = self
                menu.insertItem(i, at: start + n)
            }
        }
    }

    // MARK: Menu construction

    private func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        i.target = target
        return i
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        typealias M = MainWindowController

        // App menu
        let app = NSMenu()
        app.addItem(item("About UnZip", #selector(showAbout(_:)), target: self))
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(showSettings(_:)), ",", target: self))
        app.addItem(.separator())
        let services = NSMenu()
        let servicesItem = item("Services", nil); servicesItem.submenu = services
        NSApp.servicesMenu = services
        app.addItem(servicesItem)
        app.addItem(.separator())
        app.addItem(item("Hide UnZip", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item("Quit UnZip", #selector(NSApplication.terminate(_:)), "q"))
        add(app, "UnZip", to: main)

        // File
        let f = fileMenu
        f.delegate = self
        f.addItem(item("New Window", #selector(newWindow(_:)), "n", target: self))
        f.addItem(item("Open archive…", #selector(M.openDocument(_:)), "o"))
        f.addItem(item("Save archive copy as…", #selector(M.saveArchiveCopy(_:)), "s", [.command, .shift]))
        f.addItem(item("Change drive", #selector(M.changeDrive(_:)), "d"))
        f.addItem(.separator())
        f.addItem(item("Set default password…", #selector(M.setDefaultPassword(_:)), "p"))
        f.addItem(.separator())
        f.addItem(item("Copy files to clipboard", #selector(M.copy(_:)), "c"))
        f.addItem(item("Paste files from clipboard", #selector(M.paste(_:)), "v"))
        f.addItem(item("Copy full names to clipboard", #selector(M.copyFullNames(_:)), "c", [.command, .shift]))
        f.addItem(.separator())
        f.addItem(item("Select all", #selector(M.selectAll(_:)), "a"))
        f.addItem(item("Select group…", #selector(M.selectGroup(_:)), "+", [.command]))
        f.addItem(item("Deselect group…", #selector(M.deselectGroup(_:)), "-", [.command]))
        f.addItem(item("Invert selection", #selector(M.invertSelection(_:)), "*", [.command]))
        f.addItem(.separator())
        let marker = NSMenuItem.separator()
        historyMarker = marker
        f.addItem(marker)
        f.addItem(.separator())
        f.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w"))
        add(f, "File", to: main)

        // Edit (needed for text fields: cut/copy/paste/undo in dialogs)
        let e = NSMenu()
        e.addItem(item("Undo", Selector(("undo:")), "z"))
        e.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        e.addItem(.separator())
        e.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        e.addItem(item("Copy", #selector(NSText.copy(_:)), ""))
        e.addItem(item("Paste", #selector(NSText.paste(_:)), ""))
        e.addItem(item("Select All", #selector(NSText.selectAll(_:)), ""))
        add(e, "Edit", to: main)

        // Commands
        let c = NSMenu()
        c.addItem(item("Add files to archive…", #selector(M.addFiles(_:)), "a", [.command, .option]))
        c.addItem(item("Extract to the specified folder…", #selector(M.extractTo(_:)), "e", [.command, .option]))
        c.addItem(item("Test archived files", #selector(M.testArchive(_:)), "t", [.command, .option]))
        c.addItem(.separator())
        c.addItem(item("View file", #selector(M.viewFile(_:)), "v", [.command, .option]))
        c.addItem(item("Delete files", #selector(M.deleteFiles(_:)), "\u{8}", [.command]))
        c.addItem(item("Rename file…", #selector(M.renameFile(_:)), "r"))
        c.addItem(.separator())
        c.addItem(item("Extract without confirmation", #selector(M.extractWithoutConfirmation(_:)), "w", [.command, .option]))
        add(c, "Commands", to: main)

        // Tools
        let t = NSMenu()
        t.addItem(item("Wizard…", #selector(M.wizard(_:))))
        t.addItem(.separator())
        t.addItem(item("Convert archives…", #selector(M.convertArchive(_:)), "q", [.command, .option]))
        t.addItem(item("Repair archive…", #selector(M.repairArchive(_:)), "r", [.command, .option]))
        t.addItem(.separator())
        t.addItem(item("Find files…", #selector(M.findFiles(_:)), "f"))
        t.addItem(item("Show information", #selector(M.showInfo(_:)), "i"))
        t.addItem(item("Generate report…", #selector(M.generateReport(_:)), "g", [.command, .option]))
        add(t, "Tools", to: main)

        // Favorites
        favoritesMenu.delegate = self
        favoritesMenu.addItem(item("Add to favorites", #selector(M.addToFavorites(_:)), "f", [.command, .control]))
        favoritesMenu.addItem(item("Organize favorites…", #selector(M.organizeFavorites(_:))))
        favoritesMenu.addItem(.separator())
        add(favoritesMenu, "Favorites", to: main)

        // Options
        let o = NSMenu()
        o.addItem(item("Settings…", #selector(showSettings(_:)), "", target: self))
        o.addItem(item("Clear history", #selector(clearHistory(_:)), "", target: self))
        o.addItem(.separator())
        let fl = NSMenu()
        for (idx, mode) in FileViewMode.allCases.enumerated() {
            let mi = item(mode.title, #selector(M.selectViewMode(_:)), "\(idx + 1)")
            mi.representedObject = mode.rawValue
            fl.addItem(mi)
        }
        fl.addItem(.separator())
        fl.addItem(item("Flat folders view", #selector(M.toggleFlatView(_:)), "h", [.command, .shift]))
        fl.addItem(item("Refresh", #selector(M.refresh(_:)), "r", [.command, .shift]))
        let flItem = item("File list", nil); flItem.submenu = fl
        o.addItem(flItem)
        o.addItem(item("Folder tree", #selector(M.toggleFolderTree(_:)), "t"))
        o.addItem(.separator())
        o.addItem(item("View log…", #selector(showLog(_:)), "l", target: self))
        o.addItem(item("Clear log", #selector(clearLog(_:)), "", target: self))
        add(o, "Options", to: main)

        // Window
        let w = NSMenu()
        w.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        w.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        add(w, "Window", to: main)
        NSApp.windowsMenu = w

        // Help
        let h = NSMenu()
        h.addItem(item("UnZip Help", #selector(showHelp(_:)), "?", target: self))
        h.addItem(.separator())
        h.addItem(item("About UnZip", #selector(showAbout(_:)), target: self))
        add(h, "Help", to: main)
        NSApp.helpMenu = h
        return main
    }

    private func add(_ menu: NSMenu, _ title: String, to main: NSMenu) {
        menu.title = title
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.submenu = menu
        main.addItem(i)
    }
}
