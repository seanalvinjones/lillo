// swift-tools-version: 6.2
import PackageDescription
import Foundation

// The system SQLite on this Mac cannot open a closed WAL library read-only
// without pre-existing sidecars. Use the already-installed newer engine for
// development; the standalone app must bundle it before distribution.
let sqliteLibraryDirectory = ProcessInfo.processInfo.environment["LILLO_SQLITE_LIB_DIR"] ?? "/opt/homebrew/opt/sqlite/lib"
precondition(FileManager.default.fileExists(atPath: sqliteLibraryDirectory + "/libsqlite3.dylib"),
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
            .unsafeFlags(["-L" + sqliteLibraryDirectory]), .linkedLibrary("sqlite3")
        ]),
        .target(name: "LilloOverlay", path: "sources/lillooverlay", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "LilloNative", dependencies: ["LilloCore", "LilloOverlay"], path: "sources/lillonative", resources: [.process("resources")]),
    ],
    swiftLanguageModes: [.v6]
)
