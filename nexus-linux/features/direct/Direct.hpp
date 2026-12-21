#pragma once

#include "Core.hpp"
#include <QObject>
#include <functional>
#include <QByteArray>
#include <memory>
#include <atomic>

namespace nexus {
class BluetoothNearby;
class Session;

class Direct : public QObject {
public:
    Direct(Session* session, BluetoothNearby* radio, QObject* parent);
    ~Direct() override;
    void start(const QString& id);
    void stop();
    QString peer() const { return peer_; }
    std::function<void()> changed;
private:
    struct Run {
        std::shared_ptr<Core> core;
        NexusUuid key{};
        std::atomic_bool stop{false}, opening{false}, done{false}, connected{false};
        void cancel() {
            stop = true;
            if (opening) nexus_direct_cancel(core->raw(), &key);
        }
    };
    void reset();
    void poll();
    QByteArray read(const QString& from);
    bool write(const QString& from, const QByteArray& input);
    void ask(const QString& id, std::function<void(bool)> decision);
    void requestHost(const QString& id);
    QString waiting_;
    qint64 waitingUntil_ = 0;
    qint64 nextWake_ = 0;
    void launch(NexusUuid key, NexusUuid target, std::string address, std::string type, QByteArray host, QString characteristic = {});
    Session* session_;
    BluetoothNearby* radio_;
    QString owner_, peer_;
    NexusUuid attempt_{}, target_{};
    QByteArray reply_;
    qint64 deadline_ = 0;
    std::shared_ptr<Run> run_;
};
}
