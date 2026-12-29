#include "Core.hpp"

#include "KeyStore.hpp"
#include "Uuid.hpp"

#include "nexus.h"

namespace nexus {
namespace {

std::string takeString(char* value) {
    if (value == nullptr) {
        return {};
    }
    std::string text(value);
    nexus_string_free(value);
    return text;
}

std::string copyString(const char* value) {
    return value == nullptr ? std::string{} : std::string(value);
}

std::vector<std::string> splitComma(const std::string& text) {
    std::vector<std::string> parts;
    std::string current;
    for (const char letter : text) {
        if (letter == ',') {
            if (!current.empty()) {
                parts.push_back(current);
            }
            current.clear();
        } else {
            current.push_back(letter);
        }
    }
    if (!current.empty()) {
        parts.push_back(current);
    }
    return parts;
}

bool fillUuid(const std::string& id, NexusUuid* out) {
    return parseUuid(id, out->bytes);
}

}

Core::Core(const std::string& dataDir, const std::string& name, const std::string& saveDir) {
    installKeyStore();
    core_ = nexus_core_create(dataDir.c_str(), name.c_str(), saveDir.c_str(), 0, 0, 0);
    if (core_ == nullptr) {
        setError("Nexus could not start.");
    }
}

Core::~Core() {
    if (core_ != nullptr) {
        nexus_core_destroy(core_);
        core_ = nullptr;
    }
}

bool Core::ok() const {
    return core_ != nullptr;
}

void Core::setCallback(EventCallback callback, void* user) {
    if (core_ != nullptr) {
        nexus_set_event_callback(core_, callback, user);
    }
}

void Core::setWebPolicy(NexusWebPolicyCall callback, void* user) {
    if (core_ != nullptr) {
        nexus_web_set_policy(core_, callback, user);
    }
}

bool Core::start() {
    if (core_ == nullptr) {
        return false;
    }
    std::uint16_t port = 0;
    return check(nexus_core_start(core_, &port));
}

std::string Core::identityText() {
    if (core_ == nullptr) {
        return {};
    }
    char* text = nullptr;
    if (!check(nexus_identity_text(core_, &text))) {
        return {};
    }
    return takeString(text);
}

std::string Core::trustedText() {
    if (core_ == nullptr) {
        return {};
    }
    char* text = nullptr;
    if (!check(nexus_trusted_text(core_, &text))) {
        return {};
    }
    return takeString(text);
}

std::vector<Device> Core::discover() {
    std::vector<Device> rows;
    if (core_ == nullptr) {
        return rows;
    }
    NexusPeerList list{};
    if (!check(nexus_discover(core_, &list))) {
        return rows;
    }
    for (size_t index = 0; index < list.count; ++index) {
        const NexusPeer& peer = list.items[index];
        Device device;
        device.id = formatUuid(peer.device_id.bytes);
        device.name = copyString(peer.name);
        device.platform = copyString(peer.platform);
        device.host = copyString(peer.host);
        device.fingerprint = copyString(peer.fingerprint);
        device.port = peer.port;
        device.trust = peer.trust;
        device.online = peer.online != 0;
        device.direct = nexus_direct_active(core_, &peer.device_id) == 1;
        device.lan = peer.lan != 0 || device.direct;
        device.bluetooth = peer.bluetooth != 0;
        device.capabilities = splitComma(copyString(peer.capabilities));
        rows.push_back(std::move(device));
    }
    nexus_peer_list_free(list);
    return rows;
}

bool Core::sendFile(const std::string& id, const std::string& path) {
    if (core_ == nullptr) {
        return false;
    }
    NexusUuid uuid{};
    if (!fillUuid(id, &uuid)) {
        setError("Nexus could not read that device.");
        return false;
    }
    char* hash = nullptr;
    const bool sent = check(nexus_send_file(core_, &uuid, path.c_str(), &hash));
    takeString(hash);
    return sent;
}

bool Core::decidePairing(const std::string& id, bool accept) {
    if (core_ == nullptr) {
        return false;
    }
    NexusUuid uuid{};
    if (!fillUuid(id, &uuid)) {
        return false;
    }
    return check(nexus_decide_pairing(core_, &uuid, accept ? 1 : 0));
}

bool Core::decideTransfer(const std::string& id, bool accept) {
    if (core_ == nullptr) {
        return false;
    }
    NexusUuid uuid{};
    if (!fillUuid(id, &uuid)) {
        return false;
    }
    return check(nexus_decide_transfer(core_, &uuid, accept ? 1 : 0));
}

bool Core::cancelTransfer(const std::string& id) {
    if (core_ == nullptr) {
        return false;
    }
    NexusUuid uuid{};
    if (!fillUuid(id, &uuid)) {
        return false;
    }
    nexus_cancel_transfer(core_, &uuid);
    return true;
}

bool Core::rename(const std::string& name) {
    if (core_ == nullptr) {
        return false;
    }
    return check(nexus_rename(core_, name.c_str()));
}

bool Core::setSaveDir(const std::string& path) {
    if (core_ == nullptr) {
        return false;
    }
    return check(nexus_set_save_dir(core_, path.c_str()));
}

bool Core::setCapabilities(const std::string& names) {
    return core_ != nullptr && check(nexus_set_capabilities(core_, names.c_str()));
}

bool Core::connectDevice(const std::string& id) {
    NexusUuid uuid{};
    if (core_ == nullptr || !fillUuid(id, &uuid)) {
        return false;
    }
    NexusUuid out{};
    return check(nexus_connect_device(core_, &uuid, &out));
}

bool Core::connectHost(const std::string& host, int port) {
    if (core_ == nullptr || host.empty() || port <= 0 || port > 65535) {
        return false;
    }
    NexusUuid out{};
    return check(nexus_connect(core_, host.c_str(), static_cast<std::uint16_t>(port), &out));
}

bool Core::quality(const std::string& id, Quality* out) {
    if (core_ == nullptr || out == nullptr) {
        return false;
    }
    NexusUuid uuid{};
    if (!fillUuid(id, &uuid)) {
        return false;
    }
    NexusQuality raw{};
    if (!check(nexus_quality(core_, &uuid, &raw))) {
        return false;
    }
    *out = Quality{
        raw.route,
        raw.direct != 0,
        raw.lan != 0,
        raw.bluetooth != 0,
        raw.online != 0,
        raw.session != 0,
        raw.rtt_ms,
        raw.resumes,
        raw.resume_failures,
    };
    return true;
}

bool Core::measureQuality(const std::string& id, Quality* out) {
    if (core_ == nullptr || out == nullptr) {
        return false;
    }
    NexusUuid uuid{};
    if (!fillUuid(id, &uuid)) {
        return false;
    }
    NexusQuality raw{};
    if (!check(nexus_quality_measure(core_, &uuid, &raw))) {
        return false;
    }
    *out = Quality{
        raw.route,
        raw.direct != 0,
        raw.lan != 0,
        raw.bluetooth != 0,
        raw.online != 0,
        raw.session != 0,
        raw.rtt_ms,
        raw.resumes,
        raw.resume_failures,
    };
    return true;
}

bool Core::removeTrust(const std::string& id) {
    NexusUuid uuid{};
    if (core_ == nullptr || !fillUuid(id, &uuid)) {
        return false;
    }
    return check(nexus_remove_trust(core_, &uuid));
}

bool Core::block(const std::string& id) {
    NexusUuid uuid{};
    if (core_ == nullptr || !fillUuid(id, &uuid)) {
        return false;
    }
    return check(nexus_block(core_, &uuid));
}

bool Core::webStart(unsigned short httpsPort, unsigned short bootstrapPort, bool advertise) {
    return core_ != nullptr && check(nexus_web_start(core_, httpsPort, bootstrapPort, advertise ? 1 : 0));
}

bool Core::webAutostart() {
    return core_ != nullptr && check(nexus_web_autostart(core_));
}

bool Core::webStop() {
    return core_ != nullptr && check(nexus_web_stop(core_));
}

std::string Core::webStatus() {
    if (core_ == nullptr) {
        return {};
    }
    return takeString(nexus_web_status(core_));
}

std::string Core::webRotateCode() {
    if (core_ == nullptr) {
        return {};
    }
    char* text = nexus_web_rotate_code(core_);
    if (text == nullptr) {
        setError("Nexus could not complete that.");
        return {};
    }
    return takeString(text);
}

bool Core::webSetPermission(const std::string& id, const std::string& name, bool allowed) {
    NexusUuid uuid{};
    if (core_ == nullptr || !fillUuid(id, &uuid)) {
        return false;
    }
    return check(nexus_web_set_permission(core_, &uuid, name.c_str(), allowed ? 1 : 0));
}

bool Core::webDisconnect(const std::string& id) {
    NexusUuid uuid{};
    if (core_ == nullptr || !fillUuid(id, &uuid)) {
        return false;
    }
    return check(nexus_web_disconnect(core_, &uuid));
}

bool Core::webRevoke(const std::string& id) {
    NexusUuid uuid{};
    if (core_ == nullptr || !fillUuid(id, &uuid)) {
        return false;
    }
    return check(nexus_web_revoke(core_, &uuid));
}

bool Core::webStopBrowserMedia() {
    return core_ != nullptr && check(nexus_web_stop_browser_media(core_));
}

bool Core::webScreenFrame(const std::uint8_t* data, std::size_t size, std::uint64_t timestampUs, bool keyframe, std::uint16_t width, std::uint16_t height, std::uint16_t fps) {
    return core_ != nullptr && check(nexus_web_screen_frame(core_, data, size, timestampUs, keyframe ? 1 : 0, width, height, fps));
}

bool Core::webSoundAudio(std::uint64_t timestampUs, const std::uint8_t* data, std::size_t size) {
    return core_ != nullptr && check(nexus_web_sound_audio(core_, timestampUs, data, size));
}

bool Core::webReportError(const std::string& code, const std::string& message) {
    return core_ != nullptr && check(nexus_web_report_error(core_, code.c_str(), message.c_str()));
}

NexusCore* Core::raw() const {
    return core_;
}

std::string Core::error() const {
    std::lock_guard<std::mutex> guard(errorLock_);
    return error_;
}

void Core::setError(std::string text) {
    std::lock_guard<std::mutex> guard(errorLock_);
    error_ = std::move(text);
}

bool Core::check(NexusResult result) {
    if (result.status == NEXUS_OK) {
        nexus_string_free(result.message);
        return true;
    }
    setError(result.message == nullptr ? "Nexus could not complete that." : std::string(result.message));
    nexus_string_free(result.message);
    return false;
}

}
