// swift-tools-version: 6.2
import PackageDescription
import Foundation

// The system SQLite can't open a closed write-ahead-logging library read-only
// without its sidecar files. Link a current engine straight into the app: with
// no separate library file, macOS can refuse to load any outside code.
let sqliteLibraryDirectory = ProcessInfo.processInfo.environment["LILLO_SQLITE_LIB_DIR"] ?? "/opt/homebrew/opt/sqlite/lib"
precondition(FileManager.default.fileExists(atPath: sqliteLibraryDirectory + "/libsqlite3.a"),
             "A current SQLite library is required. Set LILLO_SQLITE_LIB_DIR to its library directory.")

let package = Package(
    name: "LilloNative",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "LilloNative", targets: ["LilloNative"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", path: "sources/csqlite"),
        .target(name: "LilloCore", dependencies: ["CSQLite"], path: "sources/lillocore", linkerSettings: [
            .unsafeFlags([sqliteLibraryDirectory + "/libsqlite3.a"])
        ]),
        .target(name: "LilloOverlay", path: "sources/lillooverlay", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "LilloNative", dependencies: ["LilloCore", "LilloOverlay"], path: "sources/lillonative", resources: [.process("resources")]),
        .testTarget(name: "LilloCoreTests", dependencies: ["LilloCore", "LilloOverlay", "LilloNative", "CSQLite"], path: "tests/lillocoretests"),
    ],
    swiftLanguageModes: [.v6]
)
