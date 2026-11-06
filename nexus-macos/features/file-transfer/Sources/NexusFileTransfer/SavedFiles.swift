import AppKit
import Foundation

/// Received files in Finder: the saved items selected in their folder.
public enum SavedFiles {
    /// The saved items that still exist. A file moved or deleted since then is left out.
    public static func existing(_ paths: [String], fileManager: FileManager = .default) -> [URL] {
        paths.map { URL(fileURLWithPath: $0) }.filter { fileManager.fileExists(atPath: $0.path) }
    }

    /// Opens Finder with the saved items selected. If they are gone, opens the folder they were saved in.
    public static func reveal(_ paths: [String]) {
        let found = existing(paths)
        if !found.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(found)
            return
        }
        guard let first = paths.first else { return }
        let folder = URL(fileURLWithPath: first).deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.open(folder)
        }
    }
}
