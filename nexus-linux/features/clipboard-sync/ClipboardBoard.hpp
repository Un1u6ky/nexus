#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace nexus {

struct ClipItem {
    bool image = false;
    std::string text;
    std::string file;
    std::string source = {};
    std::int64_t time = 0;
};

// Recent copies, newest first, at most ten, as on Windows and Mac.
class ClipHistory {
public:
    static constexpr std::size_t kLimit = 10;

    // Adds an item; a repeat of the newest item is skipped. Returns files that fell out.
    std::vector<std::string> add(const ClipItem& item);
    std::vector<std::string> remove(std::size_t index);
    std::vector<std::string> clear();
    const std::vector<ClipItem>& items() const { return items_; }
    void restore(std::vector<ClipItem> items);

    std::string write() const;
    static std::vector<ClipItem> read(const std::string& text);

private:
    std::vector<ClipItem> items_;
};

// Remembers what arrived from the network, so writing it to the clipboard is not sent back.
class EchoGuard {
public:
    void receivedText(const std::string& text);
    void receivedImage(std::uint64_t hash);
    bool sendText(const std::string& text);
    bool sendImage(std::uint64_t hash);

private:
    std::string text_;
    std::uint64_t image_ = 0;
    bool hasText_ = false;
    bool hasImage_ = false;
};

// The format that marks private clipboard content (a one-time code from Nexus, a password from a password
// manager), as KDE's and GNOME's clipboard managers agree on. Such content is not sent and not kept.
inline constexpr const char* kPrivateClipboardFormat = "x-kde-passwordManagerHint";
bool privateClipboard(const std::vector<std::string>& formats);

std::uint64_t hashBytes(const std::uint8_t* data, std::size_t size);
// Text over 200 MiB or empty is not sent, as on Windows.
bool sendableText(const std::string& text);
// One copied file is sent as a photo when it is an image the app can read.
bool imageFileName(const std::string& path);
// The copied files that are sent as a photo: exactly one picture file. Other copied files are not sent.
bool photoFile(const std::vector<std::string>& paths);

}
