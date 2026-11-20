#include "ClipboardBoard.hpp"

#include <algorithm>
#include <cctype>
#include <sstream>

namespace nexus {
namespace {

std::string escape(const std::string& text) {
    std::string out;
    for (const char letter : text) {
        if (letter == '\\') out += "\\\\";
        else if (letter == '\n') out += "\\n";
        else if (letter == '\t') out += "\\t";
        else out += letter;
    }
    return out;
}

std::string unescape(const std::string& text) {
    std::string out;
    for (std::size_t index = 0; index < text.size(); ++index) {
        if (text[index] == '\\' && index + 1 < text.size()) {
            const char next = text[++index];
            out += next == 'n' ? '\n' : next == 't' ? '\t' : next;
        } else {
            out += text[index];
        }
    }
    return out;
}

}

std::vector<std::string> ClipHistory::add(const ClipItem& item) {
    std::vector<std::string> dropped;
    if (!items_.empty()) {
        const auto& top = items_.front();
        if (top.image == item.image && !item.image && top.text == item.text) {
            return dropped;
        }
    }
    items_.insert(items_.begin(), item);
    while (items_.size() > kLimit) {
        if (items_.back().image && !items_.back().file.empty()) {
            dropped.push_back(items_.back().file);
        }
        items_.pop_back();
    }
    return dropped;
}

void ClipHistory::restore(std::vector<ClipItem> items) {
    items_ = std::move(items);
    if (items_.size() > kLimit) {
        items_.resize(kLimit);
    }
}

std::string ClipHistory::write() const {
    std::string text;
    for (const auto& item : items_) {
        text += (item.image ? "image\t" + escape(item.file) : "text\t" + escape(item.text)) + "\n";
    }
    return text;
}

std::vector<ClipItem> ClipHistory::read(const std::string& text) {
    std::vector<ClipItem> items;
    std::istringstream lines(text);
    std::string line;
    while (std::getline(lines, line)) {
        const auto tab = line.find('\t');
        if (tab == std::string::npos) {
            continue;
        }
        const std::string kind = line.substr(0, tab);
        const std::string value = unescape(line.substr(tab + 1));
        if (kind == "text") items.push_back({false, value, {}});
        else if (kind == "image") items.push_back({true, {}, value});
    }
    return items;
}

void EchoGuard::receivedText(const std::string& text) {
    text_ = text;
    hasText_ = true;
}

void EchoGuard::receivedImage(std::uint64_t hash) {
    image_ = hash;
    hasImage_ = true;
}

bool EchoGuard::sendText(const std::string& text) {
    if (hasText_ && text == text_) {
        hasText_ = false;
        return false;
    }
    hasText_ = false;
    return sendableText(text);
}

bool EchoGuard::sendImage(std::uint64_t hash) {
    if (hasImage_ && hash == image_) {
        hasImage_ = false;
        return false;
    }
    hasImage_ = false;
    return true;
}

std::uint64_t hashBytes(const std::uint8_t* data, std::size_t size) {
    std::uint64_t hash = 1469598103934665603ull;
    for (std::size_t index = 0; index < size; ++index) {
        hash ^= data[index];
        hash *= 1099511628211ull;
    }
    return hash;
}

bool sendableText(const std::string& text) {
    return !text.empty() && text.size() <= 200u * 1024u * 1024u;
}

bool imageFileName(const std::string& path) {
    const auto dot = path.find_last_of('.');
    if (dot == std::string::npos) {
        return false;
    }
    std::string ext = path.substr(dot + 1);
    std::transform(ext.begin(), ext.end(), ext.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return ext == "png" || ext == "jpg" || ext == "jpeg" || ext == "heic" || ext == "tif" || ext == "tiff" || ext == "gif" || ext == "webp" || ext == "bmp";
}

bool photoFile(const std::vector<std::string>& paths) {
    return paths.size() == 1 && imageFileName(paths.front());
}

bool privateClipboard(const std::vector<std::string>& formats) {
    for (const auto& format : formats) {
        if (format == kPrivateClipboardFormat) {
            return true;
        }
    }
    return false;
}

}
