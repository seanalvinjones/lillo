import Foundation

/// Some tests drive the app through the separate `lillo` command, which isn't
/// part of this repository. They only run where that command is on the PATH.
let lilloCommandInstalled = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
    .contains { FileManager.default.isExecutableFile(atPath: $0 + "/lillo") }
