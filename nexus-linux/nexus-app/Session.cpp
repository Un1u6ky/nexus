#include "Session.hpp"
#include "KeyStore.hpp"

#include "Uuid.hpp"

#include "nexus.h"

#include <QCoreApplication>
#include <QDir>
#include <QPointer>
#include <QFile>
#include <QSysInfo>
#include <QMetaObject>
#include <QStandardPaths>
#include <QTextStream>
#include <QTimer>
#include <QUuid>

#include <algorithm>
#include <chrono>
#include <thread>

namespace nexus {
namespace {

QString defaultDownloads() {
    const QString downloads = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    return downloads.isEmpty() ? QDir::homePath() : downloads;
}

std::vector<std::string> splitLines(const std::string& text) {
    std::vector<std::string> lines;
    std::string current;
    for (const char letter : text) {
        if (letter == '\n') {
            if (!current.empty()) {
                lines.push_back(current);
            }
            current.clear();
        } else if (letter != '\r') {
            current.push_back(letter);
        }
    }
    if (!current.empty()) {
        lines.push_back(current);
    }
    return lines;
}

std::vector<std::string> splitTabs(const std::string& text) {
    std::vector<std::string> parts;
    std::string current;
    for (const char letter : text) {
        if (letter == '\t') {
            parts.push_back(current);
            current.clear();
        } else {
            current.push_back(letter);
        }
    }
    parts.push_back(current);
    return parts;
}

int trustFromText(const std::string& text) {
    if (text == "trusted") {
        return 1;
    }
    if (text == "blocked") {
        return 2;
    }
    return 0;
}

std::int64_t nowMs() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

QString fileNameOf(const QString& path) {
    const auto slash = path.lastIndexOf('/');
    return slash < 0 ? path : path.mid(slash + 1);
}

void onEvent(const NexusEvent* event, void* user) {
    auto* session = static_cast<Session*>(user);
    if (event == nullptr || session == nullptr) {
        return;
    }
    AppEvent copy;
    copy.kind = event->kind;
    copy.deviceId = QString::fromStdString(formatUuid(event->device_id.bytes));
    copy.transferId = QString::fromStdString(formatUuid(event->transfer_id.bytes));
    copy.name = QString::fromUtf8(event->name == nullptr ? "" : event->name);
    copy.platform = QString::fromUtf8(event->platform == nullptr ? "" : event->platform);
    copy.fingerprint = QString::fromUtf8(event->fingerprint == nullptr ? "" : event->fingerprint);
    copy.message = QString::fromUtf8(event->message == nullptr ? "" : event->message);
    copy.done = event->bytes_done;
    copy.total = event->bytes_total;
    copy.model = QString::fromUtf8(event->model == nullptr ? "" : event->model);
    copy.systemName = QString::fromUtf8(event->system_name == nullptr ? "" : event->system_name);
    copy.batteryState = QString::fromUtf8(event->battery_state == nullptr ? "" : event->battery_state);
    copy.batteryPercent = event->battery_percent;
    QMetaObject::invokeMethod(session, [session, copy] { session->dispatch(copy); }, Qt::QueuedConnection);
}

void onMedia(const NexusMediaC* event, void* user) {
    auto* session = static_cast<Session*>(user);
    if (event != nullptr && session != nullptr) {
        session->deliverMedia(*event);
    }
}

int onWebPolicy(void* user, int kind, const NexusUuid* device) {
    auto* session = static_cast<Session*>(user);
    if (session == nullptr || device == nullptr) {
        return 0;
    }
    const QString id = QString::fromStdString(formatUuid(device->bytes));
    if (kind == 1) {
        return session->clipboardSync() && session->allows(DevicePermissions::Kind::Clipboard, id) ? 1 : 0;
    }
    return 1;
}

}

Session::Session(QObject* parent) : QObject(parent) {}

QString Session::dataDirectory() {
    const QString home = qEnvironmentVariable("XDG_DATA_HOME");
    if (!home.isEmpty()) {
        return home + "/nexus";
    }
    return QDir::homePath() + "/.local/share/nexus";
}

QString Session::phoneDataFile(const QString& dataDir, const QString& id) {
    return dataDir + "/phone-" + id + ".json";
}

bool Session::sendFilesTo(const QString& id, const QStringList& paths) {
    const auto address = sendTarget(devices_, id.toStdString());
    if (!address || !core_) {
        return false;
    }
    if (!paths.isEmpty()) transferChime_.play(TransferChime::Sending);
    bool sent = true;
    for (const auto& path : paths) {
        if (!core_->sendFile(address->id, path.toStdString())) {
            status_ = QString::fromStdString(core_->error());
            note(status_);
            sent = false;
            continue;
        }
        note("Sending " + fileNameOf(path));
    }
    emit changed();
    return sent;
}

Session::~Session() {
    close();
}

void Session::close() {
    open_.store(false);
    emit closing();
    if (core_ && core_->raw() != nullptr) {
        nexus_set_media_callback(core_->raw(), nullptr, nullptr);
        nexus_media_stop(core_->raw());
        nexus_stream_stop(core_->raw());
        // A thread still sending may hold the core after this window is gone: no event may reach it then.
        core_->setCallback(nullptr, nullptr);
        core_->setWebPolicy(nullptr, nullptr);
    }
    core_.reset();
}

void Session::start(bool network) {
    network_ = network;
    dataDir_ = dataDirectory();
    QDir().mkpath(dataDir_);
    QFile permissions(dataDir_ + "/device-permissions.json");
    if (permissions.open(QIODevice::ReadOnly)) {
        permissions_ = DevicePermissions::parse(permissions.readAll().toStdString());
    }
    {
        QFile state(dataDir_ + "/clipboard-sync.txt");
        setClipboardSync(!state.open(QIODevice::ReadOnly) || state.readAll().trimmed() != "off");
    }
    const QString saved = dataDir_ + "/save-folder.txt";
    if (QFile::exists(saved)) {
        QFile file(saved);
        if (file.open(QIODevice::ReadOnly | QIODevice::Text)) {
            saveDir_ = QString::fromUtf8(file.readAll()).trimmed();
        }
    }
    if (saveDir_.isEmpty()) {
        saveDir_ = defaultDownloads();
    }
    QDir().mkpath(saveDir_);

    QString name = QSysInfo::machineHostName().trimmed();
    if (name.isEmpty()) {
        name = "Linux";
    }
    deviceName_ = name;
    if (keyringLocked(dataDir_.toUtf8().constData())) {
        // After an automatic sign-in the login keyring stays locked and the device key is in it.
        // GNOME asks for the password once; the core starts as soon as the keyring is open.
        status_ = "The login keyring is locked. Type its password when GNOME asks, and Nexus starts.";
        emit changed();
        std::thread([] { unlockKeyring(); }).detach();
        auto* wait = new QTimer(this);
        connect(wait, &QTimer::timeout, this, [this, wait] {
            if (!keyringLocked(dataDir_.toUtf8().constData())) {
                wait->stop();
                wait->deleteLater();
                status_.clear();
                open();
            }
        });
        wait->start(2000);
        return;
    }
    open();
}

void Session::open() {
    core_ = std::make_shared<Core>(dataDir_.toStdString(), deviceName_.toStdString(), saveDir_.toStdString());
    if (!core_->ok()) {
        status_ = QString::fromStdString(core_->error());
        core_.reset();
        emit changed();
        return;
    }
    core_->setCallback(onEvent, this);
    core_->setCapabilities(kCapabilities);
    core_->setWebPolicy(onWebPolicy, this);
    nexus_set_media_callback(core_->raw(), onMedia, this);
    open_.store(true);
    if (network_ && !core_->start()) {
        open_.store(false);
        status_ = QString::fromStdString(core_->error());
        core_.reset();
        emit changed();
        return;
    }

    const auto parts = splitTabs(core_->identityText());
    if (parts.size() >= 2) {
        localId_ = QString::fromStdString(parts[0]);
        deviceName_ = QString::fromStdString(parts[1]);
    }
    if (network_ && !core_->webAutostart()) {
        note(QString::fromStdString(core_->error()));
    }
    refresh();
    if (!network_) {
        return;
    }

    auto* timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, &Session::refresh);
    timer->start(1000);
}

