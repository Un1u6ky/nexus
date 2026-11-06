#pragma once

#include "Core.hpp"

#include <QObject>
#include <QString>
#include <QStringList>
#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace nexus {

struct AppEvent {
    int kind = 0;
    QString deviceId;
    QString transferId;
    QString name;
    QString platform;
    QString fingerprint;
    QString message;
    std::uint64_t done = 0;
    std::uint64_t total = 0;
    QString model;
    QString systemName;
    QString batteryState;
    int batteryPercent = -1;
};

// The capabilities this app advertises, the same set as Mac and Windows.
inline constexpr const char* kCapabilities = "file-transfer,clipboard,device-context,battery,find-device";

using MediaHandler = std::function<void(const NexusMediaC& event)>;

class Session : public QObject {
    Q_OBJECT

public:
    explicit Session(QObject* parent = nullptr);
    ~Session() override;

    void start();
    void refresh();
    void select(const QString& id);
    void sendFiles(const QStringList& paths);
    void sendFolder(const QString& path);
    void cancel(const QString& id);
    void answerPairing(const QString& id, bool accept);
    void answerTransfer(const QString& id, bool accept);
    bool rename(const QString& name);
    bool setSaveDir(const QString& path);
    void dispatch(const AppEvent& event);
    void trustDevice(const QString& id);
    void removeTrusted(const QString& id);
    void blockDevice(const QString& id);
    // Connects to a trusted device by its LAN address, else by id. Used before a retry.
    bool reconnect(const QString& id);
    void setStatus(const QString& text);
    // Called on the core's media thread; the handler copies what it keeps.
    void setMediaHandler(MediaHandler handler);
    void deliverMedia(const NexusMediaC& event);

    Core* core() const;
    const Device* device(const QString& id) const;
    const TrustedRecord* trustedRecord(const QString& id) const;
    QString localId() const;
    QString dataDir() const;
    QString trusting() const;
    QString trustStatus() const;

    const std::vector<Device>& devices() const;
    const std::vector<TrustedRecord>& trusted() const;
    const std::vector<Transfer>& transfers() const;
    const QStringList& log() const;
    QString selectedId() const;
    QString deviceName() const;
    QString saveDir() const;
    QString status() const;
    bool canSend() const;

signals:
    void changed();
    void pairingRequested(QString id, QString name, QString platform, QString fingerprint);
    void transferRequested(QString id, QString name, QString peerId, quint64 bytes);
    void clipboardText(QString peerId, QString text);
    void clipboardImage(QString peerId, QString path);
    void deviceStatusRequested(QString peerId);
    void deviceStatus(QString peerId, QString model, QString system, QString state, int percent);
    void findPacket(QString hex);
    void dragFiles(QString peerId, QString dragId, QStringList paths);

private:
    void note(const QString& line);
    void rememberTransfer(const std::string& id, const std::string& name, const std::string& status);
    std::vector<Device> withOffline(const std::vector<Device>& live) const;

    std::unique_ptr<Core> core_;
    std::atomic<bool> open_{false};
    std::map<std::string, HeldDevice> held_;
    std::vector<Device> devices_;
    std::vector<TrustedRecord> trusted_;
    std::vector<Transfer> transfers_;
    QStringList log_;
    QString selectedId_;
    QString deviceName_;
    QString localId_;
    QString saveDir_;
    QString status_;
    QString dataDir_;
    QString trusting_;
    QString trustStatus_;
    bool logDirty_ = false;
    std::mutex mediaLock_;
    MediaHandler media_;
};

}
