#pragma once

#include "Ancs.hpp"

#include <QDBusMessage>
#include <QList>
#include <QObject>
#include <QString>

#include <deque>
#include <functional>
#include <map>
#include <optional>
#include <set>

class QTimer;

namespace nexus {

// Reads the notifications of one iPhone paired with this PC over ANCS, through BlueZ on D-Bus,
// and asks the iPhone for their actions. BlueZ keeps the bond; this connects, subscribes, and
// sets everything up again after every reconnect.
class AncsClient : public QObject {
    Q_OBJECT

public:
    // A paired Bluetooth device that reads as an iPhone: its BlueZ object path and its name.
    struct Phone {
        QString path;
        QString name;
    };

    explicit AncsClient(QObject* parent = nullptr);
    ~AncsClient() override;

    static QList<Phone> paired();

    void start(const QString& path, const QString& name);
    void stop();
    bool running() const { return !path_.isEmpty(); }
    // The BlueZ path of the chosen iPhone, or empty.
    QString path() const { return path_; }
    bool connected() const { return connected_; }
    // English, shown through L: status() has a %@ hole when statusValue() is not empty.
    QString status() const { return status_; }
    QString statusValue() const { return statusValue_; }
    // Positive is Answer or OK, negative is Decline or Clear.
    void perform(quint32 uid, bool positive);

signals:
    // A new or changed notification with its text.
    void posted(const nexus::IphoneNotification& item);
    void removed(quint32 uid);
    // The connection was set up again: the iPhone sends its notifications anew with new numbers.
    void cleared();
    void changed();
    // An action the iPhone did not take; English.
    void failed(QString text);

private slots:
    void propertiesChanged(const QDBusMessage& message);

private:
    void check();
    void connectDevice();
    void setup();
    void subscribe(const QString& characteristic, std::function<void(bool)> done);
    void teardown();
    void retryLater();
    void sourceArrived(const QByteArray& value);
    void dataArrived(const QByteArray& value);
    void next();
    void finish();
    void write(const std::vector<std::uint8_t>& request, std::function<void(QString)> done);
    void setStatus(const QString& text, const QString& value = {});

    QString path_;
    QString name_;
    QString status_ = "Off.";
    QString statusValue_;
    QString source_;
    QString control_;
    QString data_;
    bool connected_ = false;
    bool busy_ = false;
    bool connecting_ = false;
    bool settingUp_ = false;
    int generation_ = 0;
    QTimer* retry_ = nullptr;
    QTimer* answer_ = nullptr;
    AncsAssembler assembler_;
    std::deque<AncsEvent> queue_;
    std::set<std::uint32_t> live_;
    std::map<std::string, std::string> appNames_;
    std::optional<AncsEvent> event_;
    std::optional<AncsResponse> response_;
};

}
