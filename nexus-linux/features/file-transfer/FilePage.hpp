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

class DropZone;
class Session;

class FilePage : public Page {
    Q_OBJECT

public:
    FilePage(Session* session, QWidget* parent);

    QString title() const override { return "File transfer"; }
    QString tab() const override { return "files"; }
    Glyph glyph() const override { return Glyph::Transfer; }
    Pick pick() const override { return Pick::Any; }
    void select(const QString& id) override;
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

private:
    void sendPaths(const QStringList& paths);
    // Files copied in Files (the file manager) go to the device.
    void paste();
    void renderTransfers();

    Session* session_;
    QWidget* detail_ = nullptr;
    QStackedWidget* states_ = nullptr;
    QLabel* emptyTitle_ = nullptr;
    QLabel* emptyHint_ = nullptr;
    QLabel* peerName_ = nullptr;
    QLabel* peerDetail_ = nullptr;
    QPushButton* sendFiles_ = nullptr;
    QPushButton* sendFolder_ = nullptr;
    QPushButton* paste_ = nullptr;
    QLabel* error_ = nullptr;
    QVBoxLayout* progress_ = nullptr;
    DropZone* drop_ = nullptr;
    QWidget* transfers_ = nullptr;
    QString transfersKey_;
};

}
