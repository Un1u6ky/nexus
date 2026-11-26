import AppKit
import NexusCore
import SwiftUI

/// The launch animation over the main window: the background, the Nexus mark, a light pulse along its links,
/// the name with a progress bar, then a fade into the app. About a second in all; `LaunchSplash` says when it plays.
/// It draws from a timeline only while it is on screen, so nothing keeps redrawing once the app shows.
struct SplashView: View {
    let finished: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var leaving = false

    var body: some View {
        TimelineView(.animation) { context in
            let time = reduceMotion ? LaunchSplash.duration : context.date.timeIntervalSince(start)
            frame(at: time)
        }
        .opacity(leaving ? 0 : 1)
        .ignoresSafeArea()
        .background(SplashChrome())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Nexus"))
        .task {
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.4 : LaunchSplash.duration))
            withAnimation(.easeInOut(duration: LaunchSplash.fade)) { leaving = true }
            try? await Task.sleep(for: .seconds(LaunchSplash.fade))
            finished()
        }
    }

    private func frame(at time: TimeInterval) -> some View {
        let background = LaunchSplash.progress(time, from: 0, to: LaunchSplash.logoStart)
        let logo = LaunchSplash.progress(time, from: LaunchSplash.logoStart, to: LaunchSplash.pulseStart)
        let pulse = LaunchSplash.progress(time, from: LaunchSplash.pulseStart, to: LaunchSplash.textStart)
        let text = LaunchSplash.progress(time, from: LaunchSplash.textStart, to: LaunchSplash.appStart)
        let bar = LaunchSplash.progress(time, from: LaunchSplash.textStart, to: LaunchSplash.duration)
        // The pulse flares and settles into a steady glow.
        let flare = pulse < 1 ? sin(pulse * .pi) : 0

        return ZStack {
            SplashBackground(reveal: background)
            VStack(spacing: 0) {
                NexusMark(links: 0.25 + 0.75 * pulse, glow: 0.55 + 0.45 * pulse + 0.6 * flare)
                    .frame(width: 150, height: 160)
                    .opacity(logo)
                    .blur(radius: 10 * (1 - logo))
                    .scaleEffect(0.9 + 0.1 * logo + 0.03 * flare)
                Text(verbatim: "NEXUS")
                    .font(.system(size: 30, weight: .regular, design: .default))
                    .tracking(8)
                    .foregroundStyle(.white)
                    .padding(.top, 26)
                    .opacity(text)
                    .offset(y: 8 * (1 - text))
                SplashProgress(value: bar)
                    .frame(width: 140, height: 4)
                    .padding(.top, 22)
                    .opacity(text)
            }
            .offset(y: 6)
        }
    }
}

/// The deep blue of the concept with two soft violet waves, as on the Nexus icon.
private struct SplashBackground: View {
    let reveal: Double

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.04, green: 0.07, blue: 0.26), Color(red: 0.07, green: 0.11, blue: 0.45), Color(red: 0.12, green: 0.10, blue: 0.50)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            GeometryReader { proxy in
                let size = proxy.size
                Ellipse()
                    .fill(Color(red: 0.36, green: 0.30, blue: 0.95).opacity(0.35))
                    .frame(width: size.width * 0.9, height: size.height * 0.7)
                    .blur(radius: 70)
                    .offset(x: size.width * 0.45, y: -size.height * 0.25)
                Ellipse()
                    .fill(Color(red: 0.22, green: 0.20, blue: 0.85).opacity(0.35))
                    .frame(width: size.width * 0.8, height: size.height * 0.6)
                    .blur(radius: 70)
                    .offset(x: -size.width * 0.3, y: size.height * 0.6)
                RadialGradient(
                    colors: [Color(red: 0.30, green: 0.36, blue: 1).opacity(0.35), .clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: min(size.width, size.height) * 0.45
                )
            }
            .opacity(reveal)
        }
    }
}

/// A short cyan bar on a faint track.
private struct SplashProgress: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule()
                    .fill(LinearGradient(colors: [SplashColor.link, SplashColor.link.opacity(0.75)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(proxy.size.height, proxy.size.width * value))
                    .shadow(color: SplashColor.link.opacity(0.8), radius: 4)
            }
        }
    }
}

private enum SplashColor {
    static let link = Color(red: 0.31, green: 0.95, blue: 0.91)
    static let body = LinearGradient(colors: [.white, Color(red: 0.86, green: 0.89, blue: 1)], startPoint: .top, endPoint: .bottom)
    static let detail = Color(red: 0.10, green: 0.12, blue: 0.36)
}

/// The Nexus mark from the app icon (`assets/AppIcon.svg`): a laptop above a phone and a tablet, joined by glowing links.
private struct NexusMark: View {
    /// How lit the links are, 0 to 1.
    let links: Double
    /// How far their glow reaches, about 0.5 to 1.5.
    let glow: Double