void Session::refresh() {
    if (!core_ || !open_.load()) {
        return;
    }
    const auto previousTrusted = trusted_;
    trusted_.clear();
    for (const auto& line : splitLines(core_->trustedText())) {
        const auto parts = splitTabs(line);
        if (parts.size() < 4) {
            continue;
        }
        TrustedRecord record;
        record.id = parts[0];
        record.name = parts[1];
        record.fingerprint = parts[2];
        record.trust = trustFromText(parts[3]);
        if (parts.size() >= 5) {
            record.platform = parts[4];
        }
        trusted_.push_back(std::move(record));
    }

    const auto previousDevices = devices_;
    const auto previousSelected = selectedId_;
    devices_ = keepDevices(withOffline(core_->discover()), held_, nowMs());
    if (trusting_.isEmpty() && pairOverBluetooth && std::any_of(devices_.begin(), devices_.end(),
            [](const Device& d) { return d.trust == 0 && d.online && d.bluetooth; })) {
        NexusUuid seen{};
        if (core_->check(nexus_presence_refresh_candidate(core_->raw(), &seen))) {
            const auto id = QString::fromStdString(formatUuid(seen.bytes));
            if (!QUuid(id).isNull()) pairOverBluetooth(id, true, [](bool) {});
        }
    }
    // A short BLE presence may omit the name and platform; a confirmed device keeps its trusted identity.
    for (auto& device : devices_) {
        if (!device.name.empty() && !device.platform.empty()) {
            continue;
        }
        if (const auto* record = trustedRecord(QString::fromStdString(device.id)); record != nullptr) {
            if (device.name.empty()) {
                device.name = record->name;
            }
            if (device.platform.empty()) {
                device.platform = record->platform;
            }
        }
    }
    if (!selectedId_.isEmpty()) {
        const auto still = std::find_if(devices_.begin(), devices_.end(), [&](const Device& device) {
            return QString::fromStdString(device.id) == selectedId_;
        });
        if (still == devices_.end()) {
            selectedId_.clear();
        }
    }
    const bool sameDevices = previousDevices.size() == devices_.size()
        && std::equal(previousDevices.begin(), previousDevices.end(), devices_.begin(), [](const Device& left, const Device& right) {
               return left.id == right.id && left.name == right.name && left.host == right.host && left.port == right.port && left.online == right.online && left.trust == right.trust && left.lan == right.lan && left.direct == right.direct && left.bluetooth == right.bluetooth;
           });
    const bool sameTrusted = previousTrusted.size() == trusted_.size()
        && std::equal(previousTrusted.begin(), previousTrusted.end(), trusted_.begin(), [](const TrustedRecord& left, const TrustedRecord& right) {
               return left.id == right.id && left.name == right.name && left.trust == right.trust && left.platform == right.platform;
           });
    std::vector<QString> appeared;
    for (const auto& device : devices_) {
        if (device.trust != 1 || !device.online) {
            continue;
        }
        const auto before = std::find_if(previousDevices.begin(), previousDevices.end(), [&](const Device& old) { return old.id == device.id; });
        if (before == previousDevices.end() || !before->online || before->trust != 1 || before->capabilities != device.capabilities) {
            appeared.push_back(QString::fromStdString(device.id));
        }
    }
    if (!(sameDevices && sameTrusted && previousSelected == selectedId_ && !logDirty_)) {
        logDirty_ = false;
        emit changed();
    }
    for (const auto& id : appeared) {
        emit deviceAppeared(id);
    }
}

