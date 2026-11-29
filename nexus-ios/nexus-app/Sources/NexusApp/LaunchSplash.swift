import SwiftUI

/// When the window opens with the launch animation, and where that animation is at a given moment. The same
/// steps and timing as on the Mac.
///
/// The animation plays once, when the window first shows in a launch the user started by hand: the first launch,
/// and a launch after Nexus was swiped away or ended by iOS. A launch in the background (Bluetooth, the broadcast),
/// opening a Nexus that already runs, and coming back from the background open straight onto the app.
struct LaunchSplash {
    /// The five steps of the animation, as in the concept: background, logo, light pulse, text, then the app.
    enum Step: Int, CaseIterable {
        case background, logo, pulse, text, app
    }

    /// When each step starts, in seconds from the start of the animation.
    static let logoStart: TimeInterval = 0.2
    static let pulseStart: TimeInterval = 0.5
    static let textStart: TimeInterval = 0.7
    static let appStart: TimeInterval = 0.9
    /// The progress bar is full here, and the animation fades into the app.
    static let duration: TimeInterval = 1.0
    /// How long the animation takes to fade into the app.
    static let fade: TimeInterval = 0.3
    /// A window that first shows later than this after launch opens a Nexus that already runs.
    static let launchWindow: TimeInterval = 3

    private(set) var used = false

    /// Whether the window that shows now gets the animation. Only the first window of a launch asks, so any later one gets no.
    /// `foreground` is false while iOS has the app in the background: a background launch shows nothing.
    mutating func take(secondsSinceLaunch: TimeInterval, foreground: Bool) -> Bool {
        defer { used = true }
        return !used && foreground && secondsSinceLaunch < Self.launchWindow
    }

    static func step(at time: TimeInterval) -> Step {
        if time < logoStart { return .background }
        if time < pulseStart { return .logo }
        if time < textStart { return .pulse }
        if time < appStart { return .text }
        return .app
    }

    /// How far `time` is through `from…to`, from 0 to 1, eased out so a step settles softly.
    static func progress(_ time: TimeInterval, from: TimeInterval, to: TimeInterval) -> Double {
        guard to > from else { return time >= to ? 1 : 0 }
        let linear = min(max((time - from) / (to - from), 0), 1)
        return 1 - pow(1 - linear, 3)
    }
}

/// The launch animation over the window: the background, the Nexus mark, a light pulse along its links,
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
                    .frame(width: 112, height: 120)
                    .opacity(logo)
                    .blur(radius: 8 * (1 - logo))
                    .scaleEffect(0.9 + 0.1 * logo + 0.03 * flare)
                Text(verbatim: "NEXUS")
                    .font(.system(size: 24, weight: .regular))
                    .tracking(6)
                    .foregroundStyle(.white)
                    .padding(.top, 22)
                    .opacity(text)
                    .offset(y: 8 * (1 - text))
                SplashProgress(value: bar)
                    .frame(width: 110, height: 4)
                    .padding(.top, 20)
                    .opacity(text)
            }
        }
    }
}

/// The deep blue of the concept with two soft violet waves, as on the Nexus icon. The launch screen has the
/// same blue (`LaunchBackground`), so iOS hands over to the animation without a flash.
private struct SplashBackground: View {
    let reveal: Double

    var body: some View {
        ZStack {
            SplashColor.base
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
                        .frame(width: size.width * 1.1, height: size.height * 0.5)
                        .blur(radius: 60)
                        .offset(x: size.width * 0.35, y: -size.height * 0.1)
                    Ellipse()
                        .fill(Color(red: 0.22, green: 0.20, blue: 0.85).opacity(0.35))
                        .frame(width: size.width * 1.0, height: size.height * 0.45)
                        .blur(radius: 60)
                        .offset(x: -size.width * 0.35, y: size.height * 0.65)
                    RadialGradient(
                        colors: [Color(red: 0.30, green: 0.36, blue: 1).opacity(0.35), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: min(size.width, size.height) * 0.6
                    )
                }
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
    /// The launch screen's colour, under everything else.
    static let base = Color(red: 0.04, green: 0.07, blue: 0.26)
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
                .shadow(color: SplashColor.link.opacity(0.9 * links), radius: 5 * glow)
                .shadow(color: SplashColor.link.opacity(0.6 * links), radius: 11 * glow)
            MarkShape(part: .devices)
                .fill(SplashColor.body)
                .shadow(color: Color(red: 0.02, green: 0.03, blue: 0.16).opacity(0.55), radius: 6, y: 4)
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
