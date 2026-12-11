# UnZip

A native macOS archive manager laid out after the classic WinRAR window: a big toolbar, an address bar, a detailed file list and a status bar. It opens RAR (including RAR 7 and password-protected RAR), ZIP, 7Z, TAR and more, and creates ZIP, 7Z and TAR archives.

Version 1.0.1 · macOS 13 or later · Apple Silicon and Intel

![UnZip browsing a RAR archive](Pics/main-window.png)

## Install

1. Download `UnZip-1.0.1.dmg` and open it.
2. Drag **UnZip** onto the **Applications** folder.
3. Open UnZip from Applications. The first time, macOS may ask to let UnZip access your Downloads folder. Click **Allow**.

### If macOS says UnZip "cannot be opened" or offers "Move to Trash"

This release isn't notarized by Apple yet, so macOS asks for confirmation once:

1. Click **Done**. Don't move it to the Trash.
2. Open **System Settings ▸ Privacy & Security**, scroll down and click **Open Anyway** next to UnZip.

Or run this in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/UnZip.app
```

## Using UnZip

### Open an archive

Double-click an archive inside UnZip, or right-click it in Finder and choose **Open With ▸ UnZip**. You can also make UnZip the default app for archives.

![Open With ▸ UnZip in Finder](Pics/open-with.png)

The window works like a file browser:

- Double-click a folder to go into it. Double-click `..` or press **Backspace** to go up.
- The columns show **Name, Size, Packed, Type, Modified** and **CRC32**. Click a column header to sort by it.
- The status bar shows the size of what's selected and the total for the archive.
- Encrypted files are marked with `*`, and a key icon appears in the status bar.
- Press **Space** to preview the selected file with Quick Look.
- An archive inside an archive opens in place.

### Extract

Click **Extract To** (⌥⌘E) to choose where the files go and how existing files are handled.

![Extraction path and options](Pics/extract-dialog.png)

- **Update mode:** extract and replace files, extract and update files, or freshen existing files only.
- **Overwrite mode:** ask before overwriting, overwrite without asking, skip existing files, or rename automatically.
- **Miscellaneous:** keep broken files, or show the extracted files in Finder.

You can also drag files or folders straight out of the archive into Finder. Every extraction shows its progress and can be paused or cancelled. If the archive has a password, UnZip asks for it.

![Extracting a RAR archive](Pics/extracting.png)

### Create and edit archives

- **Add** (⌥⌘A) packs the selected files into ZIP, 7Z, TAR, TAR.GZ, TAR.BZ2 or TAR.XZ, with compression levels from Store to Best.
  - ZIP archives can be protected with an AES-256 password.
  - Options: delete files after archiving, test the archive when done, and leave out Mac metadata (`.DS_Store`, `__MACOSX`).
- Drop files onto an open ZIP, 7Z or TAR archive to add them.
- **Delete** and **Rename** also work on files inside ZIP, 7Z and TAR archives.
- **Convert** repacks any archive, including RAR, as ZIP, 7Z or TAR.

### Other tools

| Command | What it does |
|---|---|
| **Test** (⌥⌘T) | Checks that every file in the archive is intact |
| **Find** (⌘F) | Finds files by name or pattern, e.g. `*.pdf` |
| **Info** (⌘I) | Shows file counts, sizes, compression ratio, encryption and the archive comment |
| **Wizard** | Step-by-step unpack, create or add |
| **Generate report** (⌥⌘G) | Saves the archive's file list as a text file |
| **Favorites** | Bookmarks folders and archive locations |
| **Folder tree** (⌘T) | Shows a folder tree next to the file list |
| **Flat folders view** (⇧⌘H) | Lists every file in the archive without folders |

**Settings** (⌘,) holds the defaults: show hidden files, reopen the last folder instead of Downloads, default format and compression, and whether to extract into a subfolder named after the archive.

### Supported formats

| | Formats |
|---|---|
| **Open and extract** | RAR, RAR5, RAR 7, encrypted RAR, ZIP, encrypted ZIP, 7Z, TAR, GZ, BZ2, XZ, ISO, CAB, LZH/LHA, ARJ, CPIO, XAR, JAR, APK, EPUB, CBZ, CBR |
| **Create and edit** | ZIP (optionally AES-256 encrypted), 7Z, TAR, TAR.GZ, TAR.BZ2, TAR.XZ |

RAR archives can be opened and extracted but not created or edited, because the RAR compression format is proprietary. Use **Convert** to repack a RAR archive as ZIP or 7Z.

## Build from source

You need Xcode 15 or later (Swift 5.9+). There are no other dependencies.

```bash
./build.sh             # quick local build → build/UnZip.app
./build.sh --install   # build and copy to /Applications
./release.sh           # universal release → dist/UnZip-<version>.dmg, .zip and .sha256
VERSION=1.0.2 ./release.sh
```

`release.sh` signs the app with a **Developer ID Application** certificate if one is in your keychain. It also notarizes the app if you've saved a notary profile, after which the app opens on any Mac without the "Open Anyway" step:

```bash
xcrun notarytool store-credentials unzip-notary --apple-id <apple-id> --team-id <TEAMID> --password <app-specific-password>
NOTARY_PROFILE=unzip-notary ./release.sh
```

Without a Developer ID, the release has a basic (ad-hoc) signature, and people need the one-time **Open Anyway** step above.

### Tests

```bash
swift build -c release
.build/release/UnZip --selftest [archive …]          # creates, lists, tests, extracts and converts every format; also runs on any archives you pass
.build/release/UnZip --snapshot <file|folder> <dir>  # saves the main window and dialogs as PNGs
```

### Project layout

| Path | Contents |
|---|---|
| `Sources/UnZip/` | The app (AppKit): main window, dialogs, menus, archive engine |
| `Sources/CArchive/` | Declarations for the libarchive built into macOS |
| `ThirdParty/unrar/` | Unmodified UnRAR 7.3.2 source from RARLAB, built into `UnZip.app/Contents/Helpers/unrar` |
| `Resources/Info.plist` | Version number and archive file types |
| `scripts/make-icon.swift` | Draws the app icon |
| `Pics/` | Screenshots used in this README |

## How the layout was derived

The WinRAR 7.23 installer (`winrar-x64-723.exe`) was analysed with [REA](https://github.com/morluto/rea):

1. `rea inspect-pe-overlay` found a RAR5 archive appended to the installer program, and `WinRAR.exe` was taken out of it.
2. `rea inspect-pe-resources WinRAR.exe` listed its 379 resources (menus, dialogs, string tables and images) and where each one is stored in the file.
3. Decoding those resources gave:
   - **Menus:** the File / Commands / Tools / Favorites / Options / Help structure.
   - **Toolbar:** the button set (Add, Extract To, Test, View, Delete, Find, Wizard, Info…).
   - **File list:** the columns (Name, Size, Packed, Type, Modified, CRC32).
   - **Status bar:** the wording ("Selected … bytes in N files", "Total N folders and …").
   - **Dialogs:** the Add, Extract and Info layouts and their options.

No WinRAR code, icons or artwork are used. The toolbar icons are Apple's SF Symbols, and the app icon is original.

## Credits and licenses

- Archive formats other than RAR are handled by **libarchive**, which is built into macOS.
- RAR archives are handled by **UnRAR** by Alexander Roshal (freeware). Its full license is in `ThirdParty/unrar/license.txt` and is included in the app as `UnRAR-License.txt`. RARLAB requires this notice:

  > UnRAR source code may be used in any software to handle RAR archives without limitations free of charge, but cannot be used to develop RAR (WinRAR) compatible archiver and to re-create RAR compression algorithm, which is proprietary. Distribution of modified UnRAR source code in separate form or as a part of other software is permitted, provided that full text of this paragraph, starting from "UnRAR source code" words, is included in license, or in documentation if license is not available, and in source code comments of resulting package.

WinRAR is a trademark of win.rar GmbH. UnZip is an independent project and isn't affiliated with RARLAB or win.rar GmbH.
# UnZip