void Session::select(const QString& id) {
    if (selectedId_ == id) {
        return;
    }
    selectedId_ = id;
    emit changed();
}

void Session::sendFiles(const QStringList& paths) {
    const auto address = sendTarget(devices_, selectedId_.toStdString());
    if (!address || !core_) {
        if (core_ && sendDirect && !paths.isEmpty() && canSend()) sendDirect(selectedId_, paths);
        return;
    }
    sendFilesTo(selectedId_, paths);
}

void Session::cancel(const QString& id) {
    if (core_) {
        core_->cancelTransfer(id.toStdString());
    }
}

void Session::answerPairing(const QString& id, bool accept) {
    if (!core_) {
        return;
    }
    if (!core_->decidePairing(id.toStdString(), accept)) {
        status_ = QString::fromStdString(core_->error());
    }
    note(accept ? "Pairing allowed" : "Pairing declined");
    refresh();
}

void Session::answerTransfer(const QString& id, bool accept) {
    if (!core_) {
        return;
    }
    if (!core_->decideTransfer(id.toStdString(), accept)) {
        status_ = QString::fromStdString(core_->error());
    }
    note(accept ? "Incoming file accepted" : "Incoming file declined");
    emit changed();
}

bool Session::rename(const QString& name) {
    const QString trimmed = name.trimmed();
    if (!core_ || trimmed.isEmpty() || !core_->rename(trimmed.toStdString())) {
        if (core_) {
            status_ = QString::fromStdString(core_->error());
        }
        emit changed();
        return false;
    }
    deviceName_ = trimmed;
    emit changed();
    return true;
}

