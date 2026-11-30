#pragma once

#include <cstdint>
#include <optional>
#include <string>

namespace nexus {

// Where the other computer stands next to this screen. Automatic lets the pointer leave by either side;
// Left or Right only by that side, so the other edge stays a plain screen edge. As on the Mac and Windows.
enum class PointerSide {
    Automatic,
    Left,
    Right,
};

// True when the pointer may cross to the other computer by the left edge (leftEdge) or by the right one.
bool sideAllows(PointerSide side, bool leftEdge);
// The stored and wire form: automatic, left, right.
std::string sideWire(PointerSide side);
PointerSide parseSide(const std::string& text);
// The side as the other computer sees it: this one on its left is it on this one's right.
PointerSide mirrored(PointerSide side);

// Where the other computer stands, with when the person chose it (seconds since 1970, 0 before anyone chose),
// so the two computers agree: the later choice wins on both, mirrored.
struct PointerPlace {
    PointerSide side = PointerSide::Automatic;
    std::uint32_t stamp = 0;

    // The other computer keeps this one on `side`, chosen at `stamp`. A later choice than ours is taken, mirrored.
    std::optional<PointerPlace> heard(PointerSide theirs, std::uint32_t theirStamp) const;
    // "left 1764400000"; a broken line is Automatic, never chosen.
    std::string write() const;
    static PointerPlace read(const std::string& text);
};

}
