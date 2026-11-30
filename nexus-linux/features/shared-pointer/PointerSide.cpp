#include "PointerSide.hpp"

#include <sstream>

namespace nexus {

bool sideAllows(PointerSide side, bool leftEdge) {
    switch (side) {
    case PointerSide::Left: return leftEdge;
    case PointerSide::Right: return !leftEdge;
    case PointerSide::Automatic: return true;
    }
    return true;
}

std::string sideWire(PointerSide side) {
    switch (side) {
    case PointerSide::Left: return "left";
    case PointerSide::Right: return "right";
    case PointerSide::Automatic: return "automatic";
    }
    return "automatic";
}

PointerSide parseSide(const std::string& text) {
    if (text == "left") return PointerSide::Left;
    if (text == "right") return PointerSide::Right;
    return PointerSide::Automatic;
}

PointerSide mirrored(PointerSide side) {
    switch (side) {
    case PointerSide::Left: return PointerSide::Right;
    case PointerSide::Right: return PointerSide::Left;
    case PointerSide::Automatic: return PointerSide::Automatic;
    }
    return PointerSide::Automatic;
}

std::optional<PointerPlace> PointerPlace::heard(PointerSide theirs, std::uint32_t theirStamp) const {
    if (theirStamp <= stamp) {
        return std::nullopt;
    }
    return PointerPlace{mirrored(theirs), theirStamp};
}

std::string PointerPlace::write() const {
    return sideWire(side) + " " + std::to_string(stamp);
}

PointerPlace PointerPlace::read(const std::string& text) {
    std::istringstream in(text);
    std::string side;
    unsigned long long stamp = 0;
    if (!(in >> side)) {
        return {};
    }
    PointerPlace place{parseSide(side), 0};
    if (in >> stamp && stamp <= 0xFFFFFFFFull) {
        place.stamp = static_cast<std::uint32_t>(stamp);
    }
    return place;
}

}
