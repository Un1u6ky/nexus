#pragma once

#include "Page.hpp"
#include "WebStatus.hpp"

#include <QString>
#include <QTimer>

class QFrame;
class QLabel;
class QVBoxLayout;
class QWidget;

namespace nexus {

class Session;
class Switch;

// Settings › Nexus Web: switches the local browser server on and off, shows the addresses, the one-time
// pairing code and QR, and lists the paired browsers with their permissions.
class WebPage : public Page {
    Q_OBJECT

public:
    WebPage(Session* session, QWidget* parent);

    QString title() const override { return "Nexus Web"; }
    // Not a tab of its own: its rows stand in Settings.
    QString section() const override { return {}; }
    QString tab() const override { return "web"; }
    Glyph glyph() const override { return Glyph::Link; }
    QWidget* detail() override { return detail_; }
    void render() override { refresh(true); }
    void shown() override { refresh(true); }

private:
    void refresh(bool force = false);
    void rebuild();
    void setEnabled(bool on);
    void rotateCode();
    void setPermission(const QString& deviceId, const QString& key, bool allowed);
    void disconnectBrowser(const QString& deviceId);
    void revokeBrowser(const QString& deviceId, const QString& name);
    void stopBrowserMedia();
    void updateCodeNote();
    QFrame* browserCard(const WebBrowser& browser);

    Session* session_;
    QWidget* detail_ = nullptr;
    QVBoxLayout* dynamicLayout_ = nullptr;
    Switch* allow_ = nullptr;
    QLabel* error_ = nullptr;
    QLabel* codeNote_ = nullptr;
    QTimer timer_;
    WebStatus status_;
    QString errorText_;
    bool busy_ = false;
};

}
