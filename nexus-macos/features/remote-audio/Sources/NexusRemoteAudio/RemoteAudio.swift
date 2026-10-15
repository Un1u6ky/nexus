import SwiftUI

public struct AudioPhone: Identifiable, Equatable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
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
        stop: @escaping () -> Void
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
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if phones.isEmpty {
                Text("No trusted phone is on this network.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(phones) { phone in
                    Button {
                        select(phone.id)
                    } label: {
                        HStack {
                            Text(phone.name)
                            Spacer()
                            if selection == phone.id {
                                Image(systemName: "checkmark")
                            }
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 8) {
                Button("Start", action: start)
                    .disabled(!canStart)
                Button("Stop", action: stop)
                    .disabled(!canStop)
            }
            Text("Connection: \(connection)")
            Text("Microphone: \(microphone)")
            Text("System input: Nexus Microphone")
                .foregroundStyle(.secondary)
            LevelMeter(level: level)
                .frame(height: 18)
                .frame(maxWidth: 360, alignment: .leading)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct LevelMeter: View {
    var level: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(level > 0.85 ? Color.red : Color.green)
                    .frame(width: max(4, geo.size.width * min(1, max(0, level))))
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
