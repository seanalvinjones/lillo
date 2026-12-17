import Foundation

/// Only an exact, inactive model directory is offered to the injected recycler.
/// Production uses macOS Trash; tests never move real model downloads.
enum NativeModelRemoval {
    static func remove(_ model: NativeEngines.Model, root: URL, recycle: (URL) throws -> Void) throws {
        let candidate = root.appendingPathComponent(model.directory, isDirectory: true).standardizedFileURL
        let values = try candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
              candidate.resolvingSymlinksInPath().deletingLastPathComponent() == root.resolvingSymlinksInPath().standardizedFileURL else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try recycle(candidate)
    }
}
