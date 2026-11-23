#include "OfferLine.hpp"

#include <algorithm>

namespace nexus {

bool OfferLine::add(const Offer& offer) {
    if (holds(offer.id)) {
        return false;
    }
    if (!shown_) {
        shown_ = offer;
    } else {
        waiting_.push_back(offer);
    }
    return true;
}

bool OfferLine::drop(const std::string& id) {
    waiting_.erase(std::remove_if(waiting_.begin(), waiting_.end(), [&id](const Offer& offer) { return offer.id == id; }), waiting_.end());
    if (!shown_ || shown_->id != id) {
        return false;
    }
    shown_.reset();
    if (!waiting_.empty()) {
        shown_ = waiting_.front();
        waiting_.pop_front();
    }
    return true;
}

bool OfferLine::holds(const std::string& id) const {
    return (shown_ && shown_->id == id) || std::any_of(waiting_.begin(), waiting_.end(), [&id](const Offer& offer) { return offer.id == id; });
}

}
