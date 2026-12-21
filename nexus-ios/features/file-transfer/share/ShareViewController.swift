import SwiftUI
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private var importing: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        show()
        importing = Task {
            let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
            let providers = items.flatMap { $0.attachments ?? [] }
            let links = providers.filter(SharedLinks.canImport)
            // Movies and mixed photo/video shares keep using the existing file import.
            let sharesLinks = !links.isEmpty && !providers.contains {
                $0.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
            }
            do {
                if sharesLinks {
                    let urls = try await readLinks(links)
                    guard let container = PhoneSoundShare.container else { throw CocoaError(.fileWriteNoPermission) }
                    let model = ShareSender(links: urls, container: container) { [weak self] in
                        self?.extensionContext?.completeRequest(returningItems: nil)
                    }
                    showView(AnyView(ShareSenderView(model: model)))
                } else {
                    let batch = try await saveAttachments(providers)
                    do {
                        let lease = try SharedVideos.prepareForSending(batch)
                        showFiles(batch, lease: lease)
                    } catch {
                        // A complete batch is still available via the main app.
                        try SharedVideos.publish(batch)
                        show(String(localized: "Open Nexus to choose a computer and send the files.", bundle: Self.strings))
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                show(sharesLinks
                    ? String(localized: "Nexus could not import the shared link.", bundle: Self.strings)
                    : String(localized: "Nexus could not import the shared files.", bundle: Self.strings))
            }
        }
    }

    private func readLinks(_ providers: [NSItemProvider]) async throws -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            try Task.checkCancellation()
            let link = try await SharedLinks.read(from: provider)
            if !urls.contains(link) { urls.append(link) }
        }
        try Task.checkCancellation()
        return urls
    }

    private func saveAttachments(_ providers: [NSItemProvider]) async throws -> URL {
        guard let container = PhoneSoundShare.container else { throw CocoaError(.fileWriteNoPermission) }
        guard !providers.isEmpty else { throw CocoaError(.fileReadUnknown) }
        let batch = try SharedVideos.stage(in: container)
        do {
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
            return batch
        } catch {
            try? FileManager.default.removeItem(at: batch)
            throw error
        }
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

    static let strings: Bundle = {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: app) ?? .main
    }()

    private var host: UIHostingController<AnyView>?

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
        showView(AnyView(status))
    }

    private func showFiles(_ batch: URL, lease: SharedVideos.Lease) {
        let model = ShareSender(batch: batch, lease: lease) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        showView(AnyView(ShareSenderView(model: model)))
    }

    private func showView(_ content: AnyView) {
        if let host {
            host.rootView = content
            return
        }
        let host = UIHostingController(rootView: content)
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
