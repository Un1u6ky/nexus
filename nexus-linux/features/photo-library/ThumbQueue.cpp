#include "ThumbQueue.hpp"

#include <algorithm>

namespace nexus {

bool ThumbQueue::want(const std::string& id) {
    if (!asked_.insert(id).second) {
        return false;
    }
    pending_.push_back(id);
    return true;
}

void ThumbQueue::unwant(const std::string& id) {
    if (arrived_.count(id) != 0) {
        return;
    }
    const auto found = std::find(pending_.begin(), pending_.end(), id);
    if (found != pending_.end()) {
        pending_.erase(found);
        asked_.erase(id);
    }
}

std::vector<std::string> ThumbQueue::take() {
    const std::size_t count = std::min(kBatch, pending_.size());
    std::vector<std::string> batch(pending_.end() - static_cast<std::ptrdiff_t>(count), pending_.end());
    pending_.resize(pending_.size() - count);
    return batch;
}

void ThumbQueue::arrived(const std::string& id) {
    arrived_.insert(id);
}

void ThumbQueue::retry(const std::vector<std::string>& batch) {
    for (const auto& id : batch) {
        if (arrived_.count(id) != 0 || asked_.count(id) == 0) {
            continue;
        }
        const int count = ++tries_[id];
        if (count >= kTries) {
            continue;
        }
        pending_.push_back(id);
    }
}

void ThumbQueue::clear() {
    pending_.clear();
    asked_.clear();
    arrived_.clear();
    tries_.clear();
}

}
