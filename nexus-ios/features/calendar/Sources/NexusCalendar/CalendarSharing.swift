import EventKit
import UIKit

/// Answers a trusted computer that reads this iPhone's calendar, while Nexus is open and Calendar is
/// turned on under Settings › Share from this iPhone.
@MainActor
final class CalendarSharing {
    private let store = EKEventStore()
    var reply: ((String, UUID) -> Void)?

    static var authorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    static func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToEvents()) ?? false
    }

    nonisolated static func hex(_ color: CGColor?) -> String? {
        guard let color, let rgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let parts = rgb.components, parts.count >= 3 else { return nil }
        let value = parts.prefix(3).map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", value[0], value[1], value[2])
    }

    func handle(_ json: String, from peer: UUID, enabled: Bool) {
        guard let request = FeatureWire.decode(CalendarRequest.self, json) else { return }
        guard enabled else { return fail("disabled", request.requestId, peer) }
        guard Self.authorized else { return fail("denied", request.requestId, peer) }
        let from = Date(timeIntervalSince1970: TimeInterval(request.from))
        let to = Date(timeIntervalSince1970: TimeInterval(request.to))
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        let events = store.events(matching: predicate).prefix(500).map { event in
            CalendarEvent(
                id: String((event.eventIdentifier ?? UUID().uuidString).prefix(120)),
                title: event.title ?? "",
                start: UInt64(max(0, event.startDate.timeIntervalSince1970)),
                end: UInt64(max(0, event.endDate.timeIntervalSince1970)),
                allDay: event.isAllDay,
                location: event.location,
                calendar: event.calendar?.title,
                color: Self.hex(event.calendar?.cgColor)
            )
        }
        // One frame holds 64 KiB, so a busy range goes in several replies with the same request id.
        for page in FeaturePaging.pages(Array(events), limit: 500) {
            if let json = FeatureWire.encode(CalendarItems(requestId: request.requestId, items: page, total: events.count)) {
                reply?(json, peer)
            }
        }
    }

    private func fail(_ reason: String, _ requestId: String, _ peer: UUID) {
        if let json = FeatureWire.encode(FeatureError(feature: FeatureName.calendar, requestId: requestId, reason: reason)) { reply?(json, peer) }
    }
}
