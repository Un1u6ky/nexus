#pragma once

#include "NotificationList.hpp"
#include "Page.hpp"

#include "Ancs.hpp"

#include <QHash>
#include <QString>

class QComboBox;
class QLabel;
class QPushButton;
class QTimer;
class QVBoxLayout;

namespace nexus {

class AncsClient;
class DesktopPortal;
class Session;
class Switch;

// A phone's notifications, listed here and shown as desktop notifications: an Android phone shares
// them over Nexus, an iPhone paired with this PC gives them over Bluetooth (ANCS).
class NotificationsPage : public Page {
    Q_OBJECT

public:
    NotificationsPage(Session* session, QWidget* parent);

    QString title() const override { return "Notifications"; }
    QString group() const override { return "Phone"; }
    Glyph glyph() const override { return Glyph::Bell; }
    QWidget* side() override { return nullptr; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    // An iPhone is connected for its notifications now, so it is near this PC.
    bool iphoneConnected() const;
    void render() override;

signals:
    // How many came since the page was last on screen.
    void unreadChanged(int count);

private slots:
    // Copy or Paste was pressed on a desktop notification.
    void actionInvoked(uint id, const QString& key);
    void notificationClosed(uint id, uint reason);

private:
    // The one-time code of a notification; a call has none.
    static std::optional<std::string> codeOf(const PhoneNotification& item, bool call);
    // A new notification: its code goes to the clipboard at once, and it pops up.
    void arrived(const QString& key, const PhoneNotification& item, bool call);
    // Types the code into the window that has the keyboard, the way AutoFill puts in a code.
    void paste(const QString& code);
    void receive(const QString& peerId, const QString& json);
    void fill();
    void popup(const QString& key, const PhoneNotification& item, const std::optional<std::string>& code);
    void iphonePosted(const IphoneNotification& item);
    void iphoneRemoved(quint32 uid);
    void iphoneCleared();
    void listIphones();
    void applyIphone();
    void saveIphone();
    void showIphoneStatus();

    Session* session_;
    QWidget* detail_ = nullptr;
    Switch* popups_ = nullptr;
    QLabel* nearby_ = nullptr;
    QPushButton* clear_ = nullptr;
    QVBoxLayout* items_ = nullptr;
    QString file_;
    NotificationList list_;
    QHash<QString, quint32> shown_;
    // The code each shown desktop notification carries, by its id.
    QHash<quint32, QString> codes_;
    // GNOME's remote desktop, held only while a code is typed for Paste.
    DesktopPortal* typer_ = nullptr;
    QTimer* typerStop_ = nullptr;
    QString nearbyText_;
    // The iPhone side: on or off, the paired iPhone that was picked, and what the client says.
    AncsClient* ancs_ = nullptr;
    Switch* iphoneOn_ = nullptr;
    QComboBox* iphones_ = nullptr;
    QLabel* iphoneStatus_ = nullptr;
    QString iphoneFile_;
    QString iphonePath_;
    QString iphoneName_;
    QString iphoneNote_;
    QHash<quint32, IphoneNotification> iphoneItems_;
    int unread_ = 0;
};

}
