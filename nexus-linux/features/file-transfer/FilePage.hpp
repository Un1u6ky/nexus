#pragma once

#include "DeviceList.hpp"

#include <QStringList>
#include <QWidget>

class QLabel;
class QListWidget;
class QPushButton;
class QStackedWidget;
class QVBoxLayout;

namespace nexus {

class FilePage : public QWidget {
    Q_OBJECT

public:
    explicit FilePage(QWidget* parent = nullptr);

    void setDevices(const std::vector<Device>& devices, const QString& selectedId);
    void setTrusted(const std::vector<TrustedRecord>& records);
    void setLog(const QStringList& lines);
    void setTransfers(const std::vector<Transfer>& transfers);
    void setDetail(const QString& text);
    void setSendEnabled(bool enabled);

signals:
    void deviceSelected(QString id);
    void sendFilesRequested();
    void sendFolderRequested();
    void cancelRequested(QString id);

private:
    void showSection(int section);

    QListWidget* devices_ = nullptr;
    QListWidget* trusted_ = nullptr;
    QListWidget* log_ = nullptr;
    QStackedWidget* stack_ = nullptr;
    QLabel* detail_ = nullptr;
    QPushButton* sendFiles_ = nullptr;
    QPushButton* sendFolder_ = nullptr;
    QVBoxLayout* progress_ = nullptr;
    bool filling_ = false;
};

}
