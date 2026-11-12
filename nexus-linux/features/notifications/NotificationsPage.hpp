#pragma once

#include "NotificationList.hpp"
#include "Page.hpp"

#include "Ancs.hpp"

#include <QHash>
#include <QString>

class QComboBox;
class QLabel;
class QPushButton;
class QVBoxLayout;

namespace nexus {

class AncsClient;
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

private:
    void receive(const QString& peerId, const QString& json);
    void fill();
    void popup(const QString& key, const PhoneNotification& item);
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
