#pragma once

#include "Page.hpp"
#include "PhoneSync.hpp"

#include <QByteArray>
#include <QDateTime>
#include <QJsonObject>
#include <QMap>
#include <QSet>
#include <QString>

#include <vector>

class QFrame;
class QLabel;
class QLineEdit;
class QPlainTextEdit;
class QPushButton;
class QTimer;
class QVBoxLayout;

namespace nexus {

class CallWindowHost;
class NotificationsPage;
class PhoneHeadset;
class PhoneHeadsetPanel;
class Session;
class Switch;
struct Device;

// Calls & Messages: calls, call log, SMS conversations and sending SMS through a trusted
// phone. The phone stays the source of truth; this PC can also open a draft on the phone.
class CallsPage : public Page {
    Q_OBJECT

public:
    CallsPage(Session* session, NotificationsPage* notifications, QWidget* parent = nullptr);
    ~CallsPage() override;

    QString title() const override { return "Calls & Messages"; }
    QString section() const override { return "phone"; }
    QString tab() const override { return "calls"; }
    Glyph glyph() const override { return Glyph::Phone; }
    Pick pick() const override { return Pick::Phones; }
    void select(const QString& id) override { selected_ = id; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

    // Asks the chosen phone to call. False when no phone is there or the number has no digit.
    bool dial(const QString& number, const QString& name);
    // A tel: or sms: link opened with Nexus. True when it was one.
    bool openLink(const QString& link);
    bool showCallWindow() const { return showWindow_; }

private:
    struct LiveView {
        QString peer;
        QJsonObject call;
    };

    PhoneSync& syncFor(const QString& peerId);
    void saveSync(const QString& peerId);
    void setLabel(QLabel* label, const QString& text);
    void say(const QString& text);
    QString dataDir() const;
    QString phoneFile(const QString& peerId) const;
    bool phoneOnline(const QString& peerId) const;
    bool hasCapability(const QString& peerId, const char* name) const;
    void syncPermissions();
    void ensureRequests();

    void requestState(const QString& peerId);
    void loadHistory(const QString& peerId, bool more);
    void loadThreads(const QString& peerId, bool more);
    void loadThread(const QString& peerId, const QString& threadId, bool more);

    void composeOpenPhone();
    void sendDirect(const QString& address, const QString& threadId, bool fromCompose);
    void sendThreadMessage();
    void updateButtons();

    void receive(const QString& peerId, const QString& feature, const QString& json);
    void receiveCalls(const QString& peerId, const QJsonObject& message);
    void receiveMessages(const QString& peerId, const QJsonObject& message);
    void receiveReply(const QString& peerId, const QString& feature, const QJsonObject& message);
    void iphoneCall(const QString& peerId, quint32 uid, bool call, bool missed,
                    const QString& heading, const QString& app, const QString& positive, const QString& negative,
                    qint64 timeMs);
    void iphoneCallGone(const QString& peerId, quint32 uid);
    void peerGone(const QString& peerId);
    void peerAppeared(const QString& peerId);
    void timeoutRequests();

    LiveView currentLive() const;
    void headsetChanged();
    void callUpdated(const QString& peerId, const QJsonObject& before, const QJsonObject& after);
    void showCallWindow(const QString& peerId, const QJsonObject& call);
    void closeCallWindow();
    void closeRingNotify();
    void showRingNotification(const QString& peerId, const QJsonObject& call);
    void callWindowClosed();
    void performCallAction(const QString& callId, const QString& action, const QString& value);
    void performIphoneCall(const QString& peerId, quint32 uid, bool answer);
    bool sendCallCommand(const QString& peerId, const QJsonObject& call, const QString& action, const QString& value);
    void notifyIncomingSms(const QString& peerId, const QString& threadId, const QJsonObject& item);
    QString phoneErrorText(const QString& reason) const;
    QString resolveCallerName(const QString& number) const;

    void renderLive();
    void renderHistory();
    void renderRecent();
    void renderMessages();
    void renderThreads();
    void renderConversation();
    void renderCompose();
    void updateLiveClock();
    void clearThreadOpen();

    Session* session_;
    NotificationsPage* notifications_;
    QWidget* detail_ = nullptr;
    QWidget* emptyNote_ = nullptr;
    QWidget* content_ = nullptr;
    QVBoxLayout* column_ = nullptr;
    PhoneHeadset* headset_ = nullptr;
    PhoneHeadsetPanel* headsetPanel_ = nullptr;

    QLabel* status_ = nullptr;
    QWidget* liveHost_ = nullptr;
    QVBoxLayout* live_ = nullptr;
    QLabel* liveTimerLabel_ = nullptr;
    QString liveShownPeer_;
    QJsonObject liveShownCall_;
    QString liveKey_;
    bool liveKeypadOpen_ = false;
    bool liveMuted_ = false;

    QWidget* callForm_ = nullptr;
    QLabel* callOffNote_ = nullptr;
    QFrame* callCard_ = nullptr;
    QFrame* messageCard_ = nullptr;
    QLineEdit* number_ = nullptr;
    QPushButton* call_ = nullptr;
    QLabel* dialNote_ = nullptr;

    QWidget* historySection_ = nullptr;
    QWidget* historyHost_ = nullptr;
    QVBoxLayout* historyRows_ = nullptr;
    QLabel* historyStatus_ = nullptr;
    QPushButton* loadMoreHistory_ = nullptr;
    QPushButton* refreshHistory_ = nullptr;
    QPushButton* historyCollapse_ = nullptr;
    bool historyCollapsed_ = true;

    QWidget* recentSection_ = nullptr;
    QVBoxLayout* recent_ = nullptr;
    QPushButton* clearCalls_ = nullptr;

    QLabel* messageOffNote_ = nullptr;
    QWidget* messageBody_ = nullptr;
    QLabel* messagesLimitNote_ = nullptr;
    QPushButton* messagesCollapse_ = nullptr;
    bool messagesCollapsed_ = true;

    QWidget* threadsPanel_ = nullptr;
    QVBoxLayout* threads_ = nullptr;
    QLabel* threadsStatus_ = nullptr;
    QPushButton* loadMoreThreads_ = nullptr;
    QPushButton* refreshThreads_ = nullptr;
    QPushButton* newMessage_ = nullptr;

    QWidget* threadPanel_ = nullptr;
    QLabel* threadTitle_ = nullptr;
    QLabel* threadAddress_ = nullptr;
    QVBoxLayout* bubbles_ = nullptr;
    QLabel* threadStatus_ = nullptr;
    QPushButton* loadOlder_ = nullptr;
    QPushButton* backThreads_ = nullptr;
    QLineEdit* threadInput_ = nullptr;
    QPushButton* threadSend_ = nullptr;

    QWidget* composePanel_ = nullptr;
    QLabel* composeNote_ = nullptr;
    QLineEdit* to_ = nullptr;
    QPlainTextEdit* body_ = nullptr;
    QPushButton* send_ = nullptr;
    QPushButton* openPhone_ = nullptr;
    QPushButton* cancelCompose_ = nullptr;
    QLabel* composeStatus_ = nullptr;

    bool showWindow_ = true;
    CallWindowHost* callWindow_ = nullptr;
    QString windowPeer_;
    QString windowCallId_;
    QString headsetState_ = "idle";
    qint64 headsetSince_ = 0;
    quint32 ringNotification_ = 0;
    QString ringNotificationKey_;

    QMap<QString, PhoneSync> syncs_;
    QString selected_;
    QString shownPeer_;
    bool threadOpen_ = false;
    bool composeOpen_ = false;
    QString openThreadPeer_;
    QString openThreadId_;
    QString openThreadAddress_;
    QString openThreadName_;
    QSet<QString> stateRequested_;
    QSet<QString> historyLoaded_;
    QSet<QString> threadsLoaded_;
    QByteArray lastRenderKey_;
    bool rendered_ = false;
    QTimer* clock_ = nullptr;
};

}