    var body: some View {
        ZStack {
            MarkShape(part: .links)
                .fill(SplashColor.link.opacity(links))
                .shadow(color: SplashColor.link.opacity(0.9 * links), radius: 6 * glow)
                .shadow(color: SplashColor.link.opacity(0.6 * links), radius: 14 * glow)
            MarkShape(part: .devices)
                .fill(SplashColor.body)
                .shadow(color: Color(red: 0.02, green: 0.03, blue: 0.16).opacity(0.55), radius: 8, y: 5)
            MarkShape(part: .details)
                .fill(SplashColor.detail)
        }
    }
}

/// One layer of the mark, drawn in the icon's 1024-point grid and scaled into the frame.
private struct MarkShape: Shape {
    enum Part { case links, devices, details }
    let part: Part

    /// The part of the icon's grid the mark fills.
    private static let crop = CGRect(x: 120, y: 80, width: 810, height: 860)

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch part {
        case .links:
            var lines = Path()
            for (from, to) in [
                ((421, 467), (358, 575)), ((369, 437), (307, 545)),
                ((603, 467), (666, 575)), ((655, 437), (717, 545)),
                ((354, 712), (630, 712)), ((354, 772), (630, 772)),
            ] {
                lines.move(to: CGPoint(x: from.0, y: from.1))
                lines.addLine(to: CGPoint(x: to.0, y: to.1))
            }
            path = lines.strokedPath(StrokeStyle(lineWidth: 22, lineCap: .round))
        case .devices:
            path.addRoundedRect(in: CGRect(x: 332, y: 96, width: 360, height: 252), cornerSize: CGSize(width: 30, height: 30), style: .continuous)
            path.move(to: CGPoint(x: 292, y: 360))
            path.addLine(to: CGPoint(x: 732, y: 360))
            path.addQuadCurve(to: CGPoint(x: 686, y: 410), control: CGPoint(x: 732, y: 410))
            path.addLine(to: CGPoint(x: 338, y: 410))
            path.addQuadCurve(to: CGPoint(x: 292, y: 360), control: CGPoint(x: 292, y: 410))
            path.closeSubpath()
            path.addRoundedRect(in: CGRect(x: 138, y: 600, width: 174, height: 284), cornerSize: CGSize(width: 40, height: 40), style: .continuous)
            path.addRoundedRect(in: CGRect(x: 672, y: 600, width: 244, height: 320), cornerSize: CGSize(width: 40, height: 40), style: .continuous)
        case .details:
            path.addRoundedRect(in: CGRect(x: 472, y: 368, width: 80, height: 13), cornerSize: CGSize(width: 6.5, height: 6.5))
            path.addRoundedRect(in: CGRect(x: 201, y: 616, width: 48, height: 10), cornerSize: CGSize(width: 5, height: 5))
            path.addEllipse(in: CGRect(x: 212, y: 843, width: 26, height: 26))
            path.addRoundedRect(in: CGRect(x: 770, y: 616, width: 48, height: 10), cornerSize: CGSize(width: 5, height: 5))
            path.addEllipse(in: CGRect(x: 780, y: 876, width: 28, height: 28))
        }
        let crop = Self.crop
        let scale = min(rect.width / crop.width, rect.height / crop.height)
        let x = rect.midX - crop.width * scale / 2
        let y = rect.midY - crop.height * scale / 2
        return path.applying(
            CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: x, y: y))
        )
    }
}

/// While the animation plays, the window's title bar is clear and its toolbar buttons are hidden, so the picture
/// fills the window edge to edge. The toolbar itself stays: hiding it would shrink the window, and showing it again
/// would make the window jump as the app appears. The window gets its buttons and title back when the animation leaves.
private struct SplashChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window, context.coordinator.window !== window else { return }
            context.coordinator.hide(in: window)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.restore()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        weak var window: NSWindow?
        private var transparent = false
        private var titleVisibility: NSWindow.TitleVisibility = .visible
        private var hiddenItems: Set<NSToolbarItem.Identifier> = []

        func hide(in window: NSWindow) {
            self.window = window
            transparent = window.titlebarAppearsTransparent
            titleVisibility = window.titleVisibility
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            if #available(macOS 15.0, *) {
                let items = window.toolbar?.items.filter { !$0.isHidden } ?? []
                hiddenItems = Set(items.map(\.itemIdentifier))
                items.forEach { $0.isHidden = true }
            }
        }

        func restore() {
            guard let window else { return }
            window.titlebarAppearsTransparent = transparent
            window.titleVisibility = titleVisibility
            if #available(macOS 15.0, *) {
                // SwiftUI may have put new items in the toolbar meanwhile, so they are found again by name.
                for item in window.toolbar?.items ?? [] where hiddenItems.contains(item.itemIdentifier) {
                    item.isHidden = false
                }
            }
            hiddenItems = []
            self.window = nil
        }
    }
}
