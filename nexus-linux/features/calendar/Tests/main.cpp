#include "CalendarDays.hpp"

#include <cstdlib>
#include <iostream>

namespace {

void expect(bool value, const char* what) {
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    using namespace nexus;
    std::vector<CalendarEvent> events = {
        {"b", "Lunch", 86400 + 12 * 3600, 86400 + 13 * 3600},
        {"a", "Standup", 9 * 3600, 10 * 3600},
        {"c", "Late call", 23 * 3600 + 1800, 24 * 3600},
    };
    const auto utc = groupCalendarDays(events, 0);
    expect(utc.size() == 2 && utc[0].events.size() == 2 && utc[1].events.size() == 1, "two days in UTC");
    expect(utc[0].events[0].id == "a" && utc[0].events[1].id == "c", "a day lists its events by start");
    const auto east = groupCalendarDays(events, 3600);
    expect(east.size() == 2 && east[0].events.size() == 1 && east[1].events.size() == 2, "one hour east the late call is tomorrow");
    expect(east[1].day == 1, "the day is counted in local time");
    expect(groupCalendarDays({}, 0).empty(), "no events, no days");

    const auto color = calendarColor("#FF8000");
    expect(color && (*color)[0] == 255 && (*color)[1] == 128 && (*color)[2] == 0, "a colour is read from #RRGGBB");
    expect(!calendarColor("FF8000") && !calendarColor("#GG0000") && !calendarColor("#FFF"), "anything else is no colour");
    std::cout << "calendar tests passed\n";
    return 0;
}
