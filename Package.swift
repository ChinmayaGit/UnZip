// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "UnZip",
    platforms: [.macOS(.v13)],
    targets: [
        // Thin declarations for the libarchive that ships with macOS (/usr/lib/libarchive.dylib).
        .target(
            name: "CArchive",
            path: "Sources/CArchive",
            linkerSettings: [.linkedLibrary("archive")]
        ),
        .executableTarget(
            name: "UnZip",
            dependencies: ["CArchive"],
            path: "Sources/UnZip",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
    ]
)
