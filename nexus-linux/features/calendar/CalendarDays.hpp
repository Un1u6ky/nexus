#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

struct CalendarEvent {
    std::string id;
    std::string title;
    std::uint64_t start = 0;
    std::uint64_t end = 0;
    bool allDay = false;
    std::string location;
    std::string calendar;
    std::string color;
};

struct CalendarDay {
    // Days since 1970-01-01 in local time.
    std::int64_t day = 0;
    std::vector<CalendarEvent> events;
};

// Events grouped by the local day they start on, in order. offsetSeconds is local time minus UTC.
std::vector<CalendarDay> groupCalendarDays(std::vector<CalendarEvent> events, std::int64_t offsetSeconds);

// The colour of a calendar from #RRGGBB, or nothing.
std::optional<std::array<std::uint8_t, 3>> calendarColor(const std::string& hex);

}
