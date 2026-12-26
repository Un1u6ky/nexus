#include "DevicePermissions.hpp"

#include <algorithm>
#include <cctype>
#include <vector>

namespace nexus {

namespace {

constexpr DevicePermissions::Kind kKinds[] = {
    DevicePermissions::Kind::Clipboard,
    DevicePermissions::Kind::Remote,
    DevicePermissions::Kind::Notifications,
    DevicePermissions::Kind::Calls,
    DevicePermissions::Kind::Messages,
    DevicePermissions::Kind::Links,
    DevicePermissions::Kind::Pointer,
};

std::string lower(std::string text) {
    std::transform(text.begin(), text.end(), text.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return text;
}

// Reads the stored form only: one object of string arrays. Anything else ends the read.
class Reader {
public:
    explicit Reader(const std::string& text) : text_(text) {}

    bool object(std::map<std::string, std::vector<std::string>>& out) {
        if (!take('{')) return false;
        if (take('}')) return true;
        while (true) {
            std::string key;
            std::vector<std::string> values;
            if (!string(key) || !take(':') || !array(values)) return false;
            out[key] = values;
            if (take(',')) continue;
            return take('}');
        }
    }

private:
    void space() {
        while (at_ < text_.size() && std::isspace(static_cast<unsigned char>(text_[at_]))) ++at_;
    }
    bool take(char c) {
        space();
        if (at_ < text_.size() && text_[at_] == c) {
            ++at_;
            return true;
        }
        return false;
    }
    bool string(std::string& out) {
        if (!take('"')) return false;
        while (at_ < text_.size() && text_[at_] != '"') {
            if (text_[at_] == '\\') return false;
            out += text_[at_++];
        }
        return take('"');
    }
    bool array(std::vector<std::string>& out) {
        if (!take('[')) return false;
        if (take(']')) return true;
        while (true) {
            std::string value;
            if (!string(value)) return false;
            out.push_back(value);
            if (take(',')) continue;
            return take(']');
        }
    }

    const std::string& text_;
    std::size_t at_ = 0;
};

}

const char* permissionKey(DevicePermissions::Kind kind) {
    switch (kind) {
    case DevicePermissions::Kind::Clipboard: return "clipboard";
    case DevicePermissions::Kind::Remote: return "remote";
    case DevicePermissions::Kind::Notifications: return "notifications";
    case DevicePermissions::Kind::Calls: return "calls";
    case DevicePermissions::Kind::Messages: return "messages";
    case DevicePermissions::Kind::Links: return "links";
    case DevicePermissions::Kind::Pointer: return "pointer";
    }
    return "";
}

DevicePermissions::DevicePermissions(const DevicePermissions& other) {
    std::lock_guard<std::mutex> guard(other.lock_);
    off_ = other.off_;
}

DevicePermissions& DevicePermissions::operator=(const DevicePermissions& other) {
    if (this != &other) {
        std::map<Kind, std::set<std::string>> copy;
        {
            std::lock_guard<std::mutex> guard(other.lock_);
            copy = other.off_;
        }
        std::lock_guard<std::mutex> guard(lock_);
        off_ = std::move(copy);
    }
    return *this;
}

bool DevicePermissions::allows(Kind kind, const std::string& id) const {
    std::lock_guard<std::mutex> guard(lock_);
    const auto found = off_.find(kind);
    return found == off_.end() || found->second.count(lower(id)) == 0;
}

void DevicePermissions::set(Kind kind, const std::string& id, bool allowed) {
    if (id.empty()) {
        return;
    }
    std::lock_guard<std::mutex> guard(lock_);
    if (allowed) {
        off_[kind].erase(lower(id));
    } else {
        off_[kind].insert(lower(id));
    }
}

void DevicePermissions::forget(const std::string& id) {
    std::lock_guard<std::mutex> guard(lock_);
    for (auto& [kind, ids] : off_) {
        ids.erase(lower(id));
    }
}

std::string DevicePermissions::serialize() const {
    std::lock_guard<std::mutex> guard(lock_);
    std::string out = "{";
    bool first = true;
    // Keys in name order, ids in order, as JSONSerializer writes them on Windows after Order().
    std::map<std::string, const std::set<std::string>*> named;
    for (const auto& [kind, ids] : off_) {
        if (!ids.empty()) named[permissionKey(kind)] = &ids;
    }
    for (const auto& [key, ids] : named) {
        out += first ? "\"" : ",\"";
        first = false;
        out += key + "\":[";
        bool firstId = true;
        for (const auto& id : *ids) {
            out += firstId ? "\"" : ",\"";
            firstId = false;
            out += id + "\"";
        }
        out += "]";
    }
    return out + "}";
}

DevicePermissions DevicePermissions::parse(const std::string& json) {
    DevicePermissions permissions;
    std::map<std::string, std::vector<std::string>> stored;
    if (!Reader(json).object(stored)) {
        return permissions;
    }
    for (const auto& [key, ids] : stored) {
        for (Kind kind : kKinds) {
            if (key == permissionKey(kind)) {
                for (const auto& id : ids) {
                    permissions.set(kind, id, false);
                }
            }
        }
    }
    return permissions;
}

}
