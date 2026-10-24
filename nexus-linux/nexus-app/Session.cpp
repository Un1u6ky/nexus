#include "Session.hpp"

#include "Uuid.hpp"

#include "nexus.h"

#include <QDir>
#include <QFile>
#include <QSysInfo>
#include <QMetaObject>
#include <QStandardPaths>
#include <QTextStream>
#include <QTimer>

#include <algorithm>
#include <chrono>

namespace nexus {
namespace {

QString dataDirectory() {
    const QString home = qEnvironmentVariable("XDG_DATA_HOME");
    if (!home.isEmpty()) {
        return home + "/nexus";
    }
    return QDir::homePath() + "/.local/share/nexus";
}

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
    QMetaObject::invokeMethod(session, [session, copy] { session->dispatch(copy); }, Qt::QueuedConnection);
}

}

Session::Session(QObject* parent) : QObject(parent) {}

Session::~Session() {
    open_.store(false);
    core_.reset();
}

void Session::start() {
    dataDir_ = dataDirectory();
    QDir().mkpath(dataDir_);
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
    core_ = std::make_unique<Core>(dataDir_.toStdString(), name.toStdString(), saveDir_.toStdString());
    if (!core_->ok()) {
        status_ = QString::fromStdString(core_->error());
        core_.reset();
        emit changed();
        return;
    }
    core_->setCallback(onEvent, this);
    open_.store(true);
    if (!core_->start()) {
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
    refresh();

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
        record.trust = trustFromText(parts[3]);
        if (parts.size() >= 5) {
            record.platform = parts[4];
        }
        trusted_.push_back(std::move(record));
    }

    const auto previousDevices = devices_;
    const auto previousSelected = selectedId_;
    devices_ = keepDevices(withOffline(core_->discover()), held_, nowMs());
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
               return left.id == right.id && left.name == right.name && left.host == right.host && left.port == right.port && left.online == right.online && left.trust == right.trust && left.lan == right.lan && left.bluetooth == right.bluetooth;
           });
    const bool sameTrusted = previousTrusted.size() == trusted_.size()
        && std::equal(previousTrusted.begin(), previousTrusted.end(), trusted_.begin(), [](const TrustedRecord& left, const TrustedRecord& right) {
               return left.id == right.id && left.name == right.name && left.trust == right.trust && left.platform == right.platform;
           });
    if (sameDevices && sameTrusted && previousSelected == selectedId_ && !logDirty_) {
        return;
    }
    logDirty_ = false;
    emit changed();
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
        return;
    }
    for (const auto& path : paths) {
        if (!core_->sendFile(address->id, path.toStdString())) {
            status_ = QString::fromStdString(core_->error());
            note(status_);
            continue;
        }
        note("Sending " + fileNameOf(path));
    }
    emit changed();
}

void Session::sendFolder(const QString& path) {
    sendFiles({path});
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
    return sendTarget(devices_, selectedId_.toStdString()).has_value();
}

void Session::dispatch(const AppEvent& event) {
    if (!open_.load()) {
        return;
    }
    switch (event.kind) {
    case NEXUS_EVENT_DEVICE_FOUND:
        note("Found " + event.name);
        refresh();
        break;
    case NEXUS_EVENT_DEVICE_LOST:
        note("A device left");
        refresh();
        break;
    case NEXUS_EVENT_PAIRING_REQUESTED:
        note(event.name + " wants to connect");
        emit pairingRequested(event.deviceId, event.name, event.platform, event.fingerprint);
        break;
    case NEXUS_EVENT_PAIRING_COMPLETED:
        note("Paired");
        refresh();
        break;
    case NEXUS_EVENT_TRUST_CHANGED:
        refresh();
        break;
    case NEXUS_EVENT_TRANSFER_REQUESTED:
        rememberTransfer(event.transferId.toStdString(), event.name.toStdString(), "Waiting");
        note("Incoming " + event.name);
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
        }
        note("Transfer completed");
        emit changed();
        break;
    }
    case NEXUS_EVENT_TRANSFER_FAILED:
        rememberTransfer(event.transferId.toStdString(), "", "Failed");
        status_ = event.message;
        note(event.message);
        emit changed();
        break;
    case NEXUS_EVENT_TRANSFER_CANCELLED:
        rememberTransfer(event.transferId.toStdString(), "", "Cancelled");
        note("Transfer cancelled");
        emit changed();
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
