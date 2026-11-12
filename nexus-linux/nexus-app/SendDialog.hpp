#pragma once

#include <QDialog>
#include <QStringList>

class QLabel;

namespace nexus {

class DeviceListWidget;
class Session;

// Share with Nexus: the files picked in the file manager, and the devices they can go to.
class SendDialog : public QDialog {
    Q_OBJECT

public:
    SendDialog(Session* session, QStringList paths, QWidget* parent = nullptr);

private:
    void fill();
    void send(const QString& id);

    Session* session_;
    QStringList paths_;
    DeviceListWidget* devices_ = nullptr;
    QLabel* status_ = nullptr;
};

}
