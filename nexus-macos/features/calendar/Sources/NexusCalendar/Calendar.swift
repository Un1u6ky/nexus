import Foundation
import NexusCore
import SwiftUI

public enum CalendarDays {
    /// Events grouped by the day they start on, in order.
    public static func group(_ events: [CalendarEvent], calendar: Calendar = .current) -> [(day: Date, events: [CalendarEvent])] {
        let sorted = events.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        var days: [Date: [CalendarEvent]] = [:]
        for event in sorted {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(event.start)))
            days[day, default: []].append(event)
        }
        return days.keys.sorted().map { ($0, days[$0] ?? []) }
    }

    public static func color(_ hex: String?) -> Color {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return .accentColor }
        return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// The phone's calendar for the next two weeks, read while Nexus is open on the phone.
@MainActor
public final class CalendarBrowserModel: ObservableObject {
    @Published public var phone: UUID?
    @Published public private(set) var events: [CalendarEvent] = []
    @Published public private(set) var updated: Date?
    @Published public var status: String?
    @Published public private(set) var loading = false
    public var send: ((String, UUID) -> Void)?
    private var request: String?
    private var incoming: [CalendarEvent] = []
    public static let days = 14

    public init() {}

    public func load(from phone: UUID) {
        // Another phone's events must not stay on screen as if they were this one's.
        if self.phone != phone {
            events = []
            updated = nil
            status = nil
        }
        self.phone = phone
        let message = CalendarRequest(from: Calendar.current.startOfDay(for: Date()), days: Self.days)
        request = message.requestId
        incoming = []
        loading = true
        if let json = FeatureWire.encode(message) { send?(json, phone) }
        let id = message.requestId
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.request == id, self.loading else { return }
            self.loading = false
            self.status = String(localized: "The phone did not answer. Open Nexus on the phone and keep it on screen.")
        }
    }

    public func receive(_ json: String, from id: UUID) {
        guard id == phone, let envelope = FeatureWire.envelope(json) else { return }
        if envelope.kind == "error" {
            loading = false
            status = FeatureWire.decode(FeatureError.self, json).map { Self.explain($0.reason) }
            return
        }
        guard envelope.kind == "items", let reply = FeatureWire.decode(CalendarItems.self, json), reply.requestId == request else { return }
        incoming += reply.items
        if let total = reply.total, incoming.count < total { return }
        loading = false
        events = incoming
        updated = Date()
        status = events.isEmpty ? String(localized: "No events in the next \(Self.days) days.") : nil
    }

    nonisolated public static func explain(_ reason: String) -> String {
        switch reason {
        case "disabled": return String(localized: "The calendar is not shared on the phone. Turn on Calendar in Nexus on the phone, under Settings › Share from this phone.")
        case "denied": return String(localized: "The phone has no access to Calendars. Allow it on an iPhone in Settings › Nexus › Calendars, on Android in Settings › Apps › Nexus › Permissions.")
        default: return reason
        }
    }
}

public struct CalendarScreen: View {
    var phones: [FeaturePeer]
    @ObservedObject var model: CalendarBrowserModel

    public init(phones: [FeaturePeer], model: CalendarBrowserModel) {
        self.phones = phones
        self.model = model
    }

    public var body: some View {
        page
            // The header stays at the top even when the page below it is empty.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .bottom) {
                if let status = model.status {
                    WaitingNote(text: status)
                }
            }
            .animation(.smooth, value: model.status)
    }

    private var page: some View {
        VStack(spacing: 0) {
            HStack {
                if phones.count > 1 {
                    Picker("Phone", selection: Binding(get: { model.phone ?? phones.first?.id }, set: { if let id = $0 { model.load(from: id) } })) {
                        ForEach(phones) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .frame(maxWidth: 260)
                    .disabled(phones.isEmpty)
                }
                Spacer()
                if model.loading { ProgressView().controlSize(.small) }
                if let updated = model.updated {
                    Text(updated.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                }
                Button("Refresh", systemImage: "arrow.clockwise") {
                    if let id = model.phone ?? phones.first?.id { model.load(from: id) }
                }
                .disabled(phones.isEmpty || model.loading)
            }
            .padding(12)
            List {
                ForEach(CalendarDays.group(model.events), id: \.day) { group in
                    Section(group.day.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
                        ForEach(group.events) { event in
                            HStack(alignment: .top, spacing: 10) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(CalendarDays.color(event.color))
                                    .frame(width: 4)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(event.title.isEmpty ? String(localized: "Untitled") : event.title).fontWeight(.medium)
                                    Text(time(event))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let location = event.location, !location.isEmpty {
                                        Label(location, systemImage: "mappin")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if let name = event.calendar {
                                    Text(name).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if model.events.isEmpty && !model.loading {
                    ContentUnavailableView("No events", systemImage: "calendar", description: Text("Open Nexus on a trusted iPhone or Android phone, turn on Calendar in its Settings, then press Refresh."))
                }
            }
        }
        .onAppear {
            if model.events.isEmpty, let first = model.phone ?? phones.first?.id { model.load(from: first) }
        }
    }

    private func time(_ event: CalendarEvent) -> String {
        if event.allDay { return String(localized: "All day") }
        let start = Date(timeIntervalSince1970: TimeInterval(event.start))
        let end = Date(timeIntervalSince1970: TimeInterval(event.end))
        return "\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
    }
}
