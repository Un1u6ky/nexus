import NexusCore
import SwiftUI

public struct AudioPhone: Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let platform: DevicePlatform
    public let isTablet: Bool

    public init(id: UUID, name: String, platform: DevicePlatform = .ios, isTablet: Bool = false) {
        self.id = id
        self.name = name
        self.platform = platform
        self.isTablet = isTablet
    }
}

public struct RemoteAudioView: View {
    public var phones: [AudioPhone]
    public var selection: UUID?
    public var connection: String
    public var microphone: String
    public var level: Double
    public var canStart: Bool
    public var canStop: Bool
    public var select: (UUID) -> Void
    public var start: () -> Void
    public var stop: () -> Void
    public var driver: MicrophoneDriver.Status
    public var installingDriver: Bool
    public var driverError: String?
    public var installDriver: () -> Void

    public init(
        phones: [AudioPhone],
        selection: UUID?,
        connection: String,
        microphone: String,
        level: Double,
        canStart: Bool,
        canStop: Bool,
        select: @escaping (UUID) -> Void,
        start: @escaping () -> Void,
        stop: @escaping () -> Void,
        driver: MicrophoneDriver.Status = .notBundled,
        installingDriver: Bool = false,
        driverError: String? = nil,
        installDriver: @escaping () -> Void = {}
    ) {
        self.phones = phones
        self.selection = selection
        self.connection = connection
        self.microphone = microphone
        self.level = level
        self.canStart = canStart
        self.canStop = canStop
        self.select = select
        self.start = start
        self.stop = stop
        self.driver = driver
        self.installingDriver = installingDriver
        self.driverError = driverError
        self.installDriver = installDriver
    }

    public var body: some View {
        Form {
            if phones.count != 1 {
                Section {
                    if phones.isEmpty {
                        Label("No trusted phone is on this network.", systemImage: "iphone.slash")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(phones) { phone in
                            PhoneChoice(name: phone.name, platform: phone.platform, isTablet: phone.isTablet, selected: selection == phone.id) { select(phone.id) }
                        }
                    }
                } header: {
                    Text("Phone")
                }
            }

            if driver == .missing || driver == .outdated {
                Section {
                    Label(
                        driver == .missing
                            ? LocalizedStringKey("Nexus Microphone is not installed. Other apps cannot pick the phone until it is.")
                            : LocalizedStringKey("This copy of Nexus has a newer Nexus Microphone."),
                        systemImage: "mic.badge.plus"
                    )
                    if let driverError {
                        Text(driverError)
                            .foregroundStyle(.red)
                    }
                    HStack {
                        Spacer()
                        if installingDriver {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Button(driver == .missing ? LocalizedStringKey("Install Nexus Microphone") : LocalizedStringKey("Update Nexus Microphone"), action: installDriver)
                            .buttonStyle(.borderedProminent)
                            .disabled(installingDriver)
                    }
                } header: {
                    Text("Driver")
                } footer: {
                    Text("macOS asks for an administrator password once. Sound on this Mac stops for a moment while the driver loads.")
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Section {
                LabeledContent("Connection", value: connection)
                LabeledContent("Microphone", value: microphone)
                LabeledContent("Level") {
                    LevelMeter(level: level)
                        .frame(width: 220, height: 8)
                }
                HStack {
                    Spacer()
                    Button("Stop", action: stop)
                        .disabled(!canStop)
                    Button("Start", systemImage: "mic.fill", action: start)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStart)
                }
            } header: {
                Text("Microphone")
            } footer: {
                Text("Other apps pick the phone as the Nexus Microphone input. This Mac does not play it through the speakers.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A phone row with a checkmark.
private struct PhoneChoice: View {
    let name: String
    let platform: DevicePlatform
    let isTablet: Bool
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack {
                Label {
                    Text(name)
                } icon: {
                    PlatformMark(platform, isTablet: isTablet)
                        .frame(width: 18, height: 18)
                        .foregroundStyle(.tint)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct LevelMeter: View {
    var level: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(LinearGradient(colors: [.green, .yellow, .red], startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) {
                        Capsule()
                            .frame(width: max(4, geo.size.width * min(1, max(0, level))))
                    }
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .accessibilityLabel("Microphone level")
    }
}

public final class RemoteAudioPlayback: @unchecked Sendable {
    public var onLevel: ((Double) -> Void)?

    public init() {}

    public func push(_ pcm: Data) {
        let incoming: [Int16] = pcm.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, raw.count >= 2 else { return [] }
            let count = raw.count / MemoryLayout<Int16>.size
            return Array(UnsafeBufferPointer(start: base.assumingMemoryBound(to: Int16.self), count: count))
        }
        guard !incoming.isEmpty else { return }
        SystemMicrophone.write(incoming)
        var sum = 0.0
        for sample in incoming {
            let unit = Double(sample) / 32768
            sum += unit * unit
        }
        let level = min(1, (sum / Double(incoming.count)).squareRoot() * 4)
        let report = onLevel
        DispatchQueue.main.async {
            report?(level)
        }
    }

    public func reset() {
        SystemMicrophone.clear()
        let report = onLevel
        DispatchQueue.main.async {
            report?(0)
        }
    }
}
