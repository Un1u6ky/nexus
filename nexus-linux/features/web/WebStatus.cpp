#include "WebStatus.hpp"

#include <cstdlib>
#include <map>
#include <optional>
#include <utility>

namespace nexus {
namespace {

struct Json {
    enum class Type { Null, Bool, Number, String, Array, Object };

    Type type = Type::Null;
    bool boolean = false;
    double number = 0;
    std::string string;
    std::vector<Json> array;
    std::map<std::string, Json> object;

    const Json* get(const char* key) const {
        if (type != Type::Object) {
            return nullptr;
        }
        const auto found = object.find(key);
        return found == object.end() ? nullptr : &found->second;
    }

    std::string text(const char* key, const std::string& fallback = {}) const {
        const Json* value = get(key);
        return value != nullptr && value->type == Type::String ? value->string : fallback;
    }

    bool flag(const char* key, bool fallback = false) const {
        const Json* value = get(key);
        return value != nullptr && value->type == Type::Bool ? value->boolean : fallback;
    }

    double numeric(const char* key, double fallback = 0) const {
        const Json* value = get(key);
        return value != nullptr && value->type == Type::Number ? value->number : fallback;
    }
};

class Reader {
public:
    explicit Reader(const std::string& text) : text_(text) {}

    std::optional<Json> parse() {
        Json value;
        if (!valueOf(value)) {
            return std::nullopt;
        }
        space();
        if (at_ != text_.size()) {
            return std::nullopt;
        }
        return value;
    }

private:
    void space() {
        while (at_ < text_.size() && (text_[at_] == ' ' || text_[at_] == '\n' || text_[at_] == '\r' || text_[at_] == '\t')) {
            ++at_;
        }
    }

    bool take(char expected) {
        space();
        if (at_ < text_.size() && text_[at_] == expected) {
            ++at_;
            return true;
        }
        return false;
    }

    bool literal(const char* word) {
        space();
        std::size_t length = 0;
        while (word[length] != '\0') {
            ++length;
        }
        if (text_.compare(at_, length, word) != 0) {
            return false;
        }
        at_ += length;
        return true;
    }

    bool valueOf(Json& out) {
        space();
        if (at_ >= text_.size()) {
            return false;
        }
        const char letter = text_[at_];
        if (letter == '{') {
            return objectOf(out);
        }
        if (letter == '[') {
            return arrayOf(out);
        }
        if (letter == '"') {
            out.type = Json::Type::String;
            return stringOf(out.string);
        }
        if (letter == 't' && literal("true")) {
            out.type = Json::Type::Bool;
            out.boolean = true;
            return true;
        }
        if (letter == 'f' && literal("false")) {
            out.type = Json::Type::Bool;
            out.boolean = false;
            return true;
        }
        if (letter == 'n' && literal("null")) {
            out.type = Json::Type::Null;
            return true;
        }
        return numberOf(out);
    }

    bool numberOf(Json& out) {
        space();
        const std::size_t start = at_;
        if (at_ < text_.size() && (text_[at_] == '-' || text_[at_] == '+')) {
            ++at_;
        }
        bool digits = false;
        while (at_ < text_.size() && text_[at_] >= '0' && text_[at_] <= '9') {
            ++at_;
            digits = true;
        }
        if (at_ < text_.size() && text_[at_] == '.') {
            ++at_;
            while (at_ < text_.size() && text_[at_] >= '0' && text_[at_] <= '9') {
                ++at_;
                digits = true;
            }
        }
        if (at_ < text_.size() && (text_[at_] == 'e' || text_[at_] == 'E')) {
            ++at_;
            if (at_ < text_.size() && (text_[at_] == '-' || text_[at_] == '+')) {
                ++at_;
            }
            while (at_ < text_.size() && text_[at_] >= '0' && text_[at_] <= '9') {
                ++at_;
            }
        }
        if (!digits) {
            return false;
        }
        out.type = Json::Type::Number;
        out.number = std::strtod(text_.c_str() + start, nullptr);
        return true;
    }

