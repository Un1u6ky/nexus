#pragma once

#include <QObject>
#include <QString>

#include <map>

class QTimer;
class QUdpSocket;

namespace nexus {

class Session;

// Finds a sharing computer at the address the file session already knows.
// mDNS does not cross a mesh network such as Tailscale, so each trusted computer is asked directly every few seconds.
class DesktopProbe : public QObject {
    Q_OBJECT

public:
    explicit DesktopProbe(Session* session, QObject* parent = nullptr);

    // The map key a page keeps a probe answer under, apart from the mDNS service names.
    static QString key(const QString& id) { return "probe:" + id; }

signals:
    void answered(const QString& id, const QString& host, const QString& mode);
    // No answer for a while: the computer stopped sharing or left.
    void expired(const QString& id);

private:
    void tick();
    void read();

    Session* session_;
    QUdpSocket* socket_;
    QTimer* timer_;
    std::map<QString, QString> expected_;
    std::map<QString, qint64> seen_;
};

}
