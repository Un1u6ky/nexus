#pragma once

#include "Page.hpp"

#include <QPointer>
#include <QStackedWidget>
#include <QString>

#include <functional>
#include <map>

class QComboBox;
class QLabel;
class QPushButton;

namespace nexus {

class MonitorModes;

class DesktopHost;
class DesktopViewer;
class Mdns;
class Session;
struct Device;

// Virtual display: this computer gets a new monitor that another computer shows full screen,
// or this computer's screen becomes the monitor of another one. The picture and input go over NXRD.
class VirtualDisplayPage : public Page {
    Q_OBJECT

public:
    VirtualDisplayPage(Session* session, Mdns* mdns, QWidget* parent);
    bool viewing() const { return !viewer_.isNull(); }
    std::function<void(const QString&, std::function<void(bool)>)> connectDirect;
    std::function<void(const QString&)> cancelDirect;
    void cancelPending();

    QString title() const override { return "Virtual display"; }
    Glyph glyph() const override { return Glyph::Screens; }
    QString section() const override { return "screen"; }
    QString tab() const override { return "display"; }
    // Phones too: a phone can be this computer's display, asked for from its own Nexus.
    Pick pick() const override { return Pick::Any; }
    void select(const QString& id) override;
    QWidget* detail() override { return page_; }
    void shown() override;
    void render() override;

private:
    // The chosen device's tile on the row, as on Devices: a circle in its platform's colour with a white mark.
    void showPlatform(const QString& platform);
    struct Offer {
        QString id;
        QString host;
    };
    void use();
    bool canDirect(const Device* device) const;
    void requestDirect();
    void finishDirect(const QString& id, unsigned token, bool ok);
    void failDirect(const QString& message);
    int rate() const;
    // In an X11 session: the Wayland session to switch to, read again whenever the page shows.
    void readSession();
    void switchToWayland();

    Session* session_;
    DesktopHost* host_ = nullptr;
    QWidget* page_ = nullptr;
    // The chosen computer: waiting for it to offer itself as a display, or Use as display.
    // The chosen computer's row: waiting for it to ask for a display, or Use as display.
    QWidget* detail_ = nullptr;
    QLabel* peerState_ = nullptr;
    QPushButton* useButton_ = nullptr;
    QLabel* status_ = nullptr;
    QComboBox* rate_ = nullptr;
    QPushButton* add_ = nullptr;
    QPushButton* stop_ = nullptr;
    QPushButton* wayland_ = nullptr;
    QLabel* waylandNote_ = nullptr;
    // AccountsService's object for this person, the Wayland session to offer, and the saved one.
    QString account_;
    QString waylandTarget_;
    QString savedSession_;
    QString waylandError_;
    QLabel* peerName_ = nullptr;
    QLabel* peerIcon_ = nullptr;
    QLabel* error_ = nullptr;
    QString selected_;
    QString rateFile_;
    std::map<QString, Offer> offers_;
    QPointer<DesktopViewer> viewer_;
    MonitorModes* modes_ = nullptr;
    bool wasSharing_ = false;
    QString pendingDirect_;
    bool directReady_ = false;
    unsigned directGeneration_ = 0;
};

}
