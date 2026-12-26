#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

// Apple Notification Center Service, the published Bluetooth LE protocol an iPhone offers to
// accessories. The iPhone is the GATT server, this PC the client. Byte layouts follow Apple's
// ANCS specification, the same as Nexus.PhoneNotifications on Windows.
inline constexpr const char* kAncsService = "7905f431-b5ce-4e99-a40f-4b1e122d00d0";
inline constexpr const char* kAncsNotificationSource = "9fbf120d-6301-42d9-8c58-25e699a21dbd";
inline constexpr const char* kAncsControlPoint = "69d1d8f3-45e1-49a8-9821-9bbdfdaad9d9";
inline constexpr const char* kAncsDataSource = "22eac6e9-24d6-4bb5-be44-b36ace7c7bfb";

inline constexpr std::uint16_t kAncsTitleLength = 128;
inline constexpr std::uint16_t kAncsSubtitleLength = 128;
inline constexpr std::uint16_t kAncsMessageLength = 1024;

enum class AncsEventKind : std::uint8_t { Added = 0, Modified = 1, Removed = 2 };

enum AncsEventFlag : std::uint8_t {
    kAncsSilent = 1 << 0,
    kAncsImportant = 1 << 1,
    kAncsPreExisting = 1 << 2,
    kAncsPositiveAction = 1 << 3,
    kAncsNegativeAction = 1 << 4,
};

inline constexpr std::uint8_t kAncsIncomingCall = 1;
inline constexpr std::uint8_t kAncsMissedCall = 2;

// Attribute numbers of a notification; the app's display name is attribute 0 of an app answer.
enum AncsAttribute : std::uint8_t {
    kAncsAppIdentifier = 0,
    kAncsTitle = 1,
    kAncsSubtitle = 2,
    kAncsMessage = 3,
    kAncsDate = 5,
    kAncsPositiveLabel = 6,
    kAncsNegativeLabel = 7,
};

// One Notification Source event: eight bytes.
struct AncsEvent {
    AncsEventKind kind = AncsEventKind::Added;
    std::uint8_t flags = 0;
    std::uint8_t category = 0;
    std::uint8_t categoryCount = 0;
    std::uint32_t uid = 0;

    bool has(AncsEventFlag flag) const { return (flags & flag) != 0; }
};

std::optional<AncsEvent> parseAncsEvent(const std::vector<std::uint8_t>& data);

// Control Point requests. The attributes asked for every notification are, in this order: app
// identifier, title, subtitle, message, date, and the two action labels.
std::vector<std::uint8_t> ancsGetNotificationAttributes(std::uint32_t uid);
std::vector<std::uint8_t> ancsGetAppAttributes(const std::string& appIdentifier);
std::vector<std::uint8_t> ancsPerformAction(std::uint32_t uid, bool positive);

// A finished Data Source answer: the notification it is for (or the app) and the attribute texts.
struct AncsResponse {
    bool app = false;
    std::uint32_t uid = 0;
    std::string appIdentifier;
    std::map<std::uint8_t, std::string> attributes;

    std::string get(std::uint8_t attribute) const;
};

// The Data Source splits a long answer across several GATT notifications. This collects the
// pieces of the one answer that is pending until every asked attribute is in.
class AncsAssembler {
public:
    void expectNotification();
    void expectApp();
    void reset();
    bool waiting() const { return waiting_; }
    // Adds one Data Source packet. The answer once it is whole.
    std::optional<AncsResponse> add(const std::vector<std::uint8_t>& packet);

private:
    std::optional<AncsResponse> parse() const;

    std::vector<std::uint8_t> buffer_;
    bool waiting_ = false;
    bool app_ = false;
    std::size_t expected_ = 0;
};

// The Date attribute, yyyyMMdd'T'HHmmSS in the iPhone's local time, as unix seconds.
std::optional<std::uint64_t> ancsDate(const std::string& text);

// What the Control Point answered to a bad request: GATT errors 0xA0 to 0xA3. Empty for another code.
std::string ancsErrorText(std::uint8_t code);

// "com.apple.MobileSMS" becomes "MobileSMS" when the iPhone gives no display name.
std::string ancsAppFallback(const std::string& appIdentifier);

// Whether a Bluetooth name reads as an iPhone or an iPad.
bool looksLikeIphone(const std::string& name);

// One iPhone notification as the page and the desktop notification show it.
struct IphoneNotification {
    std::uint32_t uid = 0;
    std::string app;
    std::string title;
    std::string subtitle;
    std::string message;
    std::uint64_t time = 0;
    bool call = false;
    bool missed = false;
    bool silent = false;
    bool preExisting = false;
    // Empty when the iPhone offers no such action.
    std::string positive;
    std::string negative;

    // The heading: a message with no title falls back to the app.
    std::string heading() const { return title.empty() ? app : title; }
    // The message, preceded by the subtitle when there is one.
    std::string body() const { return subtitle.empty() ? message : message.empty() ? subtitle : subtitle + "\n" + message; }
};

// `now` stands in when the iPhone gave no date. A notification without its labels still gets them
// when its flags allow the action: Answer and Decline for a call, OK and Clear for the rest.
IphoneNotification iphoneNotification(const AncsEvent& event, const AncsResponse& response, const std::string& app, std::uint64_t now);

}
