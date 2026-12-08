import SwiftUI
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private var importing: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        show()
        importing = Task {
            do {
                try await saveAttachments()
                show(String(localized: "Open Nexus to choose a computer and send the files.", bundle: Self.strings))
            } catch is CancellationError {
                return
            } catch {
                show(String(localized: "Nexus could not import the shared files.", bundle: Self.strings))
            }
        }
    }

    private func saveAttachments() async throws {
        guard let container = PhoneSoundShare.container else { throw CocoaError(.fileWriteNoPermission) }
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else { throw CocoaError(.fileReadUnknown) }
        let batch = try SharedVideos.stage(in: container)
        defer { try? FileManager.default.removeItem(at: batch) }
        for provider in providers {
            let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            guard let type = types.first(where: { $0.conforms(to: .movie) })
                    ?? types.first(where: { $0.conforms(to: .image) }) else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            try Task.checkCancellation()
            try await Self.copyFile(from: provider, type: type, into: batch)
        }
        try Task.checkCancellation()
        try SharedVideos.publish(batch)
    }

    private static func copyFile(from provider: NSItemProvider, type: UTType, into batch: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                do {
                    if let error { throw error }
                    guard let url, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    let directory = batch.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                    // The provider removes its temporary file as soon as the callback returns.
                    try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(url.lastPathComponent))
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static let strings: Bundle = {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: app) ?? .main
    }()

    private var host: UIHostingController<ShareStatusView>?

    private func show(_ message: String? = nil) {
        let status = ShareStatusView(message: message) { [weak self] in
            guard let self else { return }
            if message == nil {
                importing?.cancel()
                extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            } else {
                extensionContext?.completeRequest(returningItems: nil)
            }
        }
        if let host {
            host.rootView = status
            return
        }
        let host = UIHostingController(rootView: status)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        self.host = host
    }

    private struct ShareStatusView: View {
        var message: String?
        var close: () -> Void

        var body: some View {
            NavigationStack {
                Group {
                    if let message {
                        Text(message)
                            .multilineTextAlignment(.center)
                    } else {
                        ProgressView()
                    }
                }
                .padding()
                .navigationTitle("Nexus")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(
                            message == nil ? String(localized: "Cancel", bundle: ShareViewController.strings)
                                : String(localized: "Done", bundle: ShareViewController.strings),
                            action: close
                        )
                    }
                }
            }
        }
    }
}