bool Session::setSaveDir(const QString& path) {
    const QString trimmed = path.trimmed();
    if (!core_ || trimmed.isEmpty()) {
        return false;
    }
    QDir().mkpath(trimmed);
    if (!core_->setSaveDir(trimmed.toStdString())) {
        status_ = QString::fromStdString(core_->error());
        emit changed();
        return false;
    }
    saveDir_ = trimmed;
    QFile file(dataDir_ + "/save-folder.txt");
    if (file.open(QIODevice::WriteOnly | QIODevice::Text | QIODevice::Truncate)) {
        QTextStream stream(&file);
        stream << trimmed;
    }
    emit changed();
    return true;
}

const std::vector<Device>& Session::devices() const { return devices_; }
const std::vector<TrustedRecord>& Session::trusted() const { return trusted_; }
const std::vector<Transfer>& Session::transfers() const { return transfers_; }
const QStringList& Session::log() const { return log_; }
QString Session::selectedId() const { return selectedId_; }
QString Session::deviceName() const { return deviceName_; }
QString Session::saveDir() const { return saveDir_; }
QString Session::status() const { return status_; }

bool Session::canSend() const {
    if (const auto* peer = device(selectedId_); peer && sendDirect && peer->online && peer->trust == 1 &&
        peer->bluetooth && !peer->lan && (peer->capabilities.empty() ||
        std::find(peer->capabilities.begin(), peer->capabilities.end(), "file-transfer") != peer->capabilities.end())) return true;
    return sendTarget(devices_, selectedId_.toStdString()).has_value();
}

