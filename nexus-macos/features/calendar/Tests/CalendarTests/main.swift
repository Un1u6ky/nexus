import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusCalendar

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "UTC")!
let lunch = CalendarEvent(id: "a", title: "Lunch", start: 86_400 + 43_200, end: 86_400 + 46_800, allDay: false, location: nil, calendar: "Home", color: "#FF0000")
let breakfast = CalendarEvent(id: "b", title: "Breakfast", start: 86_400 + 28_800, end: 86_400 + 30_000, allDay: false, location: nil, calendar: nil, color: nil)
let later = CalendarEvent(id: "c", title: "Trip", start: 3 * 86_400, end: 3 * 86_400, allDay: true, location: nil, calendar: nil, color: nil)
let days = CalendarDays.group([later, lunch, breakfast], calendar: calendar)
check(days.count == 2, "events are grouped by day")
check(days[0].events.map(\.id) == ["b", "a"], "a day lists its events in time order")
check(CalendarEvent(id: "x", title: "t", start: 10, end: 5, allDay: false, location: nil, calendar: nil, color: nil).end == 10, "an event never ends before it starts")
let request = CalendarRequest(from: Date(timeIntervalSince1970: 0), days: 100)
check(request.to - request.from == 62 * 86_400, "a request covers at most 62 days")
print("calendar tests passed")
