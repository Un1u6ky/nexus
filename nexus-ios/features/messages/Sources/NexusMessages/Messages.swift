import MessageUI
import SwiftUI

/// The system message composer, filled with what a computer sent. The person taps Send; iOS lets no app send by itself.
struct MessageComposer: UIViewControllerRepresentable {
    var message: MessageCompose
    var finished: () -> Void

    static var available: Bool { MFMessageComposeViewController.canSendText() }

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.recipients = message.recipients
        controller.body = message.body
        controller.messageComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let finished: () -> Void

        init(finished: @escaping () -> Void) {
            self.finished = finished
        }

        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            finished()
        }
    }
}

enum MessageLink {
    /// An sms: link for when the composer is not available (no SIM, a simulator). Messages opens with it.
    static func url(for message: MessageCompose) -> URL? {
        var text = "sms:" + message.recipients.joined(separator: ",")
        if !message.body.isEmpty, let body = message.body.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            text += "&body=" + body
        }
        return URL(string: text)
    }
}
