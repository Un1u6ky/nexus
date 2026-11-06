import Foundation
import UIKit

/// Received files in the Files app. Nexus keeps them in its Documents folder, which Files lists under
/// On My iPhone › Nexus.
enum SavedFiles {
    /// The folder received files go to unless another one was chosen.
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// The Files link that opens Files on this item. Files takes the plain path after the scheme.
    static func filesLink(_ path: String) -> URL? {
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "shareddocuments://" + encoded)
    }

    /// Opens Files on the first saved item that still exists, or on the folder it was saved in.
    static func reveal(_ paths: [String]) {
        let manager = FileManager.default
        let target = paths.first(where: { manager.fileExists(atPath: $0) })
            ?? paths.first.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        guard let target, let link = filesLink(target) else { return }
        UIApplication.shared.open(link)
    }

    /// Before Documents was shared with Files, received files went to a Downloads folder only Nexus could see.
    /// Move what is still there, once, so it shows up in Files too.
    static func moveOldDownloads() {
        let manager = FileManager.default
        guard let old = manager.urls(for: .downloadsDirectory, in: .userDomainMask).first,
              let items = try? manager.contentsOfDirectory(at: old, includingPropertiesForKeys: nil),
              !items.isEmpty else { return }
        for item in items {
            var target = documents.appendingPathComponent(item.lastPathComponent)
            var copy = 2
            while manager.fileExists(atPath: target.path) {
                let base = item.deletingPathExtension().lastPathComponent
                let ext = item.pathExtension
                target = documents.appendingPathComponent(ext.isEmpty ? "\(base) (\(copy))" : "\(base) (\(copy)).\(ext)")
                copy += 1
            }
            try? manager.moveItem(at: item, to: target)
        }
    }
}