    static void appendUtf8(std::string& out, unsigned long point) {
        if (point <= 0x7F) {
            out.push_back(static_cast<char>(point));
        } else if (point <= 0x7FF) {
            out.push_back(static_cast<char>(0xC0 | (point >> 6)));
            out.push_back(static_cast<char>(0x80 | (point & 0x3F)));
        } else if (point <= 0xFFFF) {
            out.push_back(static_cast<char>(0xE0 | (point >> 12)));
            out.push_back(static_cast<char>(0x80 | ((point >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (point & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xF0 | (point >> 18)));
            out.push_back(static_cast<char>(0x80 | ((point >> 12) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | ((point >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (point & 0x3F)));
        }
    }

    bool hex4(unsigned long& out) {
        if (at_ + 4 > text_.size()) {
            return false;
        }
        out = 0;
        for (int index = 0; index < 4; ++index) {
            const char letter = text_[at_++];
            out <<= 4;
            if (letter >= '0' && letter <= '9') {
                out |= static_cast<unsigned long>(letter - '0');
            } else if (letter >= 'a' && letter <= 'f') {
                out |= static_cast<unsigned long>(letter - 'a' + 10);
            } else if (letter >= 'A' && letter <= 'F') {
                out |= static_cast<unsigned long>(letter - 'A' + 10);
            } else {
                return false;
            }
        }
        return true;
    }

    bool stringOf(std::string& out) {
        if (!take('"')) {
            return false;
        }
        out.clear();
        while (at_ < text_.size()) {
            const char letter = text_[at_++];
            if (letter == '"') {
                return true;
            }
            if (static_cast<unsigned char>(letter) < 0x20) {
                return false;
            }
            if (letter != '\\') {
                out.push_back(letter);
                continue;
            }
            if (at_ >= text_.size()) {
                return false;
            }
            const char escape = text_[at_++];
            switch (escape) {
            case '"': out.push_back('"'); break;
            case '\\': out.push_back('\\'); break;
            case '/': out.push_back('/'); break;
            case 'b': out.push_back('\b'); break;
            case 'f': out.push_back('\f'); break;
            case 'n': out.push_back('\n'); break;
            case 'r': out.push_back('\r'); break;
            case 't': out.push_back('\t'); break;
            case 'u': {
                unsigned long point = 0;
                if (!hex4(point)) {
                    return false;
                }
                if (point >= 0xD800 && point <= 0xDBFF) {
                    if (at_ + 2 > text_.size() || text_[at_] != '\\' || text_[at_ + 1] != 'u') {
                        return false;
                    }
                    at_ += 2;
                    unsigned long low = 0;
                    if (!hex4(low) || low < 0xDC00 || low > 0xDFFF) {
                        return false;
                    }
                    point = 0x10000 + ((point - 0xD800) << 10) + (low - 0xDC00);
                } else if (point >= 0xDC00 && point <= 0xDFFF) {
                    return false;
                }
                appendUtf8(out, point);
                break;
            }
            default: return false;
            }
        }
        return false;
    }

    bool arrayOf(Json& out) {
        if (!take('[')) {
            return false;
        }
        out.type = Json::Type::Array;
        out.array.clear();
        if (take(']')) {
            return true;
        }
        while (true) {
            Json item;
            if (!valueOf(item)) {
                return false;
            }
            out.array.push_back(std::move(item));
            if (take(',')) {
                continue;
            }
            return take(']');
        }
    }

    bool objectOf(Json& out) {
        if (!take('{')) {
            return false;
        }
        out.type = Json::Type::Object;
        out.object.clear();
        if (take('}')) {
            return true;
        }
        while (true) {
            std::string key;
            if (!stringOf(key) || !take(':')) {
                return false;
            }
            Json value;
            if (!valueOf(value)) {
                return false;
            }
            out.object[key] = std::move(value);
            if (take(',')) {
                continue;
            }
            return take('}');
        }
    }

    const std::string& text_;
    std::size_t at_ = 0;
};

bool samePermissions(const WebPermissions& left, const WebPermissions& right) {
    return left.deviceInfo == right.deviceInfo && left.files == right.files && left.clipboard == right.clipboard && left.handoff == right.handoff
        && left.screen == right.screen && left.remoteInput == right.remoteInput && left.media == right.media
        && left.notifications == right.notifications && left.deviceControl == right.deviceControl;
}

bool sameActivity(const WebActivity& left, const WebActivity& right) {
    return left.screen == right.screen && left.screenViewers == right.screenViewers && left.screenFps == right.screenFps
        && left.screenFrames == right.screenFrames && left.screenDropped == right.screenDropped
        && left.input == right.input && left.inputDropped == right.inputDropped
        && left.camera == right.camera && left.microphone == right.microphone && left.sound == right.sound
        && left.mediaAudioBlocks == right.mediaAudioBlocks && left.mediaVideoFrames == right.mediaVideoFrames
        && left.mediaVideoDropped == right.mediaVideoDropped;
}

bool sameBrowser(const WebBrowser& left, const WebBrowser& right) {
    return left.deviceId == right.deviceId && left.name == right.name && left.platform == right.platform
        && left.connected == right.connected && left.activeSessions == right.activeSessions
        && left.createdUnix == right.createdUnix && left.lastSeenUnix == right.lastSeenUnix
        && samePermissions(left.permissions, right.permissions);
}

}

WebStatus WebStatus::disabled() {
    return {};
}

WebStatus WebStatus::parse(const std::string& json) {
    const auto root = Reader(json).parse();
    if (!root || root->type != Json::Type::Object) {
        return disabled();
    }
    WebStatus status;
    status.enabled = root->flag("enabled");
    status.preferred = root->flag("preferred");
    status.url = root->text("url");
    status.bootstrapUrl = root->text("bootstrapUrl");
    status.httpsPort = static_cast<unsigned short>(root->numeric("httpsPort"));
    status.bootstrapPort = static_cast<unsigned short>(root->numeric("bootstrapPort"));
    status.pairingCode = root->text("pairingCode");
    status.pairingCodeExpiresUnix = static_cast<std::uint64_t>(root->numeric("pairingCodeExpiresUnix"));
    status.qrSvg = root->text("qrSvg");
    status.certificateFingerprint = root->text("certificateFingerprint");
    status.hostname = root->text("hostname");
    if (const Json* urls = root->get("urls"); urls != nullptr && urls->type == Json::Type::Array) {
        for (const Json& item : urls->array) {
            if (item.type == Json::Type::String) {
                status.urls.push_back(item.string);
            }
        }
    }
    if (const Json* matrix = root->get("qrMatrix"); matrix != nullptr && matrix->type == Json::Type::Array) {
        for (const Json& row : matrix->array) {
            if (row.type == Json::Type::String) {
                status.qrMatrix.push_back(row.string);
            }
        }
    }
    if (const Json* activity = root->get("activity"); activity != nullptr && activity->type == Json::Type::Object) {
        status.activity.screen = activity->flag("screen");
        status.activity.screenViewers = static_cast<int>(activity->numeric("screenViewers"));
        status.activity.screenFps = static_cast<int>(activity->numeric("screenFps"));
        status.activity.screenFrames = static_cast<std::uint64_t>(activity->numeric("screenFrames"));
        status.activity.screenDropped = static_cast<std::uint64_t>(activity->numeric("screenDropped"));
        status.activity.input = activity->flag("input");
        status.activity.inputDropped = static_cast<std::uint64_t>(activity->numeric("inputDropped"));
        status.activity.camera = activity->flag("camera");
        status.activity.microphone = activity->flag("microphone");
        status.activity.sound = activity->flag("sound");
        status.activity.mediaAudioBlocks = static_cast<std::uint64_t>(activity->numeric("mediaAudioBlocks"));
        status.activity.mediaVideoFrames = static_cast<std::uint64_t>(activity->numeric("mediaVideoFrames"));
        status.activity.mediaVideoDropped = static_cast<std::uint64_t>(activity->numeric("mediaVideoDropped"));
    }
    if (const Json* browsers = root->get("browsers"); browsers != nullptr && browsers->type == Json::Type::Array) {
        for (const Json& item : browsers->array) {
            if (item.type != Json::Type::Object) {
                continue;
            }
            WebBrowser browser;
            browser.deviceId = item.text("deviceId");
            browser.name = item.text("name");
            browser.platform = item.text("platform", "web");
            browser.connected = item.flag("connected");
            browser.activeSessions = static_cast<int>(item.numeric("activeSessions"));
            browser.createdUnix = static_cast<std::uint64_t>(item.numeric("createdUnix"));
            browser.lastSeenUnix = static_cast<std::uint64_t>(item.numeric("lastSeenUnix"));
            if (const Json* permissions = item.get("permissions"); permissions != nullptr && permissions->type == Json::Type::Object) {
                browser.permissions.deviceInfo = permissions->flag("deviceInfo", true);
                browser.permissions.files = permissions->flag("files");
                browser.permissions.clipboard = permissions->flag("clipboard");
                browser.permissions.handoff = permissions->flag("handoff");
                browser.permissions.screen = permissions->flag("screen");
                browser.permissions.remoteInput = permissions->flag("remoteInput");
                browser.permissions.media = permissions->flag("media");
                browser.permissions.notifications = permissions->flag("notifications");
                browser.permissions.deviceControl = permissions->flag("deviceControl");
            }
            status.browsers.push_back(std::move(browser));
        }
    }
    return status;
}

bool sameWebStatus(const WebStatus& left, const WebStatus& right) {
    if (left.enabled != right.enabled || left.preferred != right.preferred || left.url != right.url || left.urls != right.urls
        || left.bootstrapUrl != right.bootstrapUrl || left.httpsPort != right.httpsPort || left.bootstrapPort != right.bootstrapPort
        || left.pairingCode != right.pairingCode || left.pairingCodeExpiresUnix != right.pairingCodeExpiresUnix
        || left.qrSvg != right.qrSvg || left.qrMatrix != right.qrMatrix
        || left.certificateFingerprint != right.certificateFingerprint || left.hostname != right.hostname
        || left.browsers.size() != right.browsers.size() || !sameActivity(left.activity, right.activity)) {
        return false;
    }
    for (std::size_t index = 0; index < left.browsers.size(); ++index) {
        if (!sameBrowser(left.browsers[index], right.browsers[index])) {
            return false;
        }
    }
    return true;
}

}
