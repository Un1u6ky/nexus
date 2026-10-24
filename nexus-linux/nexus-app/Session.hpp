#pragma once

#include "Core.hpp"

#include <QObject>
#include <QString>
#include <QStringList>
#include <atomic>
#include <cstdint>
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
};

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
    bool logDirty_ = false;
};

}