void Session::dispatch(const AppEvent& event) {
    if (!open_.load()) {
        return;
    }
    switch (event.kind) {
    case NEXUS_EVENT_DEVICE_FOUND: {
        if (verbose_) {
            note("Found " + event.name);
        }
        const bool listed = std::any_of(devices_.begin(), devices_.end(), [&](const Device& device) {
            return device.id == event.deviceId.toStdString() && device.online;
        });
        refresh();
        // A trusted device that opened a new session, as Windows does: a Mac whose Nexus restarted within the
        // hold time was still listed, so it was never "appeared" and did not hear this computer's presence.
        const TrustedRecord* record = trustedRecord(event.deviceId);
        if (listed && record != nullptr && record->trust == 1) {
            emit deviceAppeared(event.deviceId);
        }
        break;
    }
    case NEXUS_EVENT_DEVICE_LOST:
        if (verbose_) {
            note("A device left");
        }
        emit deviceDisconnected(event.deviceId);
        refresh();
        break;
    case NEXUS_EVENT_PAIRING_REQUESTED:
        note(event.name + " wants to connect");
        emit pairingRequested(event.deviceId, event.name, event.platform, event.fingerprint, event.message);
        break;
    case NEXUS_EVENT_PAIRING_CODE:
        note("Waiting for " + event.name + " to allow, code " + event.message);
        emit pairingCode(event.deviceId, event.name, event.message);
        break;
    case NEXUS_EVENT_PAIRING_REJECTED:
        emit pairingEnded(event.deviceId);
        break;
    case NEXUS_EVENT_PAIRING_COMPLETED:
        note("Paired");
        emit pairingEnded(event.deviceId);
        refresh();
        break;
    case NEXUS_EVENT_TRUST_CHANGED:
        if (event.message == "removed" || event.message == "blocked") {
            permissions_.forget(event.deviceId.toStdString());
            held_.erase(event.deviceId.toStdString());
            savePermissions();
            QFile::remove(phoneDataFile(dataDir_, event.deviceId));
        }
        refresh();
        break;
    case NEXUS_EVENT_TRANSFER_REQUESTED:
        rememberTransfer(event.transferId.toStdString(), event.name.toStdString(), "Waiting");
        transferChime_.play(TransferChime::Receiving);
        note("Incoming " + event.name);
        if (const auto entry = expected_.find(event.deviceId); entry != expected_.end() && entry->second.first > 0 && entry->second.second > nowMs()) {
            // Asked for from this computer (Photos › Download): no question.
            if (--entry->second.first == 0) {
                expected_.erase(entry);
            }
            answerTransfer(event.transferId, true);
            break;
        }
        emit transferRequested(event.transferId, event.name, event.deviceId, event.total);
        emit changed();
        break;
    case NEXUS_EVENT_TRANSFER_PROGRESS: {
        rememberTransfer(event.transferId.toStdString(), event.name.toStdString(), "Transferring");
        const auto row = std::find_if(transfers_.begin(), transfers_.end(), [&](const Transfer& transfer) {
            return transfer.id == event.transferId.toStdString();
        });
        if (row != transfers_.end()) {
            row->done = event.done;
            row->total = event.total;
            if (!event.name.isEmpty()) {
                row->name = event.name.toStdString();
            }
        }
        emit changed();
        break;
    }
    case NEXUS_EVENT_TRANSFER_COMPLETED: {
        rememberTransfer(event.transferId.toStdString(), "", "Completed");
        const auto row = std::find_if(transfers_.begin(), transfers_.end(), [&](const Transfer& transfer) {
            return transfer.id == event.transferId.toStdString();
        });
        if (row != transfers_.end()) {
            row->finished = true;
            row->status = "Completed";
            row->done = row->total == 0 ? row->done : row->total;
            // The core names the saved files of a received transfer, one per line.
            row->path = event.message.section('\n', 0, 0).toStdString();
        }
        transferChime_.play(event.message.isEmpty() ? TransferChime::Sent : TransferChime::Received);
        note("Transfer completed");
        emit changed();
        break;
    }
    case NEXUS_EVENT_TRANSFER_FAILED:
        rememberTransfer(event.transferId.toStdString(), "", "Failed");
        status_ = event.message;
        note(event.message);
        emit changed();
        emit transferEnded(event.transferId);
        break;
    case NEXUS_EVENT_TRANSFER_CANCELLED:
        rememberTransfer(event.transferId.toStdString(), "", "Cancelled");
        note("Transfer cancelled");
        emit changed();
        emit transferEnded(event.transferId);
        break;
    case NEXUS_EVENT_CLIPBOARD:
        emit clipboardText(event.deviceId, event.message);
        break;
    case NEXUS_EVENT_CLIPBOARD_IMAGE:
        emit clipboardImage(event.deviceId, event.message);
        break;
    case NEXUS_EVENT_DEVICE_STATUS_REQUEST:
        emit deviceStatusRequested(event.deviceId);
        break;
    case NEXUS_EVENT_DEVICE_STATUS:
        emit deviceStatus(event.deviceId, event.model, event.systemName, event.batteryState, event.batteryPercent);
        break;
    case NEXUS_EVENT_FIND:
        emit findPacket(event.message);
        break;
    case NEXUS_EVENT_DRAG_FILES:
        emit dragFiles(event.deviceId, event.transferId, event.message.split('\n', Qt::SkipEmptyParts));
        break;
    case NEXUS_EVENT_FEATURE:
        emit featureArrived(event.deviceId, event.name, event.message);
        break;
    case NEXUS_EVENT_WEB_SCREEN:
        emit webScreen(event.message);
        break;
    case NEXUS_EVENT_WEB_INPUT:
        emit webInput(event.message);
        break;
    case NEXUS_EVENT_WEB_MEDIA:
        emit webMedia(event.message);
        break;
    case NEXUS_EVENT_WEB_SOUND:
        emit webSound(event.message);
        break;
    case NEXUS_EVENT_ERROR:
        if (!event.message.isEmpty()) {
            status_ = event.message;
            note(event.message);
            emit changed();
        }
        break;
    default:
        break;
    }
}

