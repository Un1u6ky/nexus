import ImageIO
import OSLog
import Photos
import UIKit
import UniformTypeIdentifiers

@MainActor
final class ReceivedPhotos {
    private let logger = Logger(subsystem: "local.nexus.ios", category: "ReceivedPhotos")
    private var pending: [URL] = []
    private var importing = false

    func enqueue(_ savedPaths: [String]) {
        let photos = savedPaths.map { URL(fileURLWithPath: $0) }.filter { url in
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        }
        pending.append(contentsOf: photos)
        importWhenActive()
    }

    func importWhenActive() {
        guard UIApplication.shared.applicationState == .active, !importing, !pending.isEmpty else { return }
        importing = true
        let candidates = pending
        pending.removeAll()
        Task {
            defer {
                importing = false
                importWhenActive()
            }
            let photos = await Task.detached(priority: .utility) {
                candidates.filter(Self.isPhotoFile)
            }.value
            guard !photos.isEmpty else { return }

            var access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if access == .notDetermined {
                guard UIApplication.shared.applicationState == .active else {
                    pending.insert(contentsOf: photos, at: 0)
                    return
                }
                access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            }
            guard access == .authorized || access == .limited else { return }

            for photo in photos {
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: photo, options: nil)
                    }
                } catch {
                    logger.error("Could not import a received photo: \(error, privacy: .private)")
                }
            }
        }
    }

    nonisolated static func isPhotoFile(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) else { return false }
        return UTType(type as String)?.conforms(to: .image) == true
    }
}
