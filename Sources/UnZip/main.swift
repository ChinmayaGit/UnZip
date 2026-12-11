import AppKit

// libarchive converts entry names using the C locale; make it UTF-8 aware.
setlocale(LC_ALL, "en_US.UTF-8")

if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
    exit(SelfTest.run(Array(CommandLine.arguments[(i + 1)...])))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
