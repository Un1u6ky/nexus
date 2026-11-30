#pragma once

#include <QObject>
#include <QString>

#include <map>
#include <memory>

namespace nexus {

struct MdnsService {
    QString name;
    QString host;
    int port = 0;
    std::map<QString, QString> txt;
};

// Avahi, for the UDP services the core does not cover: _nexusrd._udp and _nexusptr._udp.
// Callbacks arrive on the window thread.
class Mdns : public QObject {
    Q_OBJECT

public:
    explicit Mdns(QObject* parent = nullptr);
    ~Mdns() override;

    void publish(const QString& type, const QString& name, int port, const std::map<QString, QString>& txt);
    // A snapshot run announces nothing, so other devices never see a second copy of this computer.
    static void setSilent(bool silent);
    void unpublish(const QString& type);
    void browse(const QString& type);

signals:
    void found(QString type, MdnsService service);
    void lost(QString type, QString name);

public:
    struct State;

private:
    std::unique_ptr<State> state_;
};

}
