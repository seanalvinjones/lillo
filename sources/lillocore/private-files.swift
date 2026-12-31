import Darwin
import Foundation

/// Recordings, transcripts and notes are readable only by the person who made them.
public enum PrivateFiles {
    /// Call once at launch, before anything is written. Every file and folder the
    /// app or its helpers create afterwards is private, whichever API creates it.
    public static func restrictNewFiles() { _ = umask(0o077) }

    /// Reads a small app-owned file. Links and oversized files are refused.
    static func read(_ path: URL, maximum: Int = 16_000_000) throws -> Data {
        let values = try path.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true,
              (values.fileSize ?? 0) <= maximum else { throw CocoaError(.fileReadCorruptFile) }
        return try Data(contentsOf: path)
    }

    /// Moves one app-owned file to the Trash, or to an isolated folder in tests.
    static func recycle(_ file: URL, into folder: URL?, as prefix: String) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        guard let folder else { _ = try FileManager.default.trashItem(at: file, resultingItemURL: nil); return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent(prefix + file.lastPathComponent))
    }

    /// Helpers get only what macOS needs. Inherited variables could redirect a
    /// model download or load other code, and may hold unrelated secrets.
    static func helperEnvironment(_ inherited: [String: String] = ProcessInfo.processInfo.environment,
                                  adding extra: [String: String] = [:]) -> [String: String] {
        let allowed: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING"]
        return inherited.filter { allowed.contains($0.key) }.merging(extra) { _, new in new }
    }
}
