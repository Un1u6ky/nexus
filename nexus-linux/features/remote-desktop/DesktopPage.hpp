#pragma once

#include "Mdns.hpp"
#include "Page.hpp"

#include <QPointer>
#include <QStackedWidget>

#include <map>

class QComboBox;
class QLabel;
class QPushButton;

namespace nexus {

class DesktopHost;
class DesktopViewer;
class DeviceListWidget;
class Session;

class DesktopPage : public Page {
    Q_OBJECT

public:
    DesktopPage(Session* session, Mdns* mdns, QWidget* parent);

    QString title() const override { return "Remote desktop"; }
    Glyph glyph() const override { return Glyph::Display; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void render() override;

private:
    struct Sharing {
        QString id;
        QString host;
        QString mode;
    };
    void view();
    void fillMonitors();

    Session* session_;
    Mdns* mdns_;
    DesktopHost* host_ = nullptr;
    QWidget* side_ = nullptr;
    QStackedWidget* detail_ = nullptr;
    DeviceListWidget* computers_ = nullptr;
    QLabel* status_ = nullptr;
    QComboBox* fps_ = nullptr;
    QComboBox* monitor_ = nullptr;
    QPushButton* share_ = nullptr;
    QPushButton* stopShare_ = nullptr;
    QLabel* peerName_ = nullptr;
    QLabel* peerHost_ = nullptr;
    QLabel* error_ = nullptr;
    QString selected_;
    std::map<QString, Sharing> sharing_;
    QPointer<DesktopViewer> viewer_;
};

}
