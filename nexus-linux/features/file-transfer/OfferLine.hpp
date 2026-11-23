#pragma once

#include <cstdint>
#include <deque>
#include <optional>
#include <string>

namespace nexus {

struct Offer {
    std::string id;
    std::string name;
    std::uint64_t bytes = 0;
};

// Incoming file offers that wait for Accept or Decline. One shows at a time; the next comes up once it is
// answered, closed, or withdrawn. Before, a second offer opened a second question on top of the first, and a
// withdrawn one kept its question up with an answer that went nowhere.
class OfferLine {
public:
    // False when the offer is already in the line.
    bool add(const Offer& offer);
    // The offer is answered or withdrawn. True when it was the one on screen: the next one comes up.
    bool drop(const std::string& id);
    const std::optional<Offer>& shown() const { return shown_; }
    bool holds(const std::string& id) const;
    std::size_t waiting() const { return waiting_.size(); }

private:
    std::optional<Offer> shown_;
    std::deque<Offer> waiting_;
};

}
