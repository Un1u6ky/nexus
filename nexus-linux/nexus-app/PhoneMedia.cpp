#include "PhoneMedia.hpp"

#include "DirectPolicy.hpp"
#include "L.hpp"
#include "Session.hpp"
#include "Uuid.hpp"
#include "LocalCameraCapture.hpp"
#include "PipeWireSound.hpp"

#include <QMetaObject>
#include <QPointer>
#include <QProcess>
#include <QTimer>
#include <algorithm>

namespace nexus {
namespace {

void sendSample(const std::shared_ptr<Core>& core, bool video, bool keyframe,
    std::uint64_t timestamp, const std::uint8_t* data, std::size_t size) {
    if (!core) return;
    NexusResult result = nexus_media_send(core->raw(), video, keyframe ? 1 : 0, timestamp, data, size);
    if (result.message) nexus_string_free(result.message);
}

bool isPhone(const Device& device) {
    return device.platform == "ios" || device.platform == "android";
}

}

PhoneMedia::PhoneMedia(Session* session, QObject* parent) : QObject(parent), session_(session) {
    cameraConnection = "Not connected";
    audioConnection = "Not connected";
    cameraState = "Off";
    microphoneState = "Off";
    session_->setMediaHandler([this](const NexusMediaC& event) {
        switch (event.kind) {
        case NEXUS_MEDIA_VIDEO:
            if (cameraWanted_ && onVideo) onVideo(event.bytes, event.len, (event.flags & 1) != 0, event.timestamp_us);
            return;
        case NEXUS_MEDIA_AUDIO:
            if (audioWanted_ && onAudio) onAudio(reinterpret_cast<const std::int16_t*>(event.bytes), event.len / 2);
            return;
        case NEXUS_MEDIA_OPENED: {
            if (event.len != 16) return;
            const unsigned control = ++controlGeneration_;
            sendingReady_ = false;
            cameraWanted_ = false;
            audioWanted_ = false;
            const QString id = QString::fromStdString(formatUuid(event.bytes));
            const auto flags = event.flags;
            const auto width = event.width, height = event.height, fps = event.fps;
            QMetaObject::invokeMethod(this, [=] {
                if (control == controlGeneration_) beginLocalCapture(id, flags, width, height, fps);
            }, Qt::QueuedConnection);
            return;
        }
        case NEXUS_MEDIA_KEYFRAME:
            QMetaObject::invokeMethod(this, [this] { if (localCamera_) localCamera_->requestKeyframe(); }, Qt::QueuedConnection);
            return;
        default: {
            const int kind = event.kind;
            if (kind == NEXUS_MEDIA_STOPPED) {
                ++controlGeneration_;
                sendingReady_ = false;
            }
            const unsigned control = controlGeneration_;
            const auto width = event.width, height = event.height, fps = event.fps;
            const auto rate = event.sample_rate, channels = event.channels;
            const QString reason = event.len ? QString::fromUtf8(reinterpret_cast<const char*>(event.bytes), event.len) : QString();
            QMetaObject::invokeMethod(this, [=] {
                if (control == controlGeneration_) apply(kind, width, height, fps, rate, channels, reason);
            }, Qt::QueuedConnection);
            return;
        }
        }
    });
    connect(session_, &Session::closing, this, [this] {
        ++controlGeneration_;
        ++directGeneration_;
        pendingDirect_.clear();
        pendingCamera_ = pendingAudio_ = false;
        stopLocalCaptures();
        resetReceiving();
        emit changed();
    });
}

PhoneMedia::~PhoneMedia() {
    session_->setMediaHandler({});
    stopLocalCaptures();
    if (auto* core = session_->core()) nexus_media_stop(core->raw());
}

const Device* PhoneMedia::target(const QString& id, bool camera) const {
    const auto* device = session_->device(id);
    if (!device || device->trust != 1 || !device->online || device->host.empty() || device->port <= 0) return nullptr;
    const char* capability = camera ? "camera" : "microphone";
    return isPhone(*device) || std::find(device->capabilities.begin(), device->capabilities.end(), capability) != device->capabilities.end()
        ? device : nullptr;
}

bool PhoneMedia::canOfferDirect(const Device& device, bool camera) const {
    const bool hasRoute = !device.host.empty() && device.port > 0;
    const char* capability = camera ? "camera" : "microphone";
    const bool hasCapability = isPhone(device) ||
        std::find(device.capabilities.begin(), device.capabilities.end(), capability) != device.capabilities.end();
    return static_cast<bool>(connectDirect) &&
        direct::canMediaDirect(device.platform, device.trust, device.online, device.bluetooth,
                               device.lan, device.direct, hasRoute, hasCapability);
}

void PhoneMedia::cancelPending() {
    if (pendingDirect_.isEmpty()) return;
    const QString id = pendingDirect_;
    ++directGeneration_;
    pendingDirect_.clear();
    pendingCamera_ = pendingAudio_ = false;
    if (cancelDirect) cancelDirect(id);
    emit changed();
}

void PhoneMedia::selectCamera(const QString& id) {
    if (!pendingDirect_.isEmpty() && pendingDirect_ != id) cancelPending();
    cameraSelection_ = audioSelection_ = id;
    notice.clear();
    cameraDirectError.clear();
    emit changed();
}

void PhoneMedia::selectAudio(const QString& id) {
    if (!pendingDirect_.isEmpty() && pendingDirect_ != id) cancelPending();
    cameraSelection_ = audioSelection_ = id;
    notice.clear();
    microphoneDirectError.clear();
    emit changed();
}

bool PhoneMedia::canStartCamera() const {
    return target(cameraSelection_, true) && cameraConnection == "Not connected" && !sendingCamera_ && !sendingMicrophone_;
}

bool PhoneMedia::canStartAudio() const {
    return target(audioSelection_, false) && audioConnection == "Not connected" && !sendingCamera_ && !sendingMicrophone_;
}

QString PhoneMedia::whyNot(const QString& id, bool camera) const {
    if (sendingCamera_ || sendingMicrophone_) return L::t("Stop sending camera and microphone first.");
    if (id.isEmpty()) return L::t("Add a device on the Devices page first.");
    if (target(id, camera)) return {};
    const Device* device = session_->device(id);
    if (!device || !device->online || device->trust != 1) return L::t("The other device is not on this network.");
    const char* capability = camera ? "camera" : "microphone";
    const bool canShare = isPhone(*device) ||
        std::find(device->capabilities.begin(), device->capabilities.end(), capability) != device->capabilities.end();
    if (!canShare) return L::t(camera ? "This device cannot share its camera." : "This device cannot share its microphone.");
    if (canOfferDirect(*device, camera)) return {};
    return L::t("The other device is not on this network.");
}

void PhoneMedia::startReceiving(const QString& id, bool camera, bool audio) {
    const Device* peer = session_->device(id);
    if (!peer || peer->trust != 1 || !peer->online || peer->host.empty() || peer->port <= 0) return;
    if (camera) {
        if (audioWanted_) audioSelection_ = id;
        cameraWanted_ = true;
        cameraSendingError.clear();
        cameraDirectError.clear();
    }
    if (audio) {
        if (cameraWanted_) cameraSelection_ = id;
        audioWanted_ = true;
        microphoneSendingError.clear();
        microphoneDirectError.clear();
    }
    if (camera) cameraSelection_ = id;
    if (audio) audioSelection_ = id;
    noticeFor = camera ? "camera" : "audio";
    notice.clear();
    host_ = peer->host.substr(0, peer->host.find(','));
    port_ = peer->port;
    reconcile();
    emit changed();
}

void PhoneMedia::beginDirect(const QString& id, bool camera, bool audio) {
    if (!connectDirect) return;
    const Device* device = session_->device(id);
    if (!device) return;
    if (!pendingDirect_.isEmpty()) {
        if (pendingDirect_ != id) return;
        if (camera && !canOfferDirect(*device, true)) return;
        if (audio && !canOfferDirect(*device, false)) return;
        if (camera) {
            pendingCamera_ = true;
            cameraDirectError.clear();
        }
        if (audio) {
            pendingAudio_ = true;
            microphoneDirectError.clear();
        }
        emit changed();
        return;
    }
    if (camera && !canOfferDirect(*device, true)) return;
    if (audio && !canOfferDirect(*device, false)) return;
    if (camera || audio) {
        pendingDirect_ = id;
        pendingCamera_ = camera;
        pendingAudio_ = audio;
        notice.clear();
        if (camera) cameraDirectError.clear();
        if (audio) microphoneDirectError.clear();
        const unsigned token = ++directGeneration_;
        emit changed();
        QPointer<PhoneMedia> self(this);
        connectDirect(id, [self, id, token](bool ok) {
            if (!self) return;
            QMetaObject::invokeMethod(self.data(), [self, id, token, ok] {
                if (self) self->finishDirect(id, token, ok);
            }, Qt::QueuedConnection);
        });
    }
}

void PhoneMedia::finishDirect(const QString& id, unsigned token, bool ok) {
    if (token != directGeneration_ || pendingDirect_ != id) return;
    const bool camera = pendingCamera_;
    const bool audio = pendingAudio_;
    pendingDirect_.clear();
    pendingCamera_ = pendingAudio_ = false;
    if (!ok) {
        const QString message = "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.";
        if (camera) cameraDirectError = message;
        if (audio) microphoneDirectError = message;
        emit changed();
        return;
    }
    const Device* device = session_->device(id);
    if (!device || !device->online || device->trust != 1 || device->host.empty() || device->port <= 0) {
        const QString message = "The device is no longer available for Nexus Direct.";
        if (camera) cameraDirectError = message;
        if (audio) microphoneDirectError = message;
        emit changed();
        return;
    }
    startReceiving(id, camera, audio);
}

void PhoneMedia::startCamera() {
    if (cameraPending()) return;
    if (!pendingDirect_.isEmpty()) {
        const Device* device = session_->device(cameraSelection_);
        if (pendingDirect_ == cameraSelection_ && device && canOfferDirect(*device, true)) {
            pendingCamera_ = true;
            cameraDirectError.clear();
            emit changed();
        }
        return;
    }
    const Device* peer = target(cameraSelection_, true);
    if (peer) {
        startReceiving(cameraSelection_, true, false);
        return;
    }
    const Device* device = session_->device(cameraSelection_);
    if (device && canOfferDirect(*device, true)) beginDirect(cameraSelection_, true, false);
}

void PhoneMedia::stopCamera() {
    cameraDirectError.clear();
    if (cameraPending()) {
        pendingCamera_ = false;
        if (pendingAudio_) emit changed();
        else cancelPending();
        return;
    }
    if (sendingCamera_) {
        stopSending(true);
        return;
    }
    cameraWanted_ = false;
    cameraConnection = "Not connected";
    cameraState = "Off";
    if (onCameraStopped) onCameraStopped();
    reconcile();
    emit changed();
}

void PhoneMedia::startAudio() {
    if (audioPending()) return;
    if (!pendingDirect_.isEmpty()) {
        const Device* device = session_->device(audioSelection_);
        if (pendingDirect_ == audioSelection_ && device && canOfferDirect(*device, false)) {
            pendingAudio_ = true;
            microphoneDirectError.clear();
            emit changed();
        }
        return;
    }
    const Device* peer = target(audioSelection_, false);
    if (peer) {
        startReceiving(audioSelection_, false, true);
        return;
    }
    const Device* device = session_->device(audioSelection_);
    if (device && canOfferDirect(*device, false)) beginDirect(audioSelection_, false, true);
}

void PhoneMedia::stopAudio() {
    microphoneDirectError.clear();
    if (audioPending()) {
        pendingAudio_ = false;
        if (pendingCamera_) emit changed();
        else cancelPending();
        return;
    }
    if (sendingMicrophone_) {
        stopSending(false);
        return;
    }
    audioWanted_ = false;
    audioConnection = "Not connected";
    microphoneState = "Off";
    if (onAudioStopped) onAudioStopped();
    reconcile();
    emit changed();
}

void PhoneMedia::receiveWeb(const QString& id, bool camera, bool microphone) {
    if (!camera && !microphone) {
        stopWeb(id);
        return;
    }
    const Device* peer = session_->device(id);
    if (peer == nullptr || peer->trust != 1 || !peer->online || peer->host.empty() || peer->port <= 0) {
        return;
    }
    stopLocalCaptures();
    resetReceiving();
    if (camera && onCameraStarted) onCameraStarted();
    cameraSelection_ = audioSelection_ = id;
    cameraWanted_ = camera;
    audioWanted_ = microphone;
    host_ = peer->host.substr(0, peer->host.find(','));
    port_ = peer->port;
    notice.clear();
    noticeFor.clear();
    if (camera) {
        cameraConnection = "Connecting";
        cameraState = "Off";
    }
    if (microphone) {
        audioConnection = "Connecting";
        microphoneState = "Off";
    }
    reconcile();
    emit changed();
}

void PhoneMedia::stopWeb(const QString& id) {
    if (cameraSelection_ != id && audioSelection_ != id) return;
    if (sendingCamera_ || sendingMicrophone_) return;
    if (!cameraWanted_ && !audioWanted_ && cameraConnection == "Not connected" && audioConnection == "Not connected") return;
    cameraWanted_ = false;
    audioWanted_ = false;
    host_.clear();
    port_ = 0;
    if (auto* core = session_->core()) nexus_media_stop(core->raw());
    resetReceiving();
    emit changed();
}

void PhoneMedia::reconcile() {
    Core* core = session_->core();
    if (core == nullptr) return;
    if ((!cameraWanted_ && !audioWanted_) || host_.empty() || port_ <= 0) {
        host_.clear();
        nexus_media_stop(core->raw());
        return;
    }
    if (cameraWanted_ && cameraConnection == "Not connected") {
        cameraConnection = "Connecting";
        cameraState = "Off";
    }
    if (audioWanted_ && audioConnection == "Not connected") {
        audioConnection = "Connecting";
        microphoneState = "Off";
    }
    if (core->check(nexus_media_open(core->raw(), host_.c_str(), static_cast<std::uint16_t>(port_),
        cameraWanted_ ? 1 : 0, audioWanted_ ? 1 : 0, cameraWanted_ ? 1920 : 0,
        cameraWanted_ ? 1080 : 0, cameraWanted_ ? 60 : 0))) {
        notice.clear();
        return;
    }
    if (cameraConnection == "Connecting") {
        cameraWanted_ = false;
        cameraConnection = "Not connected";
    }
    if (audioConnection == "Connecting") {
        audioWanted_ = false;
        audioConnection = "Not connected";
    }
    notice = core->error().empty() ? QString("The other device's media could not start.") : QString::fromStdString(core->error());
}

void PhoneMedia::resetReceiving() {
    cameraWanted_ = false;
    audioWanted_ = false;
    host_.clear();
    cameraConnection = "Not connected";
    audioConnection = "Not connected";
    cameraState = "Off";
    microphoneState = "Off";
    if (onCameraStopped) onCameraStopped();
    if (onAudioStopped) onAudioStopped();
}

void PhoneMedia::apply(int kind, std::uint32_t width, std::uint32_t height, std::uint32_t fps, std::uint32_t sampleRate, std::uint32_t channels, const QString& reason) {
    if (kind == NEXUS_MEDIA_READY) {
        if (cameraWanted_ && width && height) {
            cameraConnection = "Connected";
            cameraState = L::f("On · %@×%@ · %@ fps", width, height, fps);
        } else if (cameraWanted_) {
            cameraWanted_ = false;
            cameraConnection = "Not connected";
            cameraState = "Off";
            noticeFor = "camera";
            notice = "The other device did not start the camera.";
            if (onCameraStopped) onCameraStopped();
        }
        if (audioWanted_ && sampleRate && channels) {
            audioConnection = "Connected";
            microphoneState = L::f("On · %@ Hz", sampleRate);
            if (onAudioStarted) onAudioStarted();
        } else if (audioWanted_) {
            audioWanted_ = false;
            audioConnection = "Not connected";
            microphoneState = "Off";
            noticeFor = "audio";
            notice = "The other device did not start the microphone.";
            if (onAudioStopped) onAudioStopped();
        }
    } else if (kind == NEXUS_MEDIA_STOPPED) {
        if (!reason.isEmpty() && reason != "stop" && (cameraWanted_ || audioWanted_)) notice = reason;
        resetReceiving();
        stopLocalCaptures();
    } else {
        return;
    }
    emit changed();
}

QString PhoneMedia::sendingName() const {
    const Device* device = session_->device(sendingTo_);
    const TrustedRecord* record = session_->trustedRecord(sendingTo_);
    return device ? QString::fromStdString(device->name) : record ? QString::fromStdString(record->name) : L::t("the other device");
}

void PhoneMedia::beginLocalCapture(const QString& id, unsigned flags, unsigned width, unsigned height, unsigned fps) {
    if (webRelay && webRelay(id)) {
        resetReceiving();
        emit changed();
        return;
    }
    stopLocalCaptures();
    resetReceiving();
    const auto core = session_->sharedCore();
    // Rust accepts MEDIA_OPEN only after verifying the peer's trust and identity.
    if (!core || (flags & 3) == 0) {
        if (core) nexus_media_stop(core->raw());
        emit changed();
        return;
    }
    sendingTo_ = id;
    cameraSendingError.clear();
    microphoneSendingError.clear();
    const unsigned generation = generation_;
    sendingCamera_ = (flags & 1) != 0;
    sendingMicrophone_ = (flags & 2) != 0;
    if (sendingCamera_) {
        localCamera_ = std::make_unique<LocalCameraCapture>();
        localCamera_->onReady = [this, generation](int w, int h, int rate) {
            QMetaObject::invokeMethod(this, [=] {
                if (generation != generation_ || !sendingCamera_) return;
                localWidth_ = w;
                localHeight_ = h;
                localFps_ = rate;
                publishReady();
            }, Qt::QueuedConnection);
        };
        localCamera_->onEncoded = [this, core](const std::uint8_t* data, std::size_t size, bool key, std::uint64_t timestamp) {
            if (sendingReady_) sendSample(core, true, key, timestamp, data, size);
        };
        localCamera_->onFailed = [this, generation] {
            QMetaObject::invokeMethod(this, [=] {
                if (generation == generation_ && sendingCamera_) localFailure(true);
            }, Qt::QueuedConnection);
        };
        localCamera_->start(width ? width : 1920, height ? height : 1080, fps ? fps : 30);
    }
    if (sendingMicrophone_) {
        localMicrophone_ = std::make_unique<SoundCapture>();
        localMicrophone_->onFailed = [this, generation] {
            QMetaObject::invokeMethod(this, [=] {
                if (generation == generation_ && sendingMicrophone_) localFailure(false);
            }, Qt::QueuedConnection);
        };
        auto first = std::make_shared<std::atomic<bool>>(true);
        localMicrophone_->onSamples = [this, core, generation, first](std::uint64_t timestamp, const std::uint8_t* bytes, std::size_t length) {
            if (first->exchange(false)) {
                QMetaObject::invokeMethod(this, [=] {
                    if (generation != generation_ || !sendingMicrophone_) return;
                    microphoneReady_ = true;
                    publishReady();
                }, Qt::QueuedConnection);
            }
            if (sendingReady_) sendSample(core, false, false, timestamp, bytes, length);
        };
        // If Nexus Microphone is the default input, do not route incoming media back to its source.
        QProcess inspect;
        inspect.start("wpctl", {"inspect", "@DEFAULT_AUDIO_SOURCE@"});
        inspect.waitForFinished(1000);
        if (inspect.readAllStandardOutput().contains("node.name = \"nexus-microphone\"") || !localMicrophone_->start(true)) {
            localFailure(false);
        }
    }
    // A camera without frames or a microphone with no PipeWire source must not leave the asker waiting.
    QTimer::singleShot(8000, this, [this, generation] {
        if (generation != generation_) return;
        if (sendingCamera_ && !localWidth_) localFailure(true);
        if (sendingMicrophone_ && !microphoneReady_) localFailure(false);
    });
    emit changed();
}

void PhoneMedia::publishReady() {
    if ((sendingCamera_ && !localWidth_) || (sendingMicrophone_ && !microphoneReady_)) return;
    if (auto* core = session_->core()) {
        if (core->check(nexus_media_ready(core->raw(), localWidth_, localHeight_, localFps_,
                sendingMicrophone_ ? 48000 : 0, sendingMicrophone_ ? 1 : 0))) {
            sendingReady_ = true;
            if (localCamera_) localCamera_->requestKeyframe();
        }
    }
}

void PhoneMedia::localFailure(bool camera) {
    if (camera) cameraSendingError = "Linux did not start the camera.";
    else microphoneSendingError = "Linux did not start the microphone.";
    stopSending(camera, camera ? "The other device did not start the camera." : "The other device did not start the microphone.");
}

void PhoneMedia::stopSending(bool camera, const char* reason) {
    if (camera) {
        localCamera_.reset();
        sendingCamera_ = false;
        localWidth_ = localHeight_ = localFps_ = 0;
    } else {
        localMicrophone_.reset();
        sendingMicrophone_ = false;
        microphoneReady_ = false;
    }
    if (sendingCamera_ || sendingMicrophone_) {
        publishReady();
    } else {
        stopLocalCaptures();
        if (auto* core = session_->core()) nexus_media_stop_reason(core->raw(), reason);
    }
    emit changed();
}

void PhoneMedia::stopLocalCaptures() {
    ++generation_;
    sendingReady_ = false;
    localCamera_.reset();
    localMicrophone_.reset();
    sendingCamera_ = sendingMicrophone_ = microphoneReady_ = false;
    localWidth_ = localHeight_ = localFps_ = 0;
    sendingTo_.clear();
}

}
