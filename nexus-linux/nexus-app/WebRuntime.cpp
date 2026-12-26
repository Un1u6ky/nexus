#include "WebRuntime.hpp"

#include "Core.hpp"
#include "DesktopPortal.hpp"
#include "Session.hpp"
#include "CameraDecoder.hpp"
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
    const QString action = value.value("action").toString();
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

// ---------- Media ----------

void WebRuntime::mediaEvent(const QString& json) {
    if (closing_) {
        return;
    }
    const auto value = QJsonDocument::fromJson(json.toUtf8()).object();
    const bool camera = value.value("camera").toBool(false);
    const bool microphone = value.value("microphone").toBool(false);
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
    if (event.kind == NEXUS_MEDIA_VIDEO && cameraActive_ && camera_ && event.bytes != nullptr && event.len > 0) {
        camera_->push(event.bytes, event.len, (event.flags & 1) != 0, event.timestamp_us);
    } else if (event.kind == NEXUS_MEDIA_AUDIO && microphoneActive_ && event.bytes != nullptr && event.len >= 2) {
        if (pushMicrophone_) {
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
