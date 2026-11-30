#include "L.hpp"
#include "PhoneMedia.hpp"

#include "Session.hpp"

#include <QMetaObject>

namespace nexus {

PhoneMedia::PhoneMedia(Session* session, QObject* parent) : QObject(parent), session_(session) {
    cameraConnection = "Not connected";
    audioConnection = "Not connected";
    cameraState = "Off";
    microphoneState = "Off";
    session_->setMediaHandler([this](const NexusMediaC& event) {
        switch (event.kind) {
        case NEXUS_MEDIA_VIDEO:
            if (onVideo) onVideo(event.bytes, event.len, (event.flags & 1) != 0, event.timestamp_us);
            return;
        case NEXUS_MEDIA_AUDIO:
            if (onAudio) onAudio(reinterpret_cast<const std::int16_t*>(event.bytes), event.len / 2);
            return;
        default: {
            const int kind = event.kind;
            const auto width = event.width;
            const auto height = event.height;
            const auto fps = event.fps;
            const auto rate = event.sample_rate;
            const auto channels = event.channels;
            QMetaObject::invokeMethod(this, [=] { apply(kind, width, height, fps, rate, channels); }, Qt::QueuedConnection);
            return;
        }
        }
    });
}

PhoneMedia::~PhoneMedia() {
    session_->setMediaHandler({});
}

std::vector<const Device*> PhoneMedia::phones() const {
    std::vector<const Device*> list;
    for (const auto& device : session_->devices()) {
        if (device.trust == 1 && (device.platform == "ios" || device.platform == "android") && device.online && !device.host.empty() && device.port > 0) {
            list.push_back(&device);
        }
    }
    return list;
}

const Device* PhoneMedia::target(const QString& id) const {
    for (const auto* phone : phones()) {
        if (QString::fromStdString(phone->id) == id) {
            return phone;
        }
    }
    return nullptr;
}

void PhoneMedia::selectCamera(const QString& id) {
    cameraSelection_ = id;
    emit changed();
}

void PhoneMedia::selectAudio(const QString& id) {
    audioSelection_ = id;
    emit changed();
}

bool PhoneMedia::canStartCamera() const {
    return target(cameraSelection_) != nullptr && cameraConnection != "Connecting" && cameraConnection != "Connected";
}

bool PhoneMedia::canStartAudio() const {
    return target(audioSelection_) != nullptr && audioConnection != "Connecting" && audioConnection != "Connected";
}

QString PhoneMedia::whyNot(const QString& id) const {
    if (id.isEmpty()) {
        return "Add a device on the Devices page first.";
    }
    return target(id) == nullptr ? QString("The phone is not on this network.") : QString();
}

void PhoneMedia::startCamera() {
    const Device* phone = target(cameraSelection_);
    if (phone == nullptr) {
        return;
    }
    if (audioWanted_) {
        audioSelection_ = cameraSelection_;
    }
    cameraWanted_ = true;
    noticeFor = "camera";
    host_ = phone->host;
    port_ = phone->port;
    reconcile();
    emit changed();
}

void PhoneMedia::stopCamera() {
    cameraWanted_ = false;
    cameraConnection = "Not connected";
    cameraState = "Off";
    if (onCameraStopped) onCameraStopped();
    reconcile();
    emit changed();
}

void PhoneMedia::startAudio() {
    const Device* phone = target(audioSelection_);
    if (phone == nullptr) {
        return;
    }
    if (cameraWanted_) {
        cameraSelection_ = audioSelection_;
    }
    audioWanted_ = true;
    noticeFor = "audio";
    host_ = phone->host;
    port_ = phone->port;
    reconcile();
    emit changed();
}

void PhoneMedia::stopAudio() {
    audioWanted_ = false;
    audioConnection = "Not connected";
    microphoneState = "Off";
    if (onAudioStopped) onAudioStopped();
    reconcile();
    emit changed();
}

void PhoneMedia::reconcile() {
    Core* core = session_->core();
    if (core == nullptr) {
        return;
    }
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
    const bool opened = core->check(nexus_media_open(core->raw(), host_.c_str(), static_cast<std::uint16_t>(port_), cameraWanted_ ? 1 : 0, audioWanted_ ? 1 : 0,
        cameraWanted_ ? 1920 : 0, cameraWanted_ ? 1080 : 0, cameraWanted_ ? 60 : 0));
    if (opened) {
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
    notice = core->error().empty() ? QString("The phone media could not start.") : QString::fromStdString(core->error());
}

void PhoneMedia::apply(int kind, std::uint32_t width, std::uint32_t height, std::uint32_t fps, std::uint32_t sampleRate, std::uint32_t channels) {
    if (kind == NEXUS_MEDIA_READY) {
        if (width > 0 && height > 0) {
            cameraConnection = "Connected";
            cameraState = L::f("On · %@×%@ · %@ fps", width, height, fps);
            notice.clear();
        } else if (cameraWanted_) {
            cameraWanted_ = false;
            cameraConnection = "Not connected";
            cameraState = "Off";
            if (onCameraStopped) onCameraStopped();
        }
        if (sampleRate > 0 && channels > 0) {
            audioConnection = "Connected";
            microphoneState = L::f("On · %@ Hz", sampleRate);
            notice.clear();
            if (onAudioStarted) onAudioStarted();
        } else if (audioWanted_) {
            audioWanted_ = false;
            audioConnection = "Not connected";
            microphoneState = "Off";
            if (onAudioStopped) onAudioStopped();
        }
    } else if (kind == NEXUS_MEDIA_STOPPED) {
        cameraWanted_ = false;
        audioWanted_ = false;
        host_.clear();
        cameraConnection = "Not connected";
        audioConnection = "Not connected";
        cameraState = "Off";
        microphoneState = "Off";
        if (onCameraStopped) onCameraStopped();
        if (onAudioStopped) onAudioStopped();
    } else {
        return;
    }
    emit changed();
}

}