void Session::trustDevice(const QString& id) {
    if (!core_ || !trusting_.isEmpty()) {
        return;
    }
    trusting_ = id;
    trustStatus_ = "Waiting for the other device to allow this connection.";
    emit changed();
    // Connecting waits for the other side to allow it, so it runs off the window thread.
    std::string host;
    int port = 0;
    bool bleOnly = false;
    if (const Device* found = device(id); found != nullptr) {
        if (found->lan) {
            host = found->host;
            port = found->port;
        } else {
            bleOnly = found->trust == 0 && found->online && found->bluetooth && found->host.empty() && found->port == 0;
        }
    }
    QPointer<Session> self(this);
    if (bleOnly) {
        if (!pairOverBluetooth) {
            trusting_.clear();
            trustStatus_ = "The device could not be confirmed.";
            emit changed();
            return;
        }
        pairOverBluetooth(id, false, [self](bool connected) {
            QMetaObject::invokeMethod(qApp, [self, connected] {
                if (!self) {
                    return;
                }
                self->trustStatus_ = connected ? QString() : QString("The device could not be confirmed.");
                self->trusting_.clear();
                self->refresh();
                emit self->changed();
            }, Qt::QueuedConnection);
        });
        return;
    }
    std::shared_ptr<Core> core = core_;
    const std::string key = id.toStdString();
    std::thread([self, core, key, host, port] {
        const bool connected = (!host.empty() && core->connectHost(host, port)) || core->connectDevice(key);
        // The application, not this session, carries the answer back: the session may be gone by then.
        QMetaObject::invokeMethod(qApp, [self, connected] {
            if (!self) {
                return;
            }
            self->trustStatus_ = connected ? QString() : QString("The device could not be confirmed.");
            self->trusting_.clear();
            self->refresh();
            emit self->changed();
        }, Qt::QueuedConnection);
    }).detach();
}

void Session::setAllowed(DevicePermissions::Kind kind, const QString& id, bool allowed) {
    permissions_.set(kind, id.toStdString(), allowed);
    savePermissions();
    emit changed();
}

void Session::savePermissions() const {
    if (!network_) {
        return;
    }
    QFile file(dataDir_ + "/device-permissions.json");
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(QByteArray::fromStdString(permissions_.serialize()));
    }
}

void Session::removeTrusted(const QString& id) {
    // Added back later, it starts with everything on.
    permissions_.forget(id.toStdString());
    savePermissions();
    QFile::remove(phoneDataFile(dataDir_, id));
    if (core_ && !core_->removeTrust(id.toStdString())) {
        trustStatus_ = QString::fromStdString(core_->error());
    }
    refresh();
    emit changed();
}

void Session::blockDevice(const QString& id) {
    permissions_.forget(id.toStdString());
    savePermissions();
    QFile::remove(phoneDataFile(dataDir_, id));
    if (core_ && !core_->block(id.toStdString())) {
        trustStatus_ = QString::fromStdString(core_->error());
    }
    refresh();
    emit changed();
}

bool Session::reconnect(const QString& id) {
    if (!core_) {
        return false;
    }
    if (const Device* found = device(id); found != nullptr && found->lan && !found->host.empty() && found->port > 0) {
        if (core_->connectHost(found->host, found->port)) {
            return true;
        }
    }
    return core_->connectDevice(id.toStdString());
}

void Session::setStatus(const QString& text) {
    status_ = text;
    emit changed();
}

void Session::setMediaHandler(MediaHandler handler) {
    std::lock_guard<std::mutex> guard(mediaLock_);
    media_ = std::move(handler);
}

void Session::setStreamHandler(MediaHandler handler) {
    std::lock_guard<std::mutex> guard(mediaLock_);
    stream_ = std::move(handler);
}

void Session::setWebMediaHandler(MediaHandler handler) {
    std::lock_guard<std::mutex> guard(mediaLock_);
    webMedia_ = std::move(handler);
}

void Session::deliverMedia(const NexusMediaC& event) {
    std::lock_guard<std::mutex> guard(mediaLock_);
    if (event.kind >= NEXUS_MEDIA_STREAM_OPENED && event.kind <= NEXUS_MEDIA_STREAM_STOPPED) {
        if (stream_) {
            stream_(event);
        }
        return;
    }
    if (media_) {
        media_(event);
    }
    if (webMedia_) {
        webMedia_(event);
    }
}

bool Session::sendFeature(const QString& id, const QString& json) {
    NexusUuid peer{};
    if (!core_ || !parseUuid(id.toStdString(), peer.bytes)) {
        return false;
    }
    return core_->check(nexus_send_feature(core_->raw(), &peer, json.toUtf8().constData()));
}

std::vector<const Device*> Session::peers(const QString& feature, bool phonesOnly) const {
    std::vector<const Device*> list;
    const std::string name = feature.toStdString();
    for (const auto& device : devices_) {
        if (device.trust != 1 || !device.online || std::find(device.capabilities.begin(), device.capabilities.end(), name) == device.capabilities.end()) {
            continue;
        }
        if (phonesOnly && device.platform != "ios" && device.platform != "android") {
            continue;
        }
        list.push_back(&device);
    }
    return list;
}

