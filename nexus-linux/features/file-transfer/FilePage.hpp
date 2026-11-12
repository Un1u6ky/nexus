#pragma once

#include "DeviceList.hpp"
#include "Page.hpp"

#include <QStringList>

class QLabel;
class QLineEdit;
class QListWidget;
class QPushButton;
class QStackedWidget;
class QVBoxLayout;

namespace nexus {

class DeviceListWidget;
class DropZone;
class Session;

class FilePage : public Page {
    Q_OBJECT

public:
    FilePage(Session* session, QWidget* parent);

    QString title() const override { return "File transfer"; }
    Glyph glyph() const override { return Glyph::Transfer; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

private:
    void sendPaths(const QStringList& paths);
    void renderTransfers();

    Session* session_;
    QWidget* side_ = nullptr;
    QWidget* detail_ = nullptr;
    QStackedWidget* lists_ = nullptr;
    DeviceListWidget* devices_ = nullptr;
    QListWidget* log_ = nullptr;
    QLineEdit* name_ = nullptr;
    QStackedWidget* states_ = nullptr;
    QLabel* emptyTitle_ = nullptr;
    QLabel* emptyHint_ = nullptr;
    QLabel* peerName_ = nullptr;
    QLabel* peerDetail_ = nullptr;
    QPushButton* sendFiles_ = nullptr;
    QPushButton* sendFolder_ = nullptr;
    QLabel* error_ = nullptr;
    QVBoxLayout* progress_ = nullptr;
    DropZone* drop_ = nullptr;
    QWidget* transfers_ = nullptr;
    QString transfersKey_;
};

}
