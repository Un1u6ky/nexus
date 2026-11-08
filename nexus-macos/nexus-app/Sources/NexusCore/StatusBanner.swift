import SwiftUI

private struct DismissStatusKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

public extension EnvironmentValues {
    /// Hides the current error line. The window sets it; a page shows a close button when it is there.
    var dismissStatus: (() -> Void)? {
        get { self[DismissStatusKey.self] }
        set { self[DismissStatusKey.self] = newValue }
    }
}

/// A red error line with a close button. It also goes away on its own after a while.
public struct StatusBanner: View {
    let text: String
    @Environment(\.dismissStatus) private var dismiss

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Hide")
                .accessibilityLabel("Hide")
            }
        }
    }
}

/// A note that floats at the bottom of a page, so the page does not jump while it waits for a phone.
public struct WaitingNote: View {
    let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        Label(text, systemImage: "info.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.quaternary))
            .padding(14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
