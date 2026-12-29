#pragma once

#include "Core.hpp"
#include <QObject>
#include <functional>
#include <QByteArray>
#include <QStringList>
#include <memory>
#include <atomic>
#include <mutex>

namespace nexus {
class BluetoothNearby;
class Session;

class Direct : public QObject {
public:
    Direct(Session* session, BluetoothNearby* radio, QObject* parent);
    ~Direct() override;
    void start(const QString& id, bool requested = false, bool raw = false);
    void send(const QString& id, const QStringList& paths);
    /// Opens a direct route for a feature. done runs once on the window thread with the result.
    void connectRoute(const QString& id, std::function<void(bool)> done);
    void cancelConnect(const QString& id);
    /// Manual pairing or trusted-only refresh. done runs on the window thread.
    void pair(const QString& id, std::function<void(bool)> done, bool refresh = false);
    void stop();
    QString peer() const { return peer_; }
    std::function<void()> changed;
    std::function<bool()> busy;
private:
    struct Run {
        std::shared_ptr<Core> core;
        NexusUuid key{};
        std::atomic_bool stop{false}, opening{false}, done{false}, connected{false};
        std::atomic_int consent{0}; // 1 requested, 2 showing, 3 accepted, -1 declined
        NexusUuid target{};
        QString error;
        void cancel() {
            stop = true;
            if (opening) nexus_direct_cancel(core->raw(), &key);
        }
    };
    struct PairRun {
        QString path;
        std::shared_ptr<Core> core;
        NexusUuid seen{}, key{};
        std::mutex keyMutex;
        std::atomic_bool stop{false};
    };
    void reset();
    void poll();
    QByteArray read(const QString& from);
    bool write(const QString& from, const QByteArray& input);
    void ask(const QString& id, std::function<void(bool)> decision);
    void requestHost(const QString& id, int retries = 2);
    void applyPlan(const QString& id, NexusUuid target, int plan, bool raw = false);
    void completeConnect(bool ok);
    quint64 generation_ = 0;
    QString waiting_;
    qint64 waitingUntil_ = 0;
    qint64 nextWake_ = 0;
    void launch(NexusUuid key, NexusUuid target, std::string address, std::string type, QByteArray host, QString characteristic = {});
    Session* session_;
    BluetoothNearby* radio_;
    QString owner_, peer_;
    QString sendPeer_;
    QStringList pendingFiles_;
    QString connectPeer_;
    std::function<void(bool)> connectDone_;
    NexusUuid attempt_{}, target_{};
    NexusUuid pairKey_{};
    bool refreshingPresence_ = false;
    int pairLimit_ = 19;
    QByteArray reply_;
    qint64 deadline_ = 0;
    std::shared_ptr<Run> run_;
    std::shared_ptr<PairRun> pairRun_;
};
}
