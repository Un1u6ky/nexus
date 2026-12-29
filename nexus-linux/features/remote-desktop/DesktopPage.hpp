#pragma once

#include "Mdns.hpp"
#include "Page.hpp"

#include <QPointer>
#include <QStackedWidget>

#include <functional>
#include <map>

class QComboBox;
class QLabel;
class QPushButton;

namespace nexus {

class DesktopHost;
class DesktopViewer;
class Session;
struct Device;

class DesktopPage : public Page {
    Q_OBJECT

public:
    // This computer's screen is shown on another device now. Update asks before it stops that.
    bool sharing() const;
    bool viewing() const { return !viewer_.isNull(); }
    DesktopPage(Session* session, Mdns* mdns, QWidget* parent);
    std::function<void(const QString&, std::function<void(bool)>)> connectDirect;
    std::function<void(const QString&)> cancelDirect;
    void cancelPending();

    QString title() const override { return "Remote desktop"; }
    Glyph glyph() const override { return Glyph::Display; }
    QString section() const override { return "screen"; }
    QString tab() const override { return "desktop"; }
    Pick pick() const override { return Pick::Computers; }
    void select(const QString& id) override;
    QWidget* detail() override { return page_; }
    void render() override;

private:
    struct Sharing {
        QString id;
        QString host;
        QString mode;
    };
    void view();
    void fillMonitors();
    bool canDirect(const Device* device) const;
    void requestDirect();
    void finishDirect(const QString& id, unsigned token, bool ok);
    void failDirect(const QString& message);

    Session* session_;
    Mdns* mdns_;
    DesktopHost* host_ = nullptr;
    QWidget* page_ = nullptr;
    // The chosen computer's row: waiting for its screen, or View.
    QWidget* detail_ = nullptr;
    QPushButton* viewButton_ = nullptr;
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
    QString pendingDirect_;
    bool directReady_ = false;
    unsigned directGeneration_ = 0;
};

}