void Session::expectFiles(const QString& id, int count) {
    expected_[id] = {count, nowMs() + 120000};
}

bool Session::openStream(const QString& id) {
    const Device* found = device(id);
    if (!core_ || found == nullptr || found->host.empty() || found->port <= 0) {
        status_ = "The other device is not on this network.";
        emit changed();
        return false;
    }
    // The address list is comma separated; the first one is the LAN address.
    const std::string host = found->host.substr(0, found->host.find(','));
    if (!core_->check(nexus_stream_open(core_->raw(), host.c_str(), static_cast<std::uint16_t>(found->port), 48000, 2))) {
        status_ = QString::fromStdString(core_->error());
        emit changed();
        return false;
    }
    return true;
}

void Session::sendStream(const std::shared_ptr<Core>& core, std::uint64_t timestampUs, const std::uint8_t* bytes, std::size_t length) {
    if (core) {
        NexusResult result = nexus_stream_send(core->raw(), timestampUs, bytes, length);
        if (result.message != nullptr) {
            nexus_string_free(result.message);
        }
    }
}

void Session::stopStream() {
    if (core_) {
        nexus_stream_stop(core_->raw());
    }
}

Core* Session::core() const { return core_.get(); }
std::shared_ptr<Core> Session::sharedCore() const { return core_; }
QString Session::localId() const { return localId_; }

QString Session::presenceId() const {
    Core* core = this->core();
    NexusUuid out{};
    if (core == nullptr || !core->check(nexus_presence_id(core->raw(), &out))) {
        return {};
    }
    return QString::fromStdString(formatUuid(out.bytes));
}

QString Session::resolvePresence(const QString& id) const {
    Core* core = this->core();
    NexusUuid seen{};
    if (core == nullptr || !parseUuid(id.toStdString(), seen.bytes)) {
        return id;
    }
    NexusUuid out{};
    if (!core->check(nexus_resolve_presence(core->raw(), &seen, &out))) {
        return id;
    }
    return QString::fromStdString(formatUuid(out.bytes));
}
QString Session::dataDir() const { return dataDir_; }
QString Session::trusting() const { return trusting_; }
QString Session::trustStatus() const { return trustStatus_; }

const Device* Session::device(const QString& id) const {
    const std::string key = id.toStdString();
    for (const auto& row : devices_) {
        if (row.id == key) {
            return &row;
        }
    }
    return nullptr;
}

const TrustedRecord* Session::trustedRecord(const QString& id) const {
    const std::string key = id.toStdString();
    for (const auto& record : trusted_) {
        if (record.id == key) {
            return &record;
        }
    }
    return nullptr;
}

void Session::note(const QString& line) {
    if (line.isEmpty()) {
        return;
    }
    log_.append(line);
    while (log_.size() > 200) {
        log_.removeFirst();
    }
    logDirty_ = true;
}

void Session::rememberTransfer(const std::string& id, const std::string& name, const std::string& status) {
    const auto found = std::find_if(transfers_.begin(), transfers_.end(), [&](const Transfer& transfer) { return transfer.id == id; });
    if (found == transfers_.end()) {
        Transfer transfer;
        transfer.id = id;
        transfer.name = name.empty() ? "File" : name;
        transfer.status = status;
        transfer.finished = status == "Completed" || status == "Failed" || status == "Cancelled";
        transfers_.push_back(std::move(transfer));
        return;
    }
    if (!name.empty()) {
        found->name = name;
    }
    found->status = status;
    found->finished = status == "Completed" || status == "Failed" || status == "Cancelled";
}

std::vector<Device> Session::withOffline(const std::vector<Device>& live) const {
    auto rows = live;
    for (const auto& record : trusted_) {
        if (record.trust != 1 || QString::fromStdString(record.id) == localId_) {
            continue;
        }
        const auto present = std::find_if(rows.begin(), rows.end(), [&](const Device& device) { return device.id == record.id; });
        if (present != rows.end()) {
            continue;
        }
        Device device;
        device.id = record.id;
        device.name = record.name.empty() ? "Device" : record.name;
        device.platform = record.platform;
        device.trust = 1;
        device.online = false;
        rows.push_back(std::move(device));
    }
    std::sort(rows.begin(), rows.end(), [](const Device& left, const Device& right) { return left.id < right.id; });
    return rows;
}

}
