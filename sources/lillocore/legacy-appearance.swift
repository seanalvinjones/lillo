import Foundation
import CSQLite

/// Reads only Lillo's two appearance keys from its packaged Tauri origin.
/// Browser data is never converted, edited, or opened with write access.
public struct LegacyAppearance: Sendable {
    public var theme: String?
    public var opacity: Double?

    public static var productionRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/WebKit/ca.theliminals.lillo.portfolio/WebsiteData/Default")
    }

    public static func read(root: URL) -> Self {
        let empty = Self()
        let manager = FileManager.default
        func directory(_ url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
        guard directory(root), root.resolvingSymlinksInPath().path == root.standardizedFileURL.path else { return empty }
        // WebKit stores top and embedded origins in two hashed directories.
        guard let top = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil), top.count <= 128 else { return empty }
        var candidates: [URL] = []
        let origin = Data([5, 0, 0, 0, 1]) + Data("tauri".utf8)
            + Data([9, 0, 0, 0, 1]) + Data("localhost".utf8) + Data([0])
        for first in top where directory(first) {
            guard let children = try? manager.contentsOfDirectory(at: first, includingPropertiesForKeys: nil), children.count <= 128 else { continue }
            for second in children where directory(second) {
                let originURL = second.appendingPathComponent("origin")
                guard let values = try? originURL.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                      values.isSymbolicLink != true, values.fileSize == origin.count * 2,
                      (try? Data(contentsOf: originURL)) == origin + origin else { continue }
                let storage = second.appendingPathComponent("LocalStorage")
                guard directory(storage) else { continue }
                let db = storage.appendingPathComponent("localstorage.sqlite3")
                guard let values = try? db.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                candidates.append(db)
            }
        }
        // Ambiguous origins must not silently overwrite a user's preference.
        guard candidates.count == 1 else { return empty }
        var db: OpaquePointer?
        guard sqlite3_open_v2(candidates[0].path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; return empty
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 100)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key,value FROM ItemTable WHERE key IN ('lillo-theme','lillo-app-opacity')", -1, &statement, nil) == SQLITE_OK else { return empty }
        defer { sqlite3_finalize(statement) }
        var result = empty
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            defer { status = sqlite3_step(statement) }
            guard let keyBytes = sqlite3_column_text(statement, 0) else { continue }
            let key = String(cString: keyBytes)
            let count = Int(sqlite3_column_bytes(statement, 1))
            guard count > 0, count <= 256, let bytes = sqlite3_column_blob(statement, 1) else { continue }
            let data = Data(bytes: bytes, count: count)
            let text = String(data: data, encoding: sqlite3_column_type(statement, 1) == SQLITE_TEXT ? .utf8 : .utf16LittleEndian)
            if key == "lillo-theme", let text, ["light", "dark", "system"].contains(text) { result.theme = text }
            if key == "lillo-app-opacity", let text, let value = Double(text), value.isFinite {
                result.opacity = min(100, max(0, value))
            }
        }
        return status == SQLITE_DONE ? result : empty
    }
}
