#include "WebRuntime.hpp"

#include "Core.hpp"
#include "DesktopPortal.hpp"
#include "DesktopViewer.hpp"
#include "MacKeys.hpp"
#include "Session.hpp"
#include "CameraDecoder.hpp"
#include "Uuid.hpp"
#include "nexus.h"

#include <QDateTime>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMetaObject>
#include <QScreen>

#include <linux/input-event-codes.h>
#include <xkbcommon/xkbcommon.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <map>
#include <optional>
#include <string>
#include <tuple>

namespace nexus {
namespace {

std::int64_t nowMs() {
    return QDateTime::currentMSecsSinceEpoch();
}

std::tuple<int, int, int> quality(int width, int height, int fps) {
    int outW = 1280, outH = 720;
    if (width >= 3000 || height >= 2000) {
        outW = 3840;
        outH = 2160;
    } else if (width >= 2000 || height >= 1300) {
        outW = 2560;
        outH = 1440;
    } else if (width >= 1700 || height >= 1000) {
        outW = 1920;
        outH = 1080;
    }
    const int rate = fps >= 90 ? 120 : fps >= 45 ? 60 : 30;
    return {outW, outH, rate};
}

std::tuple<int, int, int> lowerQuality(int width, int height, int fps) {
    if (fps >= 120) return {width, height, 60};
    if (fps >= 60 && width >= 3840) return {2560, 1440, 60};
    if (fps >= 60 && width >= 2560) return {1920, 1080, 60};
    if (fps >= 60 && width >= 1920) return {1280, 720, 60};
    if (fps >= 60) return {width, height, 30};
    if (width >= 1920) return {1280, 720, 30};
    return {width, height, 30};
}

bool h264HasKeyframe(const Bytes& access) {
    for (std::size_t index = 0; index + 4 < access.size(); ++index) {
        if (access[index] == 0 && access[index + 1] == 0 && (access[index + 2] == 1 || (access[index + 2] == 0 && access[index + 3] == 1))) {
            const std::size_t header = index + (access[index + 2] == 1 ? 3 : 4);
            if (header < access.size() && (access[header] & 0x1f) == 5) {
                return true;
            }
        }
    }
    return false;
}

int keyCode(const QString& code) {
    if (code.size() == 4 && code.startsWith("Key") && code[3] >= 'A' && code[3] <= 'Z') {
        return KEY_A + (code[3].unicode() - 'A');
    }
    if (code.size() == 6 && code.startsWith("Digit") && code[5] >= '0' && code[5] <= '9') {
        switch (code[5].unicode()) {
        case '1': return KEY_1;
        case '2': return KEY_2;
        case '3': return KEY_3;
        case '4': return KEY_4;
        case '5': return KEY_5;
        case '6': return KEY_6;
        case '7': return KEY_7;
        case '8': return KEY_8;
        case '9': return KEY_9;
        default: return KEY_0;
        }
    }
    static const std::map<QString, int> keys = {
        {"Space", KEY_SPACE}, {"Enter", KEY_ENTER}, {"NumpadEnter", KEY_ENTER}, {"Tab", KEY_TAB},
        {"Backspace", KEY_BACKSPACE}, {"Escape", KEY_ESC}, {"Delete", KEY_DELETE},
        {"Home", KEY_HOME}, {"End", KEY_END}, {"PageUp", KEY_PAGEUP}, {"PageDown", KEY_PAGEDOWN},
        {"ArrowLeft", KEY_LEFT}, {"ArrowRight", KEY_RIGHT}, {"ArrowUp", KEY_UP}, {"ArrowDown", KEY_DOWN},
        {"ShiftLeft", KEY_LEFTSHIFT}, {"ShiftRight", KEY_RIGHTSHIFT},
        {"ControlLeft", KEY_LEFTCTRL}, {"ControlRight", KEY_RIGHTCTRL},
        {"AltLeft", KEY_LEFTALT}, {"AltRight", KEY_RIGHTALT},
        {"MetaLeft", KEY_LEFTMETA}, {"MetaRight", KEY_RIGHTMETA},
        {"CapsLock", KEY_CAPSLOCK}, {"Minus", KEY_MINUS}, {"Equal", KEY_EQUAL},
        {"BracketLeft", KEY_LEFTBRACE}, {"BracketRight", KEY_RIGHTBRACE}, {"Backslash", KEY_BACKSLASH},
        {"Semicolon", KEY_SEMICOLON}, {"Quote", KEY_APOSTROPHE}, {"Backquote", KEY_GRAVE},
        {"Comma", KEY_COMMA}, {"Period", KEY_DOT}, {"Slash", KEY_SLASH},
        {"F1", KEY_F1}, {"F2", KEY_F2}, {"F3", KEY_F3}, {"F4", KEY_F4}, {"F5", KEY_F5}, {"F6", KEY_F6},
        {"F7", KEY_F7}, {"F8", KEY_F8}, {"F9", KEY_F9}, {"F10", KEY_F10}, {"F11", KEY_F11}, {"F12", KEY_F12},
        {"Numpad0", KEY_KP0}, {"Numpad1", KEY_KP1}, {"Numpad2", KEY_KP2}, {"Numpad3", KEY_KP3},
        {"Numpad4", KEY_KP4}, {"Numpad5", KEY_KP5}, {"Numpad6", KEY_KP6}, {"Numpad7", KEY_KP7},
        {"Numpad8", KEY_KP8}, {"Numpad9", KEY_KP9}, {"NumpadAdd", KEY_KPPLUS}, {"NumpadSubtract", KEY_KPMINUS},
        {"NumpadMultiply", KEY_KPASTERISK}, {"NumpadDivide", KEY_KPSLASH}, {"NumpadDecimal", KEY_KPDOT},
    };
    const auto found = keys.find(code);
    return found == keys.end() ? 0 : found->second;
}

int mouseButton(int button) {
    switch (button) {
    case 1: return BTN_RIGHT;
    case 2: return BTN_MIDDLE;
    default: return BTN_LEFT;
    }
}

std::uint8_t relayModifiers(const QJsonArray& modifiers) {
    std::uint8_t mask = 0;
    for (const auto& entry : modifiers) {
        const QString name = entry.toString().toLower();
        if (name == "shift") mask |= mackeys::kShift;
        else if (name == "control" || name == "ctrl") mask |= mackeys::kControl;
        else if (name == "alt" || name == "option") mask |= mackeys::kOption;
        else if (name == "cmd" || name == "command" || name == "meta") mask |= mackeys::kCommand;
        else if (name == "caps" || name == "capslock") mask |= mackeys::kCaps;
    }
    return mask;
}

/// Browser text to a Mac key position (NXRD carries Mac key codes) and whether Shift is needed.
std::optional<std::pair<std::uint16_t, bool>> relayTextKey(char32_t character) {
    int evdev = 0;
    bool shift = false;
    if (character >= 'a' && character <= 'z') {
        evdev = int(KEY_A + (character - 'a'));
    } else if (character >= 'A' && character <= 'Z') {
        evdev = int(KEY_A + (character - 'A'));
        shift = true;
    } else if (character >= '0' && character <= '9') {
        static const int digits[] = {KEY_0, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9};
        evdev = digits[character - '0'];
    } else {
        auto cyrillic = [](char32_t c, bool& upper) -> int {
            upper = false;
            if (c >= 0x0410 && c <= 0x042F) {
                upper = true;
                c += 0x20;
            }
            switch (c) {
            case 0x0439: return KEY_Q;
            case 0x0446: return KEY_W;
            case 0x0443: return KEY_E;
            case 0x043A: return KEY_R;
            case 0x0435: return KEY_T;
            case 0x043D: return KEY_Y;
            case 0x0433: return KEY_U;
            case 0x0448: return KEY_I;
            case 0x0449: return KEY_O;
            case 0x0437: return KEY_P;
            case 0x0445: return KEY_LEFTBRACE;
            case 0x044A: return KEY_RIGHTBRACE;
            case 0x0444: return KEY_A;
            case 0x044B: return KEY_S;
            case 0x0432: return KEY_D;
            case 0x0430: return KEY_F;
            case 0x043F: return KEY_G;
            case 0x0440: return KEY_H;
            case 0x043E: return KEY_J;
            case 0x043B: return KEY_L;
            case 0x0434: return KEY_K;
            case 0x0436: return KEY_SEMICOLON;
            case 0x044D: return KEY_APOSTROPHE;
            case 0x044F: return KEY_Z;
            case 0x0447: return KEY_X;
            case 0x0441: return KEY_C;
            case 0x043C: return KEY_V;
            case 0x0438: return KEY_B;
            case 0x0442: return KEY_N;
            case 0x044C: return KEY_M;
            case 0x0431: return KEY_COMMA;
            case 0x044E: return KEY_DOT;
            case 0x0451: return KEY_GRAVE;
            default: return 0;
            }
        };
        bool upper = false;
        switch (character) {
        case '!': evdev = KEY_1; shift = true; break;
        case '@': evdev = KEY_2; shift = true; break;
        case '#': evdev = KEY_3; shift = true; break;
        case '$': evdev = KEY_4; shift = true; break;
        case '%': evdev = KEY_5; shift = true; break;
        case '^': evdev = KEY_6; shift = true; break;
        case '&': evdev = KEY_7; shift = true; break;
        case '*': evdev = KEY_8; shift = true; break;
        case '(': evdev = KEY_9; shift = true; break;
        case ')': evdev = KEY_0; shift = true; break;
        case '-': evdev = KEY_MINUS; break;
        case '_': evdev = KEY_MINUS; shift = true; break;
        case '=': evdev = KEY_EQUAL; break;
        case '+': evdev = KEY_EQUAL; shift = true; break;
        case '[': evdev = KEY_LEFTBRACE; break;
        case '{': evdev = KEY_LEFTBRACE; shift = true; break;
        case ']': evdev = KEY_RIGHTBRACE; break;
        case '}': evdev = KEY_RIGHTBRACE; shift = true; break;
        case '\\': evdev = KEY_BACKSLASH; break;
        case '|': evdev = KEY_BACKSLASH; shift = true; break;
        case ';': evdev = KEY_SEMICOLON; break;
        case ':': evdev = KEY_SEMICOLON; shift = true; break;
        case '\'': evdev = KEY_APOSTROPHE; break;
        case '"': evdev = KEY_APOSTROPHE; shift = true; break;
        case ',': evdev = KEY_COMMA; break;
        case '<': evdev = KEY_COMMA; shift = true; break;
        case '.': evdev = KEY_DOT; break;
        case '>': evdev = KEY_DOT; shift = true; break;
        case '/': evdev = KEY_SLASH; break;
        case '?': evdev = KEY_SLASH; shift = true; break;
        case '`': evdev = KEY_GRAVE; break;
        case '~': evdev = KEY_GRAVE; shift = true; break;
        case ' ': evdev = KEY_SPACE; break;
        case '\n':
        case '\r': evdev = KEY_ENTER; break;
        case '\t': evdev = KEY_TAB; break;
        default:
            evdev = cyrillic(character, upper);
            shift = upper;
            break;
        }
    }
    if (evdev == 0) {
        return std::nullopt;
    }
    const auto mac = mackeys::fromEvdev(static_cast<std::uint16_t>(evdev));
    if (!mac) {
        return std::nullopt;
    }
    return std::make_pair(*mac, shift);
}

}  // namespace

struct RemoteScreen {
    QString device;
    DesktopViewer* viewer = nullptr;
    std::shared_ptr<Core> core;
    std::mutex encoderLock;
    HevcEncoder encoder;
    std::atomic<bool> stopping{false};
    std::atomic<bool> keyframeWanted{true};
    bool screen = false;
    bool inputActive = false;
    int width = 1920;
    int height = 1080;
    int fps = 60;
    double pointerX = 0.5;
    double pointerY = 0.5;
    std::set<int> heldButtons;
    std::set<std::uint16_t> heldKeys;
    std::int64_t lastInputMs = 0;
    bool reported = false;
};

void encodeRemoteFrame(const std::shared_ptr<RemoteScreen>& session, const AVFrame* source) {
    if (session->stopping.load() || !session->screen || source == nullptr) {
        return;
    }
    bool keyframe = session->keyframeWanted.exchange(false);
    std::lock_guard<std::mutex> guard(session->encoderLock);
    if (session->stopping.load() || !session->screen) {
        return;
    }
    const int width = session->width;
    const int height = session->height;
    const int fps = session->fps;
    if (!session->encoder.isOpen() || !session->encoder.h264() || session->encoder.width() != width || session->encoder.height() != height) {
        if (!session->encoder.open(width, height, fps, true)) {
            if (session->core) {
                session->core->webReportError("core", "No H.264 encoder could start.");
            }
            return;
        }
        keyframe = true;
    }
    const auto units = session->encoder.encodeFrame(source, keyframe);
    if (units.empty()) {
        return;
    }
    const std::uint64_t micros = static_cast<std::uint64_t>(QDateTime::currentMSecsSinceEpoch()) * 1000;
    for (const auto& unit : units) {
        if (unit.empty()) continue;
        if (session->core) {
            session->core->webScreenFrame(unit.data(), unit.size(), micros, h264HasKeyframe(unit), static_cast<std::uint16_t>(width), static_cast<std::uint16_t>(height), static_cast<std::uint16_t>(fps));
        }
    }
}

WebRuntime::WebRuntime(Session* session, MicrophonePush pushMicrophone, MicrophoneReset resetMicrophone,
    SoundStart startSound, SoundMute muteSound, SoundStop stopSound, QObject* parent)
    : QObject(parent), session_(session), pushMicrophone_(std::move(pushMicrophone)), resetMicrophone_(std::move(resetMicrophone)),
      startSound_(std::move(startSound)), muteSound_(std::move(muteSound)), stopSound_(std::move(stopSound)) {
    portal_ = new DesktopPortal(session_->dataDir() + "/web-portal-token.txt", this);
    connect(portal_, &DesktopPortal::closed, this, &WebRuntime::portalClosed);
    connect(session_, &Session::webScreen, this, &WebRuntime::screenEvent);
    connect(session_, &Session::webInput, this, &WebRuntime::inputEvent);
    connect(session_, &Session::webMedia, this, &WebRuntime::mediaEvent);
    connect(session_, &Session::webSound, this, &WebRuntime::soundEvent);
    connect(session_, &Session::closing, this, [this] { stopAll(); });
    inputTimer_.setSingleShot(true);
    inputTimer_.setInterval(2000);
    connect(&inputTimer_, &QTimer::timeout, this, &WebRuntime::releaseInput);
    session_->setWebMediaHandler([this](const NexusMediaC& event) { webMediaNotice(event); });
    stream_.onFrame = [this](const std::uint8_t* pixels, int width, int height, int stride, int format) {
        screenFrame(pixels, width, height, stride, format);
    };
}

WebRuntime::~WebRuntime() {
    stopAll();
    session_->setWebMediaHandler({});
}

void WebRuntime::stopAll() {
    if (closing_) {
        return;
    }
    closing_ = true;
    {
        std::lock_guard<std::mutex> guard(mediaRelayLock_);
        if (!mediaRelayTarget_.isEmpty()) {
            session_->sendFeature(mediaRelayTarget_, "{\"feature\":\"camera\",\"kind\":\"web-stop\"}");
            if (mediaRelaySending_) {
                if (auto* core = session_->core()) {
                    nexus_media_stop(core->raw());
                }
                mediaRelaySending_ = false;
            }
            mediaRelayTarget_.clear();
            mediaRelayCamera_ = mediaRelayMicrophone_ = false;
        }
    }
    stopAllRemoteScreens();
    {
        std::vector<QString> all;
        for (const auto& [id, remote] : remote_) all.push_back(id);
        for (const auto& id : all) stopRemoteSession(id);
    }
    stopScreen();
    stopInput();
    if (soundActive_) {
        soundActive_ = false;
        if (stopSound_) stopSound_();
    }
    camera_.reset();
    cameraActive_ = false;
    microphoneActive_ = false;
    portal_->stop();
}

// ---------- Screen ----------

void WebRuntime::screenEvent(const QString& json) {
    if (closing_) {
        return;
    }
    const auto value = QJsonDocument::fromJson(json.toUtf8()).object();
    const QString device = value.value("device").toString();
    if (!device.isEmpty() && device != session_->localId()) {
        remoteScreenEvent(device, value);
        return;
    }
    const QString action = value.value("action").toString();
    if (action == "stop") {
        stopAllRemoteScreens();
    }
    if (action == "start") {
        int width = value.value("width").toInt(1920);
        int height = value.value("height").toInt(1080);
        int fps = value.value("fps").toInt(60);
        const auto size = quality(width, height, fps);
        startScreen(std::get<0>(size), std::get<1>(size), std::get<2>(size), value.value("virtual").toBool(false));
    } else if (action == "stop") {
        stopScreen();
    } else if (action == "keyframe" || action == "refresh") {
        keyframeWanted_.store(true);
    } else if (action == "quality") {
        int width = value.value("width").toInt(screenWidth_);
        int height = value.value("height").toInt(screenHeight_);
        int fps = value.value("fps").toInt(screenFps_);
        const auto size = quality(width, height, fps);
        if (!screenActive_) {
            startScreen(std::get<0>(size), std::get<1>(size), std::get<2>(size), screenVirtual_);
            return;
        }
        if (screenVirtual_) {
            startScreen(std::get<0>(size), std::get<1>(size), std::get<2>(size), true);
            return;
        }
        std::lock_guard<std::mutex> guard(screenLock_);
        screenWidth_ = std::get<0>(size);
        screenHeight_ = std::get<1>(size);
        screenFps_ = std::get<2>(size);
        keyframeWanted_.store(true);
    } else if (action == "stats") {
        adaptScreen(value);
    }
}

void WebRuntime::adaptScreen(const QJsonObject& message) {
    if (screenVirtual_) {
        return;
    }
    const int dropped = message.value("dropped").toInt();
    const double latency = message.value("latencyMs").toDouble();
    const int queue = message.value("queue").toInt();
    if (dropped <= 2 && latency <= 250 && queue <= 2) {
        return;
    }
    const std::int64_t now = nowMs();
    if (now - lastAdaptMs_ < 4000) {
        return;
    }
    lastAdaptMs_ = now;
    const auto next = lowerQuality(screenWidth_, screenHeight_, screenFps_);
    if (next == std::make_tuple(screenWidth_, screenHeight_, screenFps_)) {
        return;
    }
    std::lock_guard<std::mutex> guard(screenLock_);
    screenWidth_ = std::get<0>(next);
    screenHeight_ = std::get<1>(next);
    screenFps_ = std::get<2>(next);
    keyframeWanted_.store(true);
}

void WebRuntime::startScreen(int width, int height, int fps, bool virtualDisplay) {
    stopScreen();
    screenVirtual_ = virtualDisplay;
    {
        std::lock_guard<std::mutex> guard(screenLock_);
        screenWidth_ = width;
        screenHeight_ = height;
        screenFps_ = fps;
        frameFresh_ = false;
        latest_.pixels.clear();
    }
    screenStarting_ = true;
    openScreenPortal();
}

void WebRuntime::openScreenPortal() {
    auto done = [this](bool ok, const QString& error) {
        screenStarting_ = false;
        if (closing_) {
            return;
        }
        if (!ok) {
            if (auto* core = session_->core()) {
                core->webReportError(screenVirtual_ ? "core" : "no_screen_recording", error.toStdString());
            }
            return;
        }
        bindScreenStream();
    };
    if (screenVirtual_) {
        portal_->startVirtual(done);
    } else {
        portal_->start(true, done);
    }
}

void WebRuntime::bindScreenStream() {
    const int fd = portal_->pipeWireFd();
    const int askWidth = screenVirtual_ ? screenWidth_ : 0;
    const int askHeight = screenVirtual_ ? screenHeight_ : 0;
    if (fd < 0 || !stream_.open(fd, portal_->node(), screenFps_, askWidth, askHeight)) {
        if (auto* core = session_->core()) {
            core->webReportError("core", "The screen stream could not open.");
        }
        return;
    }
    screenActive_ = true;
    keyframeWanted_.store(true);
    screenRunning_.store(true);
    screenThread_ = std::thread([this] { screenEncodeLoop(); });
}

void WebRuntime::stopScreen() {
    if (!screenActive_ && !screenStarting_) {
        screenVirtual_ = false;
        return;
    }
    screenActive_ = false;
    screenStarting_ = false;
    screenVirtual_ = false;
    screenRunning_.store(false);
    screenWake_.notify_all();
    if (screenThread_.joinable()) {
        screenThread_.join();
    }
    stream_.close();
    encoder_.close();
    if (!inputActive_) {
        portal_->stop();
    }
}

void WebRuntime::screenFrame(const std::uint8_t* pixels, int width, int height, int stride, int format) {
    if (!screenRunning_.load() || width <= 0 || height <= 0) {
        return;
    }
    std::lock_guard<std::mutex> guard(screenLock_);
    latest_.width = width;
    latest_.height = height;
    latest_.stride = stride;
    latest_.pixelFormat = format;
    latest_.pixels.assign(pixels, pixels + static_cast<std::size_t>(stride) * height);
    frameFresh_ = true;
    screenWake_.notify_one();
}

void WebRuntime::screenEncodeLoop() {
    auto core = session_->sharedCore();
    ScreenFrame frame;
    while (screenRunning_.load()) {
        {
            std::unique_lock<std::mutex> lock(screenLock_);
            screenWake_.wait_for(lock, std::chrono::milliseconds(100), [this] { return frameFresh_ || !screenRunning_.load(); });
            if (!screenRunning_.load()) {
                break;
            }
            if (!frameFresh_) {
                continue;
            }
            frame = latest_;
            frameFresh_ = false;
        }
        int width = 0;
        int height = 0;
        int fps = 60;
        {
            std::lock_guard<std::mutex> guard(screenLock_);
            width = screenWidth_;
            height = screenHeight_;
            fps = screenFps_;
        }
        if (!encoder_.isOpen() || !encoder_.h264() || encoder_.width() != width || encoder_.height() != height) {
            if (!encoder_.open(width, height, fps, true)) {
                if (core) core->webReportError("core", "No H.264 encoder could start.");
                std::this_thread::sleep_for(std::chrono::milliseconds(500));
                continue;
            }
            keyframeWanted_.store(true);
        }
        const bool key = keyframeWanted_.exchange(false);
        const auto units = encoder_.encode(frame.pixels.data(), frame.width, frame.height, frame.stride, frame.pixelFormat, key);
        if (units.empty()) {
            continue;
        }
        const std::uint64_t micros = static_cast<std::uint64_t>(QDateTime::currentMSecsSinceEpoch()) * 1000;
        for (const auto& unit : units) {
            if (unit.empty()) continue;
            if (core) {
                core->webScreenFrame(unit.data(), unit.size(), micros, h264HasKeyframe(unit), static_cast<std::uint16_t>(width), static_cast<std::uint16_t>(height), static_cast<std::uint16_t>(fps));
            }
        }
    }
}

// ---------- Input ----------

void WebRuntime::inputEvent(const QString& json) {
    if (closing_) {
        return;
    }
    const auto value = QJsonDocument::fromJson(json.toUtf8()).object();
    const QString kind = value.value("kind").toString();
    const QString device = value.value("device").toString();
    if (!device.isEmpty() && device != session_->localId()) {
        remoteInputEvent(device, value);
        return;
    }
    if (kind == "control") {
        const QString action = value.value("action").toString();
        if (action == "release" || action == "stop") {
            const auto keys = [this] {
                std::vector<QString> list;
                for (const auto& [id, session] : remote_) {
                    if (session->inputActive) list.push_back(id);
                }
                return list;
            }();
            for (const auto& id : keys) {
                const auto found = remote_.find(id);
                if (found == remote_.end()) continue;
                releaseRemoteInput(found->second);
                if (action == "stop") {
                    found->second->inputActive = false;
                    if (!found->second->screen) {
                        stopRemoteSession(id);
                    }
                }
            }
        }
    }
    if (kind == "control") {
        const QString action = value.value("action").toString();
        if (action == "start") {
            beginInput();
        } else if (action == "stop") {
            stopInput();
        } else if (action == "release") {
            releaseInput();
        }
        return;
    }
    if (!inputActive_ || !portal_->running()) {
        return;
    }
    injectInput(value);
    inputTimer_.start();
}

void WebRuntime::beginInput() {
    if (inputActive_ || inputStarting_) {
        return;
    }
    if (portal_->running()) {
        inputActive_ = true;
        return;
    }
    inputStarting_ = true;
    portal_->start(false, [this](bool ok, const QString& error) {
        inputStarting_ = false;
        if (closing_) {
            return;
        }
        if (!ok) {
            if (auto* core = session_->core()) {
                core->webReportError("no_accessibility", error.toStdString());
            }
            return;
        }
        inputActive_ = true;
    });
}

void WebRuntime::stopInput() {
    releaseInput();
    inputActive_ = false;
    inputStarting_ = false;
    inputTimer_.stop();
    if (!screenActive_ && portal_->running()) {
        portal_->stop();
    }
}

void WebRuntime::releaseInput() {
    for (const int button : heldButtons_) {
        portal_->button(button, false);
    }
    heldButtons_.clear();
    for (const int key : heldKeys_) {
        portal_->key(key, false);
    }
    heldKeys_.clear();
    for (const int key : {KEY_LEFTSHIFT, KEY_RIGHTSHIFT, KEY_LEFTCTRL, KEY_LEFTALT, KEY_LEFTMETA}) {
        portal_->key(key, false);
    }
}

void WebRuntime::injectInput(const QJsonObject& message) {
    const QString kind = message.value("kind").toString();
    if (kind == "pointer") {
        double x = message.contains("x") ? message.value("x").toDouble(pointerX_) : pointerX_;
        double y = message.contains("y") ? message.value("y").toDouble(pointerY_) : pointerY_;
        x = std::clamp(x, 0.0, 1.0);
        y = std::clamp(y, 0.0, 1.0);
        const QSize screen = QGuiApplication::primaryScreen() != nullptr ? QGuiApplication::primaryScreen()->geometry().size() : QSize(1920, 1080);
        const QString action = message.value("action").toString();
        if (action == "move") {
            portal_->moveBy((x - pointerX_) * screen.width(), (y - pointerY_) * screen.height());
        } else if (action == "button") {
            const int button = mouseButton(message.value("button").toInt(0));
            const bool down = message.value("pressed").toBool(false);
            if (down) heldButtons_.insert(button);
            else heldButtons_.erase(button);
            portal_->button(button, down);
        } else if (action == "wheel") {
            const double delta = message.value("delta").toDouble();
            const double deltaX = message.value("deltaX").toDouble();
            portal_->scroll(deltaX * 10, delta * 10);
        }
        pointerX_ = x;
        pointerY_ = y;
    } else if (kind == "key") {
        const QString action = message.value("action").toString();
        if (action == "text") {
            const QString text = message.value("text").toString();
            for (const auto codepoint : text.toUcs4()) {
                const auto keysym = xkb_utf32_to_keysym(codepoint);
                portal_->keysym(keysym, true);
                portal_->keysym(keysym, false);
            }
        } else if (action == "down" || action == "up") {
            const int code = keyCode(message.value("code").toString());
            if (code == 0) return;
            const bool down = action == "down";
            const QJsonArray modifiers = message.value("modifiers").toArray();
            const auto pressModifiers = [&](bool pressed) {
                for (const auto& entry : modifiers) {
                    const QString name = entry.toString().toLower();
                    if (name == "shift") portal_->key(KEY_LEFTSHIFT, pressed);
                    else if (name == "control" || name == "ctrl") portal_->key(KEY_LEFTCTRL, pressed);
                    else if (name == "alt" || name == "option") portal_->key(KEY_LEFTALT, pressed);
                    else if (name == "cmd" || name == "command" || name == "meta") portal_->key(KEY_LEFTMETA, pressed);
                }
            };
            if (down) {
                pressModifiers(true);
                heldKeys_.insert(code);
                portal_->key(code, true);
            } else {
                portal_->key(code, false);
                pressModifiers(false);
                heldKeys_.erase(code);
            }
        }
    }
}

void WebRuntime::portalClosed() {
    inputActive_ = false;
    inputStarting_ = false;
    releaseInput();
    if (screenActive_) {
        stopScreen();
        if (auto* core = session_->core()) {
            core->webReportError("core", "The screen sharing session ended.");
        }
    }
}

// ---------- Remote screen and input of another PC ----------

std::shared_ptr<RemoteScreen> WebRuntime::ensureRemoteSession(const QString& device, bool display, int width, int height) {
    const auto existing = remote_.find(device);
    if (existing != remote_.end()) {
        return existing->second;
    }
    const Device* peer = session_->device(device);
    if (peer == nullptr || peer->trust != 1 || !peer->online || peer->host.empty() || peer->port <= 0) {
        return nullptr;
    }
    QString host = QString::fromStdString(peer->host);
    const int comma = host.indexOf(',');
    if (comma >= 0) host = host.left(comma);
    host = host.trimmed();
    if (host.isEmpty()) {
        return nullptr;
    }
    auto created = std::make_shared<RemoteScreen>();
    created->device = device;
    created->core = session_->sharedCore();
    if (display) {
        created->width = width;
        created->height = height;
    }
    auto* viewer = new DesktopViewer(session_, device, QString::fromStdString(peer->name), host, nullptr, display, display ? QSize(width, height) : QSize(), true);
    created->viewer = viewer;
    std::weak_ptr<RemoteScreen> weak = created;
    viewer->setRelaySink([weak](const AVFrame* frame) {
        if (auto locked = weak.lock()) {
            encodeRemoteFrame(locked, frame);
        }
    });
    connect(viewer, &DesktopViewer::ended, this, [this, device](const QString& message) {
        const auto found = remote_.find(device);
        if (found == remote_.end()) {
            return;
        }
        auto session = found->second;
        remote_.erase(found);
        session->stopping.store(true);
        session->screen = false;
        session->inputActive = false;
        if (!closing_ && !session->reported) {
            session->reported = true;
            if (auto core = session->core) {
                core->webReportError(message.contains("declined", Qt::CaseInsensitive) ? "permission" : "session", message.toStdString());
            }
        }
        if (session->viewer != nullptr) {
            session->viewer->close();
            session->viewer->deleteLater();
            session->viewer = nullptr;
        }
    }, Qt::QueuedConnection);
    remote_[device] = created;
    return created;
}

void WebRuntime::stopRemoteSession(const QString& device) {
    const auto found = remote_.find(device);
    if (found == remote_.end()) {
        return;
    }
    auto session = found->second;
    remote_.erase(found);
    session->reported = true;
    session->stopping.store(true);
    session->screen = false;
    session->inputActive = false;
    if (session->viewer != nullptr) {
        disconnect(session->viewer, nullptr, this, nullptr);
        session->viewer->close();
        session->viewer->deleteLater();
        session->viewer = nullptr;
    }
}

void WebRuntime::stopAllRemoteScreens() {
    std::vector<QString> ids;
    for (const auto& [id, session] : remote_) {
        if (session->screen) ids.push_back(id);
    }
    for (const auto& id : ids) {
        const auto found = remote_.find(id);
        if (found == remote_.end()) continue;
        auto session = found->second;
        session->screen = false;
        {
            std::lock_guard<std::mutex> guard(session->encoderLock);
            session->encoder.close();
        }
        if (!session->inputActive) {
            stopRemoteSession(id);
        }
    }
}

void WebRuntime::remoteScreenEvent(const QString& device, const QJsonObject& value) {
    const QString action = value.value("action").toString();
    if (action == "start") {
        const bool virtualDisplay = value.value("virtual").toBool(false);
        const int width = std::max(640, std::min(3840, value.value("width").toInt(1920))) & ~1;
        const int height = std::max(360, std::min(2160, value.value("height").toInt(1080))) & ~1;
        const int fps = std::clamp(value.value("fps").toInt(60), 1, 120);
        auto session = ensureRemoteSession(device, virtualDisplay, width, height);
        if (!session) {
            if (auto core = session_->core()) {
                core->webReportError("device_offline", "That computer is not on this network.");
            }
            return;
        }
        {
            std::lock_guard<std::mutex> guard(session->encoderLock);
            session->screen = true;
            session->width = width;
            session->height = height;
            session->fps = fps;
        }
        session->keyframeWanted.store(true);
        if (session->viewer != nullptr) {
            session->viewer->askKeyframe();
        }
    } else if (action == "stop") {
        const auto found = remote_.find(device);
        if (found == remote_.end()) return;
        auto session = found->second;
        session->screen = false;
        {
            std::lock_guard<std::mutex> guard(session->encoderLock);
            session->encoder.close();
        }
        if (!session->inputActive) {
            stopRemoteSession(device);
        }
    } else if (action == "keyframe" || action == "refresh") {
        const auto found = remote_.find(device);
        if (found == remote_.end()) return;
        found->second->keyframeWanted.store(true);
        if (found->second->viewer != nullptr) {
            found->second->viewer->askKeyframe();
        }
    } else if (action == "quality") {
        const auto found = remote_.find(device);
        if (found == remote_.end() || !found->second->screen) return;
        auto session = found->second;
        const int width = std::max(640, std::min(3840, value.value("width").toInt(session->width))) & ~1;
        const int height = std::max(360, std::min(2160, value.value("height").toInt(session->height))) & ~1;
        const int fps = std::clamp(value.value("fps").toInt(session->fps), 1, 120);
        {
            std::lock_guard<std::mutex> guard(session->encoderLock);
            session->width = width;
            session->height = height;
            session->fps = fps;
        }
        session->keyframeWanted.store(true);
        if (session->viewer != nullptr) {
            session->viewer->askKeyframe();
        }
    }
}

void WebRuntime::remoteInputEvent(const QString& device, const QJsonObject& value) {
    const QString kind = value.value("kind").toString();
    if (kind == "control") {
        const QString action = value.value("action").toString();
        if (action == "start") {
            auto session = ensureRemoteSession(device, false, 0, 0);
            if (!session) {
                if (auto core = session_->core()) {
                    core->webReportError("device_offline", "That computer is not on this network.");
                }
                return;
            }
            session->inputActive = true;
            session->lastInputMs = nowMs();
            return;
        }
        const auto found = remote_.find(device);
        if (found == remote_.end()) {
            return;
        }
        auto session = found->second;
        if (action == "release") {
            releaseRemoteInput(session);
            session->lastInputMs = nowMs();
        } else if (action == "stop") {
            releaseRemoteInput(session);
            session->inputActive = false;
            if (!session->screen) {
                stopRemoteSession(device);
            }
        }
        return;
    }
    const auto found = remote_.find(device);
    if (found == remote_.end()) {
        return;
    }
    auto session = found->second;
    if (!session->inputActive || session->viewer == nullptr) {
        return;
    }
    const auto viewer = session->viewer;
    if (kind == "pointer") {
        const QString action = value.value("action").toString();
        const double x = std::clamp(value.contains("x") ? value.value("x").toDouble(session->pointerX) : session->pointerX, 0.0, 1.0);
        const double y = std::clamp(value.contains("y") ? value.value("y").toDouble(session->pointerY) : session->pointerY, 0.0, 1.0);
        if (action == "move") {
            session->pointerX = x;
            session->pointerY = y;
            viewer->relayMove(x, y);
        } else if (action == "button") {
            const int button = std::clamp(value.value("button").toInt(0), 0, 4);
            const bool pressed = value.value("pressed").toBool(false);
            if (pressed) session->heldButtons.insert(button);
            else session->heldButtons.erase(button);
            session->pointerX = x;
            session->pointerY = y;
            viewer->relayButton(button, pressed, x, y);
        } else if (action == "wheel") {
            viewer->relayScroll(value.value("delta").toDouble() * 10.0);
        }
    } else if (kind == "key") {
        const QString action = value.value("action").toString();
        if (action == "text") {
            const QString text = value.value("text").toString();
            for (const auto codepoint : text.toUcs4()) {
                const auto key = relayTextKey(codepoint);
                if (!key) continue;
                viewer->relayKey(key->first, true, key->second ? mackeys::kShift : std::uint8_t(0));
                viewer->relayKey(key->first, false, 0);
            }
        } else if (action == "down" || action == "up") {
            const int evdev = keyCode(value.value("code").toString());
            if (evdev == 0) return;
            const auto mac = mackeys::fromEvdev(static_cast<std::uint16_t>(evdev));
            if (!mac) return;
            const bool down = action == "down";
            if (down) session->heldKeys.insert(*mac);
            else session->heldKeys.erase(*mac);
            viewer->relayKey(*mac, down, relayModifiers(value.value("modifiers").toArray()));
        }
    }
    session->lastInputMs = nowMs();
}

void WebRuntime::releaseRemoteInput(const std::shared_ptr<RemoteScreen>& session) {
    if (!session || session->viewer == nullptr) {
        return;
    }
    for (const int button : session->heldButtons) {
        session->viewer->relayButton(button, false, session->pointerX, session->pointerY);
    }
    session->heldButtons.clear();
    for (const std::uint16_t key : session->heldKeys) {
        session->viewer->relayKey(key, false, 0);
    }
    session->heldKeys.clear();
}

// ---------- Media ----------

void WebRuntime::mediaEvent(const QString& json) {
    if (closing_) {
        return;
    }
    const auto value = QJsonDocument::fromJson(json.toUtf8()).object();
    const bool camera = value.value("camera").toBool(false);
    const bool microphone = value.value("microphone").toBool(false);
    {
        std::lock_guard<std::mutex> guard(mediaRelayLock_);
        const QString requested = value.value("device").toString();
        const QString target = requested == session_->localId() ? QString() : requested;
        if (target != mediaRelayTarget_) {
            if (!mediaRelayTarget_.isEmpty()) {
                session_->sendFeature(mediaRelayTarget_, "{\"feature\":\"camera\",\"kind\":\"web-stop\"}");
            }
            if (mediaRelaySending_) {
                if (auto* core = session_->core()) {
                    nexus_media_stop(core->raw());
                }
                mediaRelaySending_ = false;
            }
            mediaRelayTarget_ = target;
        }
        if (!mediaRelayTarget_.isEmpty()) {
            if (camera_) {
                camera_->reset();
                camera_.reset();
            }
            cameraActive_ = false;
            if (microphoneActive_ && resetMicrophone_) {
                resetMicrophone_();
            }
            microphoneActive_ = false;
            if (camera || microphone) {
                mediaRelayCamera_ = camera;
                mediaRelayMicrophone_ = microphone;
                const QJsonObject payload{{"feature", "camera"}, {"kind", "web-open"}, {"camera", camera}, {"microphone", microphone}};
                session_->sendFeature(mediaRelayTarget_, QString::fromUtf8(QJsonDocument(payload).toJson(QJsonDocument::Compact)));
            } else {
                session_->sendFeature(mediaRelayTarget_, "{\"feature\":\"camera\",\"kind\":\"web-stop\"}");
                mediaRelayCamera_ = false;
                mediaRelayMicrophone_ = false;
                if (mediaRelaySending_) {
                    if (auto* core = session_->core()) {
                        nexus_media_stop(core->raw());
                    }
                    mediaRelaySending_ = false;
                }
                mediaRelayTarget_.clear();
            }
            return;
        }
        mediaRelayCamera_ = false;
        mediaRelayMicrophone_ = false;
    }
    if (camera && !camera_) {
        camera_ = std::make_unique<CameraDecoder>();
    } else if (!camera && camera_) {
        camera_->reset();
        camera_.reset();
    }
    if (!microphone && microphoneActive_ && resetMicrophone_) {
        resetMicrophone_();
    }
    cameraActive_ = camera;
    microphoneActive_ = microphone;
}

void WebRuntime::webMediaNotice(const NexusMediaC& event) {
    auto core = session_->sharedCore();
    if (event.kind == NEXUS_MEDIA_OPENED) {
        std::lock_guard<std::mutex> guard(mediaRelayLock_);
        if (!mediaRelayTarget_.isEmpty() && event.len == 16 && event.bytes != nullptr
            && (mediaRelayCamera_ || mediaRelayMicrophone_)) {
            const QString id = QString::fromStdString(formatUuid(event.bytes));
            if (id == mediaRelayTarget_) {
                mediaRelaySending_ = true;
                if (core) {
                    const NexusResult result = nexus_media_ready(core->raw(),
                        mediaRelayCamera_ ? 1920 : 0, mediaRelayCamera_ ? 1080 : 0, mediaRelayCamera_ ? 30 : 0,
                        mediaRelayMicrophone_ ? 48000u : 0, mediaRelayMicrophone_ ? 1 : 0);
                    if (result.message) nexus_string_free(result.message);
                }
            }
        }
        return;
    }
    if (event.kind == NEXUS_MEDIA_STOPPED) {
        std::lock_guard<std::mutex> guard(mediaRelayLock_);
        mediaRelaySending_ = false;
        return;
    }
    bool relay = false;
    {
        std::lock_guard<std::mutex> guard(mediaRelayLock_);
        relay = mediaRelaySending_;
    }
    if (event.kind == NEXUS_MEDIA_VIDEO) {
        if (relay) {
            if (core && event.bytes != nullptr && event.len > 0) {
                const NexusResult result = nexus_media_send(core->raw(), 1, static_cast<std::uint16_t>(event.flags & 1), event.timestamp_us, event.bytes, event.len);
                if (result.message) nexus_string_free(result.message);
            }
            return;
        }
        if (cameraActive_ && camera_ && event.bytes != nullptr && event.len > 0) {
            camera_->push(event.bytes, event.len, (event.flags & 1) != 0, event.timestamp_us);
        }
    } else if (event.kind == NEXUS_MEDIA_AUDIO) {
        if (relay) {
            if (core && event.bytes != nullptr && event.len > 0) {
                const NexusResult result = nexus_media_send(core->raw(), 0, 0, event.timestamp_us, event.bytes, event.len);
                if (result.message) nexus_string_free(result.message);
            }
            return;
        }
        if (microphoneActive_ && event.bytes != nullptr && event.len >= 2 && pushMicrophone_) {
            pushMicrophone_(reinterpret_cast<const std::int16_t*>(event.bytes), event.len / 2);
        }
    }
}

// ---------- Sound ----------

void WebRuntime::soundEvent(const QString& action) {
    if (closing_) {
        return;
    }
    if (action == "mute" || action == "unmute") {
        if (muteSound_) muteSound_(action == "mute");
        return;
    }
    if (action == "start") {
        if (soundActive_) {
            return;
        }
        soundActive_ = true;
        auto core = session_->sharedCore();
        if (startSound_) {
            startSound_([core](std::uint64_t timestamp, const std::uint8_t* bytes, std::size_t length) {
                if (core) {
                    core->webSoundAudio(timestamp, bytes, length);
                }
            }, [core](QString message) {
                if (core) {
                    core->webReportError("sound_failed", message.toStdString());
                }
            });
        }
    } else {
        soundActive_ = false;
        if (stopSound_) stopSound_();
    }
}

}
