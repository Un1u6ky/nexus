#pragma once

#include "NotificationList.hpp"
#include "Page.hpp"

#include "Ancs.hpp"

#include <QHash>
#include <QString>

class QComboBox;
class QLabel;
class QLineEdit;
class QPushButton;
class QTimer;
class QVBoxLayout;

namespace nexus {

class AncsClient;
class CodeClipboard;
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
    QString section() const override { return "phone"; }
    QString tab() const override { return "notifications"; }
    Glyph glyph() const override { return Glyph::Bell; }
    // A group of another feature at the top of the phone's notifications page: Quiet mode.
    void addGroup(const QString& title, QWidget* group);
    QWidget* detail() override { return detail_; }
    void shown() override;
    // An iPhone is connected for its notifications now, so it is near this PC.
    bool iphoneConnected() const;
    // The iPhone sending over Bluetooth may show its notifications: its confirmed iPhone's page says so.
    bool iphoneAllowed() const;
    // The confirmed iPhone matched to the Bluetooth link, or empty when it cannot be told.
    QString iphoneDeviceId() const;
    // The BlueZ path of the iPhone paired for its notifications, or empty.
    QString iphoneDevicePath() const;
    bool desktopAlerts() const;
    bool actOnCall(const QString& peer, quint32 uid, bool answer);
    void render() override;

signals:
    void iphoneCall(QString peer, const IphoneNotification& call);
    void iphoneCallGone(quint32 uid);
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
    // Reads the paired iPhones again and takes up one paired anew, without turning this off and on.
    void lookForIphone();
    // Sends the typed text as the answer to a shared notification.
    void sendReply(const PhoneNotification& item, const QString& text);
    // A line under "On this PC": a reply was sent, or the phone could not pass it on.
    void say(const QString& text, bool brief);

    Session* session_;
    QWidget* detail_ = nullptr;
    Switch* popups_ = nullptr;
    Switch* copyCodes_ = nullptr;
    QString copyFile_;
    CodeClipboard* codeClipboard_ = nullptr;
    QLabel* nearby_ = nullptr;
    QPushButton* clear_ = nullptr;
    QVBoxLayout* items_ = nullptr;
    QVBoxLayout* column_ = nullptr;
    QLabel* note_ = nullptr;
    QTimer* noteTimer_ = nullptr;
    // The notification whose reply field is open (peer id and notification id), and what is typed in it.
    QString replying_;
    QString draft_;
    QTimer* iphoneLook_ = nullptr;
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
