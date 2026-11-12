#include "CalendarDays.hpp"

#include <algorithm>
#include <cstdlib>

namespace nexus {

std::vector<CalendarDay> groupCalendarDays(std::vector<CalendarEvent> events, std::int64_t offsetSeconds) {
    std::stable_sort(events.begin(), events.end(), [](const CalendarEvent& left, const CalendarEvent& right) {
        return left.start != right.start ? left.start < right.start : left.title < right.title;
    });
    std::vector<CalendarDay> days;
    for (auto& event : events) {
        const std::int64_t local = static_cast<std::int64_t>(event.start) + offsetSeconds;
        const std::int64_t day = local >= 0 ? local / 86400 : -((-local + 86399) / 86400);
        if (days.empty() || days.back().day != day) {
            days.push_back({day, {}});
        }
        days.back().events.push_back(std::move(event));
    }
    return days;
}

std::optional<std::array<std::uint8_t, 3>> calendarColor(const std::string& hex) {
    if (hex.size() != 7 || hex[0] != '#') {
        return std::nullopt;
    }
    char* end = nullptr;
    const long value = std::strtol(hex.c_str() + 1, &end, 16);
    if (end != hex.c_str() + 7) {
        return std::nullopt;
    }
    return std::array<std::uint8_t, 3>{static_cast<std::uint8_t>((value >> 16) & 0xFF), static_cast<std::uint8_t>((value >> 8) & 0xFF), static_cast<std::uint8_t>(value & 0xFF)};
}

}
