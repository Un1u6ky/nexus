#include "CallsPage.hpp"

#include "Ancs.hpp"
#include "CallRules.hpp"
#include "CallWindowHost.hpp"
#include "DesktopNotify.hpp"
#include "FeatureWire.hpp"
#include "HeadsetRules.hpp"
#include "L.hpp"
#include "MessageDraft.hpp"
#include "NotificationsPage.hpp"
#include "PhoneHeadset.hpp"
#include "PhoneHeadsetPanel.hpp"
#include "PhoneNumber.hpp"
#include "PhoneRows.hpp"
#include "Session.hpp"
#include "SmsRules.hpp"
#include "ui/Ui.hpp"

#include <QDateTime>
#include <QFile>
#include <QFrame>
#include <QGridLayout>
#include <QHBoxLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QLocale>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QScrollArea>
#include <QStringList>
#include <QTimer>
#include <QVBoxLayout>

#include <algorithm>
#include <optional>

namespace nexus {
namespace {

qint64 nowMs() {
    return QDateTime::currentMSecsSinceEpoch();
}

QString clockText(qint64 seconds) {
    const qint64 hours = seconds / 3600;
    const qint64 minutes = (seconds % 3600) / 60;
    const qint64 rest = seconds % 60;
    if (hours > 0) {
        return QString("%1:%2:%3").arg(hours).arg(minutes, 2, 10, QChar('0')).arg(rest, 2, 10, QChar('0'));
    }
    return QString("%1:%2").arg(minutes).arg(rest, 2, 10, QChar('0'));
}

QString stateText(const QString& state, const QString& direction) {
    if (state == "ringing") return L::t(direction == "outgoing" ? "Ringing" : "Incoming call");
    if (state == "dialing") return L::t("Dialing…");
    if (state == "active") return L::t("In call");
    if (state == "held") return L::t("On hold");
    return {};
}

QString callerText(const QJsonObject& call) {
    const QString name = call.value("name").toString();
    if (!name.isEmpty()) return name;
    const QString number = call.value("number").toString();
    if (!number.isEmpty()) return number;
    return L::t("Unknown caller");
}

std::vector<std::string> actionsOf(const QJsonObject& call) {
    std::vector<std::string> actions;
    for (const auto& value : call.value("actions").toArray()) {
        actions.push_back(value.toString().toStdString());
    }
    return actions;
}

bool actionAvailable(const QJsonObject& call, const char* action) {
    return callActionAvailable(call.value("state").toString().toStdString(), actionsOf(call), action);
}

QString reasonText(const QString& reason) {
    if (reason.isEmpty()) return L::t("The phone could not complete the request.");
    if (reason == "permission") return L::t("Grant permission on the phone.");
    if (reason == "disabled") return L::t("Sharing is off on the phone.");
    if (reason == "unavailable") return L::t("This action is unavailable on the phone.");
    if (reason == "timeout") return L::t("The phone did not respond.");
    return L::t(reason);
}

QString smsStateText(const QString& state, const QString& error) {
    if (state == "sending") return L::t("Sending…");
    if (state == "sent") return L::t("Sent");
    if (state == "delivered") return L::t("Delivered");
    if (state == "failed") {
        const QString text = L::t("Not delivered");
        return error.isEmpty() ? text : text + " · " + reasonText(error);
    }
    if (state == "timeout") return L::t("The phone did not respond.");
    return {};
}

QString callCaption(const QJsonObject& call, const QString& phoneName) {
    QStringList parts;
    if (!call.value("name").toString().isEmpty() && !call.value("number").toString().isEmpty()) {
        parts << call.value("number").toString();
    }
    if (!call.value("app").toString().isEmpty()) parts << call.value("app").toString();
    if (!phoneName.isEmpty()) parts << phoneName;
    const QString state = stateText(call.value("state").toString(), call.value("direction").toString());
    if (!state.isEmpty()) parts.prepend(state);
    return parts.join(" · ");
}

QString timeText(double ms) {
    if (ms <= 0) return {};
    return QLocale().toString(QDateTime::fromMSecsSinceEpoch(static_cast<qint64>(ms)), QLocale::ShortFormat);
}

QString historyCaption(const QJsonObject& entry) {
    QStringList parts;
    if (entry.value("missed").toBool()) parts << L::t("Missed");
    else if (entry.value("direction").toString() == "outgoing") parts << L::t("Outgoing");
    else parts << L::t("Incoming");
    const qint64 duration = static_cast<qint64>(entry.value("duration").toDouble());
    if (duration > 0) parts << clockText(duration);
    const QString when = timeText(entry.value("time").toDouble());
    if (!when.isEmpty()) parts << when;
    const QString sim = entry.value("sim").toString();
    if (!sim.isEmpty()) parts << sim;
    return parts.join(" · ");
}

QString displayNumberOrName(const QJsonObject& entry) {
    const QString name = entry.value("name").toString();
    const QString number = entry.value("number").toString();
    if (!name.isEmpty() && !number.isEmpty()) return name + " · " + number;
    if (!name.isEmpty()) return name;
    if (!number.isEmpty()) return number;
    return L::t("Unknown caller");
}

QByteArray stateSignature(const QString& selected, const QMap<QString, PhoneSync>& syncs,
                          const QJsonObject& live, const QString& livePeer, bool threadOpen, bool composeOpen,
                          const QString& openPeer, const QString& openThread, const QString& openAddress) {
    QJsonObject state;
    state["selected"] = selected;
    state["livePeer"] = livePeer;
    state["live"] = live;
    state["threadOpen"] = threadOpen;
    state["composeOpen"] = composeOpen;
    state["openPeer"] = openPeer;
    state["openThread"] = openThread;
    state["openAddress"] = openAddress;
    QJsonObject phones;
    for (auto it = syncs.cbegin(); it != syncs.cend(); ++it) {
        QJsonObject row;
        row["call"] = it->call;
        row["history"] = it->history;
        row["recent"] = it->recent;
        row["threads"] = it->threads;
        row["messages"] = it->messages;
        row["outbox"] = it->outbox;
        row["historyCursor"] = it->historyCursor;
        row["threadsCursor"] = it->threadsCursor;
        row["before"] = it->before;
        row["thread"] = it->thread;
        phones[it.key()] = row;
    }
    state["phones"] = phones;
    return QJsonDocument(state).toJson(QJsonDocument::Compact);
}

}

CallsPage::CallsPage(Session* session, NotificationsPage* notifications, QWidget* parent)
    : Page(parent), session_(session), notifications_(notifications) {
    // Settings are under the data folder that is known before the core starts.
    {
        QFile saved(Session::dataDirectory() + "/call-window.txt");
        if (saved.open(QIODevice::ReadOnly)) {
            showWindow_ = QString::fromUtf8(saved.readAll()).trimmed() != "off";
        }
    }

    QScrollArea* scroll = nullptr;
    column_ = scrollColumn(scroll, parent);
    content_ = scroll;
    detail_ = scroll;

    auto* emptyCard = new QFrame(content_);
    emptyCard->setObjectName("card");
    auto* emptyColumn = new QVBoxLayout(emptyCard);
    emptyColumn->setContentsMargins(16, 14, 16, 14);
    emptyColumn->addWidget(label("No trusted phone is nearby.", emptyCard));
    emptyColumn->addWidget(noteLabel("Confirm the phone in Devices, open Nexus on the phone, and turn on Calls and Messages in Settings › Share from this phone.", emptyCard));
    emptyNote_ = emptyCard;
    emptyNote_->hide();
    column_->addWidget(emptyNote_);

    column_->addWidget(noteLabel("Calls and messages go through your phone. To talk through this computer, connect the phone as a phone headset below."));
    status_ = noteLabel("");
    status_->hide();
    column_->addWidget(status_);

    liveHost_ = new QWidget(content_);
    live_ = new QVBoxLayout(liveHost_);
    live_->setContentsMargins(0, 0, 0, 0);
    live_->setSpacing(8);
    liveHost_->hide();
    column_->addWidget(liveHost_);

    // Calls: dial, call log, and the recent local numbers.
    QFrame* callCard = nullptr;
    callCard_ = nullptr;
    auto* callColumn = cardColumn(callCard, content_);
    callCard_ = callCard;
    auto* callTitle = sectionTitle("Calls", callCard);
    callTitle->setContentsMargins(0, 0, 0, 0);
    callColumn->addWidget(callTitle);
    callOffNote_ = noteLabel("", callCard);
    callOffNote_->hide();
    callColumn->addWidget(callOffNote_);
    callForm_ = new QWidget(callCard);
    auto* formColumn = new QVBoxLayout(callForm_);
    formColumn->setContentsMargins(0, 0, 0, 0);
    formColumn->setSpacing(8);
    dialNote_ = noteLabel("The call starts once you tap Call on the phone.", callForm_);
    formColumn->addWidget(dialNote_);
    auto* callRow = new QHBoxLayout;
    callRow->setContentsMargins(0, 0, 0, 0);
    number_ = new QLineEdit(callForm_);
    number_->setPlaceholderText(L::t("Phone number"));
    call_ = accentButton("Call", callForm_);
    callRow->addWidget(number_, 1);
    callRow->addWidget(call_);
    formColumn->addLayout(callRow);
    callColumn->addWidget(callForm_);
    column_->addWidget(callCard);

    historySection_ = new QWidget(content_);
    auto* historyColumn = new QVBoxLayout(historySection_);
    historyColumn->setContentsMargins(0, 0, 0, 0);
    historyColumn->setSpacing(8);
    auto* historyHeader = new QHBoxLayout;
    historyHeader->setContentsMargins(0, 0, 0, 0);
    historyHeader->addWidget(sectionTitle("Call history", historySection_));
    historyHeader->addStretch();
    historyCollapse_ = button("Expand", historySection_);
    refreshHistory_ = button("Refresh", historySection_);
    loadMoreHistory_ = button("Load more", historySection_);
    historyHeader->addWidget(historyCollapse_);
    historyHeader->addWidget(refreshHistory_);
    historyHeader->addWidget(loadMoreHistory_);
    historyColumn->addLayout(historyHeader);
    historyStatus_ = noteLabel("", historySection_);
    historyStatus_->hide();
    historyColumn->addWidget(historyStatus_);
    historyHost_ = new QWidget(historySection_);
    historyRows_ = new QVBoxLayout(historyHost_);
    historyRows_->setContentsMargins(0, 0, 0, 0);
    historyRows_->setSpacing(8);
    historyHost_->hide();
    historyColumn->addWidget(historyHost_);
    historySection_->hide();
    column_->addWidget(historySection_);

    recentSection_ = new QWidget(content_);
    auto* recentColumn = new QVBoxLayout(recentSection_);
    recentColumn->setContentsMargins(0, 0, 0, 0);
    recentColumn->setSpacing(8);
    auto* recentHeader = new QHBoxLayout;
    recentHeader->setContentsMargins(0, 0, 0, 0);
    recentHeader->addWidget(sectionTitle("Recent calls", recentSection_));
    recentHeader->addStretch();
    clearCalls_ = button("Clear local history", recentSection_);
    recentHeader->addWidget(clearCalls_);
    recentColumn->addLayout(recentHeader);
    auto* recentHost = new QWidget(recentSection_);
    recent_ = new QVBoxLayout(recentHost);
    recent_->setContentsMargins(0, 0, 0, 0);
    recent_->setSpacing(8);
    recentColumn->addWidget(recentHost);
    column_->addWidget(recentSection_);

    // Messages: SMS threads and direct sending for Android, or the old open-on-phone draft.
    QFrame* messageCard = nullptr;
    auto* messageColumn = cardColumn(messageCard, content_);
    messageCard_ = messageCard;
    auto* messageHeader = new QHBoxLayout;
    messageHeader->setContentsMargins(0, 0, 0, 0);
    auto* messageTitle = sectionTitle("Messages", messageCard);
    messageTitle->setContentsMargins(0, 0, 0, 0);
    messageHeader->addWidget(messageTitle);
    messageHeader->addStretch();
    messagesCollapse_ = button("Expand", messageCard);
    messageHeader->addWidget(messagesCollapse_);
    messageColumn->addLayout(messageHeader);
    messageOffNote_ = noteLabel("", messageCard);
    messageOffNote_->hide();
    messageColumn->addWidget(messageOffNote_);
    messageBody_ = new QWidget(messageCard);
    messageBody_->hide();
    auto* messageBodyColumn = new QVBoxLayout(messageBody_);
    messageBodyColumn->setContentsMargins(0, 0, 0, 0);
    messageBodyColumn->setSpacing(8);
    messagesLimitNote_ = noteLabel("Nexus is not the SMS app of the phone. Messages sent here go through the phone, so they may not appear in its messaging app. Read status and deletion on the phone stay unchanged.", messageBody_);
    messagesLimitNote_->hide();
    messageBodyColumn->addWidget(messagesLimitNote_);

    threadsPanel_ = new QWidget(messageBody_);
    auto* threadsColumn = new QVBoxLayout(threadsPanel_);
    threadsColumn->setContentsMargins(0, 0, 0, 0);
    threadsColumn->setSpacing(8);
    auto* threadsHeader = new QHBoxLayout;
    threadsHeader->setContentsMargins(0, 0, 0, 0);
    threadsHeader->addWidget(label("Conversations", threadsPanel_));
    threadsHeader->addStretch();
    refreshThreads_ = button("Refresh", threadsPanel_);
    newMessage_ = button("New message", threadsPanel_);
    threadsHeader->addWidget(refreshThreads_);
    threadsHeader->addWidget(newMessage_);
    threadsColumn->addLayout(threadsHeader);
    auto* threadsHost = new QWidget(threadsPanel_);
    threads_ = new QVBoxLayout(threadsHost);
    threads_->setContentsMargins(0, 0, 0, 0);
    threads_->setSpacing(8);
    threadsColumn->addWidget(threadsHost);
    loadMoreThreads_ = button("Load more", threadsPanel_);
    loadMoreThreads_->hide();
    threadsColumn->addWidget(loadMoreThreads_, 0, Qt::AlignLeft);
    threadsStatus_ = noteLabel("", threadsPanel_);
    threadsStatus_->hide();
    threadsColumn->addWidget(threadsStatus_);
    messageBodyColumn->addWidget(threadsPanel_);

    threadPanel_ = new QWidget(messageBody_);
    auto* threadColumn = new QVBoxLayout(threadPanel_);
    threadColumn->setContentsMargins(0, 0, 0, 0);
    threadColumn->setSpacing(8);
    auto* threadHeader = new QHBoxLayout;
    threadHeader->setContentsMargins(0, 0, 0, 0);
    backThreads_ = button("Back", threadPanel_);
    threadHeader->addWidget(backThreads_, 0, Qt::AlignTop);
    auto* threadNames = new QVBoxLayout;
    threadNames->setSpacing(0);
    threadTitle_ = label("", threadPanel_);
    QFont titleFont = threadTitle_->font();
    titleFont.setWeight(QFont::DemiBold);
    threadTitle_->setFont(titleFont);
    threadAddress_ = noteLabel("", threadPanel_);
    threadNames->addWidget(threadTitle_);
    threadNames->addWidget(threadAddress_);
    threadHeader->addLayout(threadNames, 1);
    threadColumn->addLayout(threadHeader);
    auto* bubblesHost = new QWidget(threadPanel_);
    bubbles_ = new QVBoxLayout(bubblesHost);
    bubbles_->setContentsMargins(0, 0, 0, 0);
    bubbles_->setSpacing(6);
    threadColumn->addWidget(bubblesHost);
    loadOlder_ = button("Load older", threadPanel_);
    loadOlder_->hide();
    threadColumn->addWidget(loadOlder_, 0, Qt::AlignLeft);
    threadStatus_ = noteLabel("", threadPanel_);
    threadStatus_->hide();
    threadColumn->addWidget(threadStatus_);
    auto* inputRow = new QHBoxLayout;
    inputRow->setContentsMargins(0, 0, 0, 0);
    threadInput_ = new QLineEdit(threadPanel_);
    threadInput_->setPlaceholderText(L::t("Message"));
    threadSend_ = accentButton("Send", threadPanel_);
    inputRow->addWidget(threadInput_, 1);
    inputRow->addWidget(threadSend_);
    threadColumn->addLayout(inputRow);
    threadPanel_->hide();
    messageBodyColumn->addWidget(threadPanel_);

    composePanel_ = new QWidget(messageBody_);
    auto* composeColumn = new QVBoxLayout(composePanel_);
    composeColumn->setContentsMargins(0, 0, 0, 0);
    composeColumn->setSpacing(8);
    composeNote_ = noteLabel("The message opens on the phone. Tap Send there.", composePanel_);
    composeColumn->addWidget(composeNote_);
    to_ = new QLineEdit(composePanel_);
    to_->setPlaceholderText(L::t("To: numbers or email addresses, separated by commas"));
    composeColumn->addWidget(to_);
    body_ = new QPlainTextEdit(composePanel_);
    body_->setPlaceholderText(L::t("Message"));
    body_->setFixedHeight(96);
    body_->setTabChangesFocus(true);
    composeColumn->addWidget(body_);
    auto* composeButtons = new QHBoxLayout;
    composeButtons->setContentsMargins(0, 0, 0, 0);
    send_ = accentButton("Send", composePanel_);
    openPhone_ = button("Open on the phone", composePanel_);
    cancelCompose_ = button("Cancel", composePanel_);
    composeButtons->addWidget(send_);
    composeButtons->addWidget(openPhone_);
    composeButtons->addWidget(cancelCompose_);
    composeButtons->addStretch();
    composeColumn->addLayout(composeButtons);
    composeStatus_ = noteLabel("", composePanel_);
    composeStatus_->hide();
    composeColumn->addWidget(composeStatus_);
    messageBodyColumn->addWidget(composePanel_);
    messageColumn->addWidget(messageBody_);
    column_->addWidget(messageCard);

    headset_ = new PhoneHeadset(Session::dataDirectory(), this);
    connect(headset_, &PhoneHeadset::changed, this, &CallsPage::headsetChanged);
    headsetPanel_ = new PhoneHeadsetPanel(headset_, showWindow_, content_);
    headsetPanel_->callerLabel = [this](const QString& caller, const QString& number) {
        HeadsetCall view = headsetCallView(headset_->call().toStdString(), caller.toStdString(), number.toStdString());
        if (view.name.empty() && !view.number.empty()) {
            const QString resolved = resolveCallerName(QString::fromStdString(view.number));
            if (!resolved.isEmpty()) view.name = resolved.toStdString();
        }
        if (!view.name.empty()) return QString::fromStdString(view.name);
        return QString::fromStdString(view.number);
    };
    headsetPanel_->onShowWindowChanged = [this](bool on) {
        showWindow_ = on;
        QFile file(Session::dataDirectory() + "/call-window.txt");
        if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            file.write(on ? "on" : "off");
        }
        if (!on) {
            if (!windowPeer_.isEmpty() && callWindow_ != nullptr) {
                auto live = syncs_.find(windowPeer_);
                if (live != syncs_.end() && live->call.value("callId").toString() == windowCallId_
                    && live->call.value("state").toString() == "ringing") {
                    showRingNotification(windowPeer_, live->call);
                }
            }
            closeCallWindow();
        }
    };
    column_->addWidget(headsetPanel_);
    QTimer::singleShot(0, headset_, [this] { headset_->startIfEnabled(); });
    column_->addStretch();

    connect(number_, &QLineEdit::textChanged, this, &CallsPage::updateButtons);
    connect(number_, &QLineEdit::returnPressed, this, [this] { dial(number_->text(), {}); });
    connect(call_, &QPushButton::clicked, this, [this] { dial(number_->text(), {}); });
    connect(to_, &QLineEdit::textChanged, this, &CallsPage::updateButtons);
    connect(body_, &QPlainTextEdit::textChanged, this, &CallsPage::updateButtons);
    connect(threadInput_, &QLineEdit::textChanged, this, &CallsPage::updateButtons);
    connect(threadInput_, &QLineEdit::returnPressed, this, &CallsPage::sendThreadMessage);
    connect(threadSend_, &QPushButton::clicked, this, &CallsPage::sendThreadMessage);

    connect(clearCalls_, &QPushButton::clicked, this, [this] {
        PhoneSync& sync = syncFor(selected_);
        if (sync.clearCallsCopy()) saveSync(selected_);
        setLabel(historyStatus_, QString());
        render();
    });
    connect(refreshHistory_, &QPushButton::clicked, this, [this] {
        historyLoaded_.insert(selected_);
        loadHistory(selected_, false);
        render();
    });
    connect(loadMoreHistory_, &QPushButton::clicked, this, [this] { loadHistory(selected_, true); });
    connect(historyCollapse_, &QPushButton::clicked, this, [this] {
        historyCollapsed_ = !historyCollapsed_;
        historyCollapse_->setText(L::t(historyCollapsed_ ? "Expand" : "Collapse"));
        historyHost_->setVisible(!historyCollapsed_);
        if (historyCollapsed_) {
            historyStatus_->hide();
            loadMoreHistory_->hide();
        } else {
            historyStatus_->setVisible(!historyStatus_->text().isEmpty());
            renderHistory();
        }
    });
    connect(messagesCollapse_, &QPushButton::clicked, this, [this] {
        messagesCollapsed_ = !messagesCollapsed_;
        messagesCollapse_->setText(L::t(messagesCollapsed_ ? "Expand" : "Collapse"));
        if (messagesCollapsed_) {
            messageBody_->hide();
            messageOffNote_->hide();
        } else {
            renderMessages();
        }
    });
    connect(refreshThreads_, &QPushButton::clicked, this, [this] {
        threadsLoaded_.insert(selected_);
        loadThreads(selected_, false);
        if (threadOpen_ && openThreadPeer_ == selected_ && !openThreadId_.isEmpty()) {
            loadThread(selected_, openThreadId_, false);
        }
    });
    connect(loadMoreThreads_, &QPushButton::clicked, this, [this] { loadThreads(selected_, true); });
    connect(newMessage_, &QPushButton::clicked, this, [this] {
        composeOpen_ = true;
        threadOpen_ = false;
        clearThreadOpen();
        setLabel(composeStatus_, QString());
        render();
    });
    connect(cancelCompose_, &QPushButton::clicked, this, [this] {
        composeOpen_ = false;
        setLabel(composeStatus_, QString());
        render();
    });
    connect(openPhone_, &QPushButton::clicked, this, &CallsPage::composeOpenPhone);
    connect(send_, &QPushButton::clicked, this, [this] {
        const auto recipients = messageRecipients(to_->text().toStdString());
        const QString trimmed = to_->text().trimmed();
        const bool one = recipients.size() == 1 && recipients[0] == trimmed.toStdString()
            && smsAddressAllowed(recipients[0]);
        if (!one) {
            setLabel(composeStatus_, L::t("Enter one phone number."));
            return;
        }
        const QString address = QString::fromStdString(recipients[0]);
        PhoneSync& sync = syncFor(selected_);
        QString threadId;
        for (const auto& value : sync.threads) {
            const auto row = value.toObject();
            if (row["address"].toString() == address) {
                threadId = row["threadId"].toString();
                break;
            }
        }
        sendDirect(address, threadId, true);
    });
    connect(backThreads_, &QPushButton::clicked, this, [this] {
        threadOpen_ = false;
        clearThreadOpen();
        render();
    });
    connect(loadOlder_, &QPushButton::clicked, this, [this] {
        if (!openThreadPeer_.isEmpty() && !openThreadId_.isEmpty()) {
            loadThread(openThreadPeer_, openThreadId_, true);
        }
    });

    connect(session_, &Session::featureArrived, this, &CallsPage::receive);
    connect(session_, &Session::deviceDisconnected, this, &CallsPage::peerGone);
    connect(session_, &Session::deviceAppeared, this, &CallsPage::peerAppeared);
    if (notifications_ != nullptr) {
        connect(notifications_, &NotificationsPage::iphoneCall, this, [this](const QString& peer, const IphoneNotification& call) {
            const qint64 ms = call.time > 0 && call.time < 100000000000ULL ? static_cast<qint64>(call.time) * 1000 : nowMs();
            iphoneCall(peer, call.uid, call.call, call.missed, QString::fromStdString(call.heading()),
                QString::fromStdString(call.app), QString::fromStdString(call.positive),
                QString::fromStdString(call.negative), ms);
        });
        connect(notifications_, &NotificationsPage::iphoneCallGone, this, [this](quint32 uid) {
            iphoneCallGone(notifications_ != nullptr ? notifications_->iphoneDeviceId() : QString(), uid);
        });
    }

    callWindow_ = new CallWindowHost(content_);
    connect(callWindow_, &CallWindowHost::action, this, &CallsPage::performCallAction);
    connect(callWindow_, &CallWindowHost::closed, this, &CallsPage::callWindowClosed);
    clock_ = new QTimer(this);
    connect(clock_, &QTimer::timeout, this, [this] {
        updateLiveClock();
        timeoutRequests();
    });
    clock_->start(1000);
}

CallsPage::~CallsPage() {
    closeRingNotify();
    delete callWindow_;
    callWindow_ = nullptr;
}

void CallsPage::setLabel(QLabel* label, const QString& text) {
    if (label == nullptr) return;
    label->setText(text);
    label->setVisible(!text.isEmpty());
}

void CallsPage::say(const QString& text) {
    if (status_ == nullptr) return;
    status_->setText(text);
    status_->setVisible(!text.isEmpty());
}

QString CallsPage::dataDir() const {
    return session_->dataDir().isEmpty() ? Session::dataDirectory() : session_->dataDir();
}

QString CallsPage::phoneFile(const QString& peerId) const {
    return Session::phoneDataFile(dataDir(), peerId);
}

PhoneSync& CallsPage::syncFor(const QString& peerId) {
    auto found = syncs_.find(peerId);
    if (found == syncs_.end()) {
        PhoneSync loaded;
        loaded.load(phoneFile(peerId));
        found = syncs_.insert(peerId, loaded);
    }
    return found.value();
}

void CallsPage::saveSync(const QString& peerId) {
    auto found = syncs_.find(peerId);
    if (found == syncs_.end()) return;
    found->save(phoneFile(peerId));
}

bool CallsPage::phoneOnline(const QString& peerId) const {
    const Device* device = session_->device(peerId);
    return device != nullptr && device->online && device->trust == 1;
}

bool CallsPage::hasCapability(const QString& peerId, const char* name) const {
    const Device* device = session_->device(peerId);
    if (device == nullptr || !device->online || device->trust != 1) return false;
    return std::find(device->capabilities.begin(), device->capabilities.end(), std::string(name)) != device->capabilities.end();
}

QString CallsPage::phoneErrorText(const QString& reason) const {
    return reasonText(reason);
}

void CallsPage::shown() {
    render();
}

void CallsPage::syncPermissions() {
    for (auto it = syncs_.begin(); it != syncs_.end();) {
        const QString peer = it.key();
        const TrustedRecord* record = session_->trustedRecord(peer);
        if (record == nullptr || record->trust != 1) {
            QFile::remove(phoneFile(peer));
            if (windowPeer_ == peer) closeCallWindow();
            if (ringNotificationKey_.startsWith(peer + "\n")) closeRingNotify();
            if (openThreadPeer_ == peer) {
                threadOpen_ = false;
                clearThreadOpen();
            }
            if (selected_ == peer) composeOpen_ = false;
            it = syncs_.erase(it);
            continue;
        }
        bool changed = false;
        if (!session_->allows(DevicePermissions::Kind::Calls, peer)) {
            changed |= it->clear("calls", false);
            stateRequested_.remove(peer);
            historyLoaded_.remove(peer);
            if (windowPeer_ == peer) closeCallWindow();
            if (ringNotificationKey_.startsWith(peer + "\n")) closeRingNotify();
        }
        if (!session_->allows(DevicePermissions::Kind::Messages, peer)) {
            changed |= it->clear("messages", false);
            threadsLoaded_.remove(peer);
            if (openThreadPeer_ == peer) {
                threadOpen_ = false;
                clearThreadOpen();
            }
            if (selected_ == peer) composeOpen_ = false;
        }
        if (changed) saveSync(peer);
        ++it;
    }
    // Phones whose page was never opened keep their file until the permission changes.
    for (const auto& record : session_->trusted()) {
        if (record.trust != 1 || QString::fromStdString(record.id) == session_->localId()) continue;
        const QString peer = QString::fromStdString(record.id);
        if (syncs_.contains(peer)) continue;
        const bool callsOff = !session_->allows(DevicePermissions::Kind::Calls, peer);
        const bool messagesOff = !session_->allows(DevicePermissions::Kind::Messages, peer);
        if (!callsOff && !messagesOff) continue;
        if (!QFile::exists(phoneFile(peer))) continue;
        if (callsOff && messagesOff) {
            QFile::remove(phoneFile(peer));
            continue;
        }
        PhoneSync loaded;
        loaded.load(phoneFile(peer));
        bool changed = false;
        if (callsOff) changed |= loaded.clear("calls", false);
        if (messagesOff) changed |= loaded.clear("messages", false);
        if (changed) loaded.save(phoneFile(peer));
    }
    for (auto it = syncs_.begin(); it != syncs_.end(); ++it) {
        if (it->call.isEmpty()) continue;
        // An iPhone call arrives over ANCS and stays while the iPhone is not on the LAN.
        if (it->call.value("iphoneUid").isDouble()) continue;
        if (!phoneOnline(it.key())) {
            const QJsonObject before = it->call;
            it->call = {};
            callUpdated(it.key(), before, {});
            stateRequested_.remove(it.key());
        }
    }
}

void CallsPage::ensureRequests() {
    if (selected_.isEmpty() || !phoneOnline(selected_)) return;
    if (hasCapability(selected_, "calls") && session_->allows(DevicePermissions::Kind::Calls, selected_)) {
        if (hasCapability(selected_, "calls-remote")) {
            if (!stateRequested_.contains(selected_)) {
                stateRequested_.insert(selected_);
                requestState(selected_);
            }
            if (!historyLoaded_.contains(selected_)) {
                historyLoaded_.insert(selected_);
                loadHistory(selected_, false);
            }
        }
    }
    if (hasCapability(selected_, "messages") && session_->allows(DevicePermissions::Kind::Messages, selected_)
        && hasCapability(selected_, "messages-sync")) {
        if (!threadsLoaded_.contains(selected_)) {
            threadsLoaded_.insert(selected_);
            loadThreads(selected_, false);
        }
    }
}

void CallsPage::requestState(const QString& peerId) {
    if (!hasCapability(peerId, "calls-remote") || !session_->allows(DevicePermissions::Kind::Calls, peerId)) return;
    session_->sendFeature(peerId, wire::encode(wire::body("calls", "state-request")));
}

void CallsPage::loadHistory(const QString& peerId, bool more) {
    if (!phoneOnline(peerId) || !hasCapability(peerId, "calls-remote")
        || !session_->allows(DevicePermissions::Kind::Calls, peerId)) return;
    PhoneSync& sync = syncFor(peerId);
    QJsonObject request = sync.page("history", more);
    const QString id = wire::requestId();
    request.insert("requestId", id);
    sync.track(request, nowMs());
    if (!session_->sendFeature(peerId, wire::encode(request))) {
        sync.pending.remove(id);
        if (selected_ == peerId) setLabel(historyStatus_, L::t("Could not reach the phone."));
        return;
    }
    if (selected_ == peerId) setLabel(historyStatus_, QString());
}

void CallsPage::loadThreads(const QString& peerId, bool more) {
    if (!phoneOnline(peerId) || !hasCapability(peerId, "messages-sync")
        || !session_->allows(DevicePermissions::Kind::Messages, peerId)) return;
    PhoneSync& sync = syncFor(peerId);
    QJsonObject request = sync.page("threads", more);
    const QString id = wire::requestId();
    request.insert("requestId", id);
    sync.track(request, nowMs());
    if (!session_->sendFeature(peerId, wire::encode(request))) {
        sync.pending.remove(id);
        if (selected_ == peerId) setLabel(threadsStatus_, L::t("Could not reach the phone."));
        return;
    }
    if (selected_ == peerId) setLabel(threadsStatus_, QString());
}

void CallsPage::loadThread(const QString& peerId, const QString& threadId, bool more) {
    if (threadId.isEmpty() || !phoneOnline(peerId) || !hasCapability(peerId, "messages-sync")
        || !session_->allows(DevicePermissions::Kind::Messages, peerId)) return;
    PhoneSync& sync = syncFor(peerId);
    if (more && sync.before.isEmpty()) return;
    sync.thread = threadId;
    if (!more) sync.before.clear();
    QJsonObject request = sync.page("thread", more);
    const QString id = wire::requestId();
    request.insert("requestId", id);
    sync.track(request, nowMs());
    if (!session_->sendFeature(peerId, wire::encode(request))) {
        sync.pending.remove(id);
        if (selected_ == peerId && openThreadPeer_ == peerId) setLabel(threadStatus_, L::t("Could not reach the phone."));
        return;
    }
    if (selected_ == peerId && openThreadPeer_ == peerId) setLabel(threadStatus_, QString());
}

void CallsPage::clearThreadOpen() {
    openThreadPeer_.clear();
    openThreadId_.clear();
    openThreadAddress_.clear();
    openThreadName_.clear();
    if (threadInput_ != nullptr) threadInput_->clear();
    setLabel(threadStatus_, QString());
}

bool CallsPage::dial(const QString& number, const QString& name) {
    const auto clean = cleanPhoneNumber(number.toStdString());
    if (!clean) {
        say(L::t("That is not a phone number."));
        return false;
    }
    const Device* phone = session_->device(selected_);
    if (phone == nullptr || !phone->online || phone->trust != 1 || !hasCapability(selected_, "calls")) {
        say(L::t("No trusted phone with Calls is nearby. Confirm the phone in Devices and turn on Calls there."));
        return false;
    }
    if (!session_->allows(DevicePermissions::Kind::Calls, selected_)) {
        say(L::t("Calls are off for this phone. Turn on Calls in Devices."));
        return false;
    }
    const QString phoneName = QString::fromStdString(phone->name);
    const bool extended = hasCapability(selected_, "calls-remote");
    const QString id = wire::requestId();
    QJsonObject message = wire::body("calls", "dial");
    message.insert("number", QString::fromStdString(*clean));
    if (!name.isEmpty()) message.insert("name", wire::cut(name, 128));
    if (extended) message.insert("requestId", id);
    PhoneSync& sync = syncFor(selected_);
    if (extended) sync.track(message, nowMs());
    if (!session_->sendFeature(selected_, wire::encode(message))) {
        if (extended) sync.pending.remove(id);
        say(L::f("%@ did not take it. Open Nexus there and try again.", phoneName));
        return false;
    }
    QJsonObject recorded = message;
    recorded.insert("requestId", id);
    sync.record(recorded, nowMs());
    saveSync(selected_);
    number_->clear();
    if (extended) say(L::t("Waiting for the phone…"));
    else say(L::f("%@ shows the call. Tap Call on the phone.", phoneName));
    render();
    return true;
}

void CallsPage::composeOpenPhone() {
    const Device* phone = session_->device(selected_);
    if (phone == nullptr || !phone->online || phone->trust != 1 || !hasCapability(selected_, "messages")
        || !session_->allows(DevicePermissions::Kind::Messages, selected_)) {
        return;
    }
    const auto recipients = messageRecipients(to_->text().toStdString());
    const QString text = wire::cut(body_->toPlainText(), 4096);
    if (recipients.empty() && text.isEmpty()) return;
    QJsonArray people;
    for (const auto& recipient : recipients) {
        people.append(QString::fromStdString(recipient));
    }
    QJsonObject message = wire::body("messages", "compose");
    message.insert("recipients", people);
    message.insert("body", text);
    const bool extended = hasCapability(selected_, "messages-sync");
    const QString id = wire::requestId();
    if (extended) message.insert("requestId", id);
    QJsonObject recorded = message;
    recorded.insert("requestId", id);
    PhoneSync& sync = syncFor(selected_);
    if (extended) sync.track(message, nowMs());
    if (!session_->sendFeature(selected_, wire::encode(message))) {
        if (extended) sync.pending.remove(id);
        setLabel(composeStatus_, L::f("%@ did not take it. Open Nexus there and try again.", QString::fromStdString(phone->name)));
        return;
    }
    sync.record(recorded, nowMs());
    saveSync(selected_);
    body_->clear();
    if (extended) setLabel(composeStatus_, L::t("Waiting for the phone…"));
    else setLabel(composeStatus_, L::f("%@ opens the message. Tap Send on the phone.", QString::fromStdString(phone->name)));
    updateButtons();
}

void CallsPage::sendDirect(const QString& address, const QString& threadId, bool fromCompose) {
    const Device* phone = session_->device(selected_);
    if (phone == nullptr || !phone->online || phone->trust != 1 || !hasCapability(selected_, "messages-sync")
        || !session_->allows(DevicePermissions::Kind::Messages, selected_)) {
        return;
    }
    if (!smsAddressAllowed(address.toStdString())) {
        setLabel(fromCompose ? composeStatus_ : threadStatus_, L::t("SMS can be sent only to a phone number."));
        return;
    }
    const QString text = wire::cut(fromCompose ? body_->toPlainText() : threadInput_->text(), 4096);
    if (!smsBodyAllowed(text.toStdString())) {
        setLabel(fromCompose ? composeStatus_ : threadStatus_, L::t("Type a message."));
        return;
    }
    PhoneSync& sync = syncFor(selected_);
    QString existingThread;
    QString addressName;
    for (const auto& value : sync.threads) {
        const auto row = value.toObject();
        if ((!threadId.isEmpty() && row["threadId"].toString() == threadId)
            || row["address"].toString() == address) {
            existingThread = row["threadId"].toString();
            addressName = row["name"].toString();
            break;
        }
    }
    if (existingThread.isEmpty()) existingThread = threadId;
    const QString id = wire::requestId();
    QJsonObject message = wire::body("messages", "send");
    message.insert("requestId", id);
    if (!existingThread.isEmpty()) message.insert("threadId", existingThread);
    message.insert("recipients", QJsonArray{address});
    message.insert("body", text);
    sync.track(message, nowMs());
    if (!session_->sendFeature(selected_, wire::encode(message))) {
        sync.pending.remove(id);
        setLabel(fromCompose ? composeStatus_ : threadStatus_, L::f("%@ did not take it. Open Nexus there and try again.", QString::fromStdString(phone->name)));
        return;
    }
    sync.record(message, nowMs());
    saveSync(selected_);
    if (fromCompose) {
        body_->clear();
        composeOpen_ = false;
        setLabel(composeStatus_, QString());
    } else {
        threadInput_->clear();
    }
    openThreadPeer_ = selected_;
    openThreadId_ = existingThread;
    openThreadAddress_ = address;
    openThreadName_ = addressName;
    threadOpen_ = true;
    setLabel(threadStatus_, QString());
    updateButtons();
    render();
}

void CallsPage::sendThreadMessage() {
    if (!threadOpen_ || openThreadPeer_ != selected_ || openThreadAddress_.isEmpty()) return;
    sendDirect(openThreadAddress_, openThreadId_, false);
}

bool CallsPage::openLink(const QString& link) {
    if (link.startsWith("tel:", Qt::CaseInsensitive)) {
        if (const auto number = cleanPhoneNumber(link.toStdString())) {
            number_->setText(QString::fromStdString(*number));
            dial(QString::fromStdString(*number), {});
        }
        return true;
    }
    if (link.startsWith("sms:", Qt::CaseInsensitive)) {
        if (const auto draft = parseSmsLink(link.toStdString())) {
            QStringList people;
            for (const auto& recipient : draft->recipients) {
                people << QString::fromStdString(recipient);
            }
            to_->setText(people.join(", "));
            body_->setPlainText(QString::fromStdString(draft->body));
            if (hasCapability(selected_, "messages-sync")) {
                composeOpen_ = true;
                threadOpen_ = false;
                clearThreadOpen();
            }
            render();
        }
        return true;
    }
    return false;
}

void CallsPage::updateButtons() {
    const Device* phone = session_->device(selected_);
    const bool online = phone != nullptr && phone->online && phone->trust == 1;
    const bool callsOn = online && session_->allows(DevicePermissions::Kind::Calls, selected_) && hasCapability(selected_, "calls");
    if (call_ != nullptr) {
        call_->setEnabled(callsOn && !number_->text().trimmed().isEmpty());
    }
    const bool messagesOn = online && session_->allows(DevicePermissions::Kind::Messages, selected_)
        && hasCapability(selected_, "messages");
    const bool sync = messagesOn && hasCapability(selected_, "messages-sync");
    if (send_ != nullptr) {
        const auto recipients = messageRecipients(to_->text().toStdString());
        const QString trimmed = to_->text().trimmed();
        const bool one = recipients.size() == 1 && recipients[0] == trimmed.toStdString() && smsAddressAllowed(recipients[0]);
        send_->setEnabled(sync && one && !body_->toPlainText().trimmed().isEmpty());
    }
    if (openPhone_ != nullptr) {
        openPhone_->setEnabled(messagesOn && (!to_->text().trimmed().isEmpty() || !body_->toPlainText().trimmed().isEmpty()));
    }
    if (threadSend_ != nullptr) {
        const bool addressOk = !openThreadAddress_.isEmpty() && smsAddressAllowed(openThreadAddress_.toStdString());
        threadSend_->setEnabled(sync && addressOk && threadInput_ != nullptr && !threadInput_->text().trimmed().isEmpty());
    }
}

void CallsPage::receive(const QString& peerId, const QString& feature, const QString& json) {
    if (feature != "calls" && feature != "messages") return;
    const QJsonObject message = wire::parse(json);
    if (feature == "calls") receiveCalls(peerId, message);
    else receiveMessages(peerId, message);
}

void CallsPage::receiveCalls(const QString& peerId, const QJsonObject& message) {
    const QString kind = message.value("kind").toString();
    if (kind == "dial") {
        // Another computer asks this PC to call: Linux has no dialer for the phone's line.
        const QString requestId = message.value("requestId").toString();
        session_->sendFeature(peerId, wire::error("calls", requestId, L::t("This PC cannot place calls or send messages. Ask a phone.")));
        return;
    }
    if (!session_->allows(DevicePermissions::Kind::Calls, peerId)) return;
    if (kind == "state" || kind == "ringing" || kind == "ended") {
        PhoneSync& sync = syncFor(peerId);
        const QJsonObject before = sync.call;
        if (!sync.updateCall(message)) return;
        callUpdated(peerId, before, sync.call);
        render();
        return;
    }
    if (kind == "changed") {
        const QString scope = message.value("scope").toString();
        if (scope == "history") {
            historyLoaded_.insert(peerId);
            loadHistory(peerId, false);
            render();
        } else if (scope == "calls") {
            requestState(peerId);
        }
        return;
    }
    if (kind == "history" || kind == "result" || kind == "error") {
        receiveReply(peerId, "calls", message);
    }
}

void CallsPage::receiveMessages(const QString& peerId, const QJsonObject& message) {
    const QString kind = message.value("kind").toString();
    if (kind == "compose") {
        // Another computer asks this PC to write a message: a Linux PC is not a phone.
        const QString requestId = message.value("requestId").toString();
        session_->sendFeature(peerId, wire::error("messages", requestId, L::t("This PC cannot place calls or send messages. Ask a phone.")));
        return;
    }
    if (!session_->allows(DevicePermissions::Kind::Messages, peerId)) return;
    if (kind == "incoming") {
        PhoneSync& sync = syncFor(peerId);
        if (!sync.incoming(message)) return;
        saveSync(peerId);
        notifyIncomingSms(peerId, message.value("threadId").toString(), message.value("message").toObject());
        render();
        return;
    }
    if (kind == "changed") {
        if (message.value("scope").toString() == "threads") {
            threadsLoaded_.insert(peerId);
            loadThreads(peerId, false);
            if (openThreadPeer_ == peerId && !openThreadId_.isEmpty()) {
                loadThread(peerId, openThreadId_, false);
            }
            render();
        }
        return;
    }
    if (kind == "threads" || kind == "thread" || kind == "status" || kind == "result" || kind == "error") {
        receiveReply(peerId, "messages", message);
    }
}

void CallsPage::receiveReply(const QString& peerId, const QString& feature, const QJsonObject& message) {
    const QString kind = message.value("kind").toString();
    const QString id = message.value("requestId").toString();
    PhoneSync& sync = syncFor(peerId);
    const bool had = !id.isEmpty() && sync.pending.contains(id);
    const PhoneRequest request = had ? sync.pending.value(id) : PhoneRequest{};
    const bool accepted = sync.accept(message);
    if (feature == "calls") {
        if (!accepted) {
            if (kind == "error" && id.isEmpty()) say(phoneErrorText(message.value("reason").toString()));
            return;
        }
        if (kind == "history" && had && request.kind == "history-request") {
            saveSync(peerId);
            if (selected_ == peerId) setLabel(historyStatus_, QString());
            render();
        } else if (kind == "result" && had) {
            const bool ok = message.value("ok").toBool();
            const QString text = ok
                ? (request.kind == "dial" ? L::t("Opened on the phone.") : L::t("Command accepted."))
                : phoneErrorText(message.value("error").toString());
            say(text);
            if (windowPeer_ == peerId && callWindow_ != nullptr) callWindow_->setStatus(text);
            render();
        } else if (kind == "error" && had) {
            const QString text = phoneErrorText(message.value("reason").toString());
            if (request.kind == "history-request") setLabel(historyStatus_, text);
            else {
                say(text);
                if (windowPeer_ == peerId && callWindow_ != nullptr) callWindow_->setStatus(text);
            }
            render();
        }
        return;
    }
    if (!accepted) {
        if (kind == "error" && id.isEmpty() && selected_ == peerId) {
            const bool compose = composeOpen_ || !hasCapability(selected_, "messages-sync");
            setLabel(compose ? composeStatus_ : threadsStatus_, phoneErrorText(message.value("reason").toString()));
        }
        return;
    }
    if (kind == "threads" && had && request.kind == "threads-request") {
        saveSync(peerId);
        if (selected_ == peerId) setLabel(threadsStatus_, QString());
        render();
    } else if (kind == "thread" && had && request.kind == "thread-request") {
        saveSync(peerId);
        if (selected_ == peerId && openThreadPeer_ == peerId) setLabel(threadStatus_, QString());
        render();
    } else if (kind == "result" && had && request.kind == "compose") {
        const bool ok = message.value("ok").toBool();
        if (selected_ == peerId) setLabel(composeStatus_, ok ? L::t("Opened on the phone.") : phoneErrorText(message.value("error").toString()));
        render();
    } else if (kind == "error" && had) {
        const QString text = phoneErrorText(message.value("reason").toString());
        if (request.kind == "compose") {
            if (selected_ == peerId) setLabel(composeStatus_, text);
        } else if (request.kind == "threads-request") {
            if (selected_ == peerId) setLabel(threadsStatus_, text);
        } else if (request.kind == "thread-request") {
            if (selected_ == peerId && openThreadPeer_ == peerId) setLabel(threadStatus_, text);
        }
        saveSync(peerId);
        render();
    } else {
        // A status or the generic result of a send changes the outgoing SMS in the thread.
        saveSync(peerId);
        render();
    }
}

void CallsPage::iphoneCall(const QString& peerId, quint32 uid, bool call, bool missed,
                           const QString& heading, const QString& app, const QString& positive,
                           const QString& negative, qint64 timeMs) {
    if (peerId.isEmpty() || !session_->allows(DevicePermissions::Kind::Calls, peerId)) return;
    PhoneSync& sync = syncFor(peerId);
    if (missed && !call) {
        QJsonObject entry{{"requestId", QString("ancs-%1-%2").arg(uid).arg(static_cast<qlonglong>(timeMs))}, {"missed", true}, {"time", static_cast<double>(timeMs)}};
        const auto clean = cleanPhoneNumber(heading.toStdString());
        if (clean && QString::fromStdString(*clean) == heading.trimmed()) {
            entry["number"] = heading.trimmed();
        } else if (!heading.isEmpty()) {
            entry["name"] = heading;
        }
        sync.addRecent(entry);
        saveSync(peerId);
        render();
        return;
    }
    if (!call) return;
    const auto clean = cleanPhoneNumber(heading.toStdString());
    const bool isNumber = clean && QString::fromStdString(*clean) == heading.trimmed();
    QJsonObject next{{"callId", QString("ancs-%1").arg(uid)}, {"state", "ringing"}, {"direction", "incoming"},
        {"number", isNumber ? heading.trimmed() : QString()}, {"name", isNumber ? QString() : heading},
        {"app", app}, {"since", static_cast<double>(timeMs)}, {"iphoneUid", static_cast<double>(uid)}};
    QJsonArray actions;
    if (!positive.isEmpty()) actions.append("answer");
    if (!negative.isEmpty()) actions.append("decline");
    next["actions"] = actions;
    if (sync.call == next) return;
    const QJsonObject before = sync.call;
    sync.call = next;
    callUpdated(peerId, before, sync.call);
    render();
}

void CallsPage::iphoneCallGone(const QString& peerId, quint32 uid) {
    if (peerId.isEmpty()) return;
    for (auto it = syncs_.begin(); it != syncs_.end(); ++it) {
        if (it->call.isEmpty() || it->call.value("iphoneUid").toDouble(-1) != static_cast<double>(uid)) continue;
        if (!peerId.isEmpty() && it.key() != peerId) continue;
        const QJsonObject before = it->call;
        it->call = {};
        callUpdated(it.key(), before, {});
        render();
    }
}

void CallsPage::peerGone(const QString& peerId) {
    stateRequested_.remove(peerId);
    historyLoaded_.remove(peerId);
    threadsLoaded_.remove(peerId);
    auto found = syncs_.find(peerId);
    if (found == syncs_.end()) return;
    PhoneSync& sync = *found;
    const QList<QString> ids = sync.pending.keys();
    bool changed = false;
    for (const QString& id : ids) {
        const PhoneRequest request = sync.pending.take(id);
        if (request.feature == "messages" && request.kind == "send") {
            changed |= sync.timeoutMessage(id);
        }
    }
    if (changed) saveSync(peerId);
    if (!sync.call.isEmpty()) {
        const QJsonObject before = sync.call;
        sync.call = {};
        callUpdated(peerId, before, {});
    }
    render();
}

void CallsPage::peerAppeared(const QString& peerId) {
    stateRequested_.remove(peerId);
    historyLoaded_.remove(peerId);
    threadsLoaded_.remove(peerId);
    if (peerId == selected_) render();
}

void CallsPage::timeoutRequests() {
    const qint64 now = nowMs();
    bool changed = false;
    for (auto it = syncs_.begin(); it != syncs_.end(); ++it) {
        const QString peer = it.key();
        PhoneSync& sync = *it;
        bool saved = false;
        for (auto p = sync.pending.begin(); p != sync.pending.end();) {
            if (p->deadline > now) {
                ++p;
                continue;
            }
            const QString id = p.key();
            const PhoneRequest request = p.value();
            p = sync.pending.erase(p);
            if (request.feature == "calls") {
                if (request.kind == "history-request") {
                    if (selected_ == peer) setLabel(historyStatus_, L::t("The phone did not respond."));
                } else if (request.kind == "dial" || request.kind == "command") {
                    say(L::t("The phone did not respond."));
                    if (windowPeer_ == peer && callWindow_ != nullptr) callWindow_->setStatus(L::t("The phone did not respond."));
                }
            } else if (request.feature == "messages") {
                if (request.kind == "send") {
                    if (sync.timeoutMessage(id)) saved = true;
                } else if (request.kind == "threads-request") {
                    if (selected_ == peer) setLabel(threadsStatus_, L::t("The phone did not respond."));
                } else if (request.kind == "thread-request") {
                    if (selected_ == peer && openThreadPeer_ == peer) setLabel(threadStatus_, L::t("The phone did not respond."));
                } else if (request.kind == "compose") {
                    if (selected_ == peer) setLabel(composeStatus_, L::t("The phone did not respond."));
                }
            }
        }
        if (saved) {
            saveSync(peer);
            changed = true;
        }
    }
    if (changed) render();
}

void CallsPage::notifyIncomingSms(const QString& peerId, const QString& threadId, const QJsonObject& item) {
    if (notifications_ == nullptr || !notifications_->desktopAlerts()) return;
    if (!session_->allows(DevicePermissions::Kind::Notifications, peerId)) return;
    QString sender = item.value("address").toString();
    PhoneSync& sync = syncFor(peerId);
    for (const auto& value : sync.threads) {
        const auto row = value.toObject();
        if (row["threadId"].toString() == threadId && !row["name"].toString().isEmpty()) {
            sender = row["name"].toString();
            break;
        }
    }
    notify::show(L::f("Message from %@", sender), item.value("body").toString());
}

CallsPage::LiveView CallsPage::currentLive() const {
    LiveView chosen;
    int best = -1;
    for (auto it = syncs_.cbegin(); it != syncs_.cend(); ++it) {
        if (it->call.isEmpty()) continue;
        if (!session_->allows(DevicePermissions::Kind::Calls, it.key())) continue;
        const Device* device = session_->device(it.key());
        if (!it->call.value("iphoneUid").isDouble()
            && (device == nullptr || !device->online || device->trust != 1)) continue;
        const QString state = it->call.value("state").toString();
        int score = 0;
        if (state == "active") score = 4;
        else if (state == "held") score = 3;
        else if (state == "dialing") score = 2;
        else if (state == "ringing") score = 1;
        if (score > best) {
            best = score;
            chosen.peer = it.key();
            chosen.call = it->call;
        }
    }
    return chosen;
}

QString CallsPage::resolveCallerName(const QString& number) const {
    if (number.trimmed().isEmpty()) return {};
    const auto digits = [](const QString& text) {
        QString out;
        for (const QChar c : text) {
            if (c.isDigit()) out.append(c);
        }
        return out;
    };
    const auto samePhone = [&](const QString& first, const QString& second) {
        const QString a = digits(first);
        const QString b = digits(second);
        if (a.isEmpty() || b.isEmpty()) return false;
        if (a == b) return true;
        const int count = std::min(a.size(), b.size());
        if (count >= 10) return a.right(10) == b.right(10);
        return count >= 7 && a.right(count) == b.right(count);
    };
    const QString target = number.trimmed();
    for (auto it = syncs_.cbegin(); it != syncs_.cend(); ++it) {
        const QJsonObject live = it->call;
        if (live.isEmpty() || !samePhone(live.value("number").toString(), target)) continue;
        const QString name = live.value("name").toString().trimmed();
        if (!name.isEmpty()) return name;
    }
    QString bestName;
    double bestTime = -1;
    for (auto it = syncs_.cbegin(); it != syncs_.cend(); ++it) {
        for (const QJsonArray* rows : {&it->recent, &it->history}) {
            for (const auto& value : *rows) {
                const QJsonObject row = value.toObject();
                if (!samePhone(row.value("number").toString(), target)) continue;
                const QString name = row.value("name").toString().trimmed();
                if (name.isEmpty() || name == row.value("number").toString()) continue;
                const double time = row.value("time").toDouble();
                if (bestName.isEmpty() || time > bestTime) {
                    bestName = name;
                    bestTime = time;
                }
            }
        }
    }
    if (!bestName.isEmpty()) return bestName;
    QFile file(dataDir() + "/phone-contacts.json");
    if (!file.open(QIODevice::ReadOnly)) return {};
    const QJsonObject saved = QJsonDocument::fromJson(file.readAll()).object();
    const QString phone = saved.value("phone").toString();
    const TrustedRecord* record = phone.isEmpty() ? nullptr : session_->trustedRecord(phone);
    if (record == nullptr || record->trust != 1) return {};
    QString matched;
    const QString targetDigits = digits(target);
    for (const auto& value : saved.value("items").toArray()) {
        const QJsonObject item = value.toObject();
        bool any = false;
        bool same = false;
        for (const auto& phoneValue : item.value("phones").toArray()) {
            const QString candidate = phoneValue.toObject().value("value").toString();
            if (digits(candidate) == targetDigits) same = true;
            if (samePhone(candidate, target)) any = true;
        }
        if (!any) continue;
        QString name = item.value("name").toString().trimmed();
        if (name.isEmpty()) name = item.value("org").toString().trimmed();
        if (name.isEmpty()) continue;
        if (same) return name;
        if (matched.isEmpty()) matched = name;
    }
    return matched;
}

void CallsPage::headsetChanged() {
    const QString previous = headsetState_;
    const QString state = headset_->call();
    headsetState_ = state;
    if (state == "idle") {
        headsetSince_ = 0;
        if (windowPeer_ == "headset") closeCallWindow();
        return;
    }
    if (state == "active" || state == "held") {
        if (previous != "active" && previous != "held") headsetSince_ = nowMs();
    } else {
        headsetSince_ = 0;
    }
    HeadsetCall view = headsetCallView(state.toStdString(), headset_->caller().toStdString(),
        headset_->callerNumber().toStdString());
    if (view.state.empty()) return;
    if (view.name.empty() && !view.number.empty()) {
        const QString resolved = resolveCallerName(QString::fromStdString(view.number));
        if (!resolved.isEmpty()) view.name = resolved.toStdString();
    }
    QJsonArray actions;
    for (const auto& action : view.actions) actions.append(QString::fromStdString(action));
    QJsonObject call{{"callId", QStringLiteral("headset")},
        {"state", QString::fromStdString(view.state)},
        {"direction", QString::fromStdString(view.direction)},
        {"number", QString::fromStdString(view.number)},
        {"name", QString::fromStdString(view.name)},
        {"actions", actions},
        {"since", static_cast<double>(headsetSince_)}};
    QString phoneName = L::t("Phone headset");
    for (const auto& phone : headset_->phones()) {
        if (phone.id == headset_->phoneId()) {
            phoneName = phone.name;
            break;
        }
    }
    if (state == "incoming" && previous != "incoming") {
        if (showWindow_) showCallWindow(QStringLiteral("headset"), call);
        return;
    }
    if (windowPeer_ == "headset" && windowCallId_ == "headset" && callWindow_ != nullptr) {
        callWindow_->updateCall(phoneName, call, false);
    }
}

void CallsPage::callUpdated(const QString& peerId, const QJsonObject& before, const QJsonObject& after) {
    const QString oldId = before.value("callId").toString();
    const QString oldState = before.value("state").toString();
    const QString newId = after.value("callId").toString();
    const QString newState = after.value("state").toString();

    if (newId.isEmpty() || newState == "idle" || newState == "ended") {
        if (windowPeer_ == peerId && (windowCallId_ == oldId || windowCallId_.isEmpty())) closeCallWindow();
        if (ringNotificationKey_ == peerId + "\n" + oldId) closeRingNotify();
        return;
    }
    if (windowPeer_ == peerId && windowCallId_ != newId) closeCallWindow();

    const QString phoneName = [&] {
        const Device* device = session_->device(peerId);
        return device != nullptr ? QString::fromStdString(device->name) : QString();
    }();

    if (newState == "ringing" && !(oldState == "ringing" && oldId == newId)) {
        if (showWindow_) {
            showCallWindow(peerId, after);
        } else {
            showRingNotification(peerId, after);
        }
    } else if (!newState.isEmpty()) {
        if (windowPeer_ == peerId && windowCallId_ == newId && callWindow_ != nullptr) {
            callWindow_->updateCall(phoneName, after, liveMuted_);
        }
        if (newState != "ringing" && ringNotificationKey_ == peerId + "\n" + newId) closeRingNotify();
    }
    if (oldId != newId) {
        liveMuted_ = false;
        liveKeypadOpen_ = false;
    }
}

void CallsPage::showCallWindow(const QString& peerId, const QJsonObject& call) {
    if (callWindow_ == nullptr) return;
    const QString callId = call.value("callId").toString();
    const Device* device = session_->device(peerId);
    const QString phoneName = device != nullptr ? QString::fromStdString(device->name) : QString();
    if (windowCallId_ != callId) liveMuted_ = false;
    windowPeer_ = peerId;
    windowCallId_ = callId;
    callWindow_->showCall(phoneName, call, liveMuted_);
}

void CallsPage::closeCallWindow() {
    if (callWindow_ != nullptr) callWindow_->hideWindow();
    windowPeer_.clear();
    windowCallId_.clear();
}

void CallsPage::closeRingNotify() {
    if (ringNotification_ != 0) {
        notify::close(ringNotification_);
        ringNotification_ = 0;
    }
    ringNotificationKey_.clear();
}

void CallsPage::showRingNotification(const QString& peerId, const QJsonObject& call) {
    if (notifications_ == nullptr || !notifications_->desktopAlerts()) return;
    if (!session_->allows(DevicePermissions::Kind::Notifications, peerId)) return;
    const QString callId = call.value("callId").toString();
    if (callId.isEmpty()) return;
    const QString key = peerId + "\n" + callId;
    if (ringNotificationKey_ == key && ringNotification_ != 0) return;
    closeRingNotify();
    const Device* device = session_->device(peerId);
    const QString phoneName = device != nullptr ? QString::fromStdString(device->name) : QString();
    QStringList body;
    if (!call.value("name").toString().isEmpty() && !call.value("number").toString().isEmpty()) {
        body << call.value("number").toString();
    }
    if (!call.value("app").toString().isEmpty()) body << call.value("app").toString();
    if (!phoneName.isEmpty()) body << phoneName;
    if (body.isEmpty()) body << callerText(call);
    ringNotificationKey_ = key;
    ringNotification_ = notify::show(L::t("Incoming call"), body.join(" · "));
}

void CallsPage::callWindowClosed() {
    if (windowPeer_.isEmpty() || windowCallId_.isEmpty()) return;
    auto found = syncs_.find(windowPeer_);
    if (found == syncs_.end() || found->call.value("callId").toString() != windowCallId_) return;
    if (found->call.value("state").toString() != "ringing") return;
    showRingNotification(windowPeer_, found->call);
}

void CallsPage::performCallAction(const QString& callId, const QString& action, const QString& value) {
    if (callId == "headset") {
        if (action == "answer") headset_->answer();
        else if (action == "decline") headset_->decline();
        else if (action == "end") headset_->end();
        else if (action == "keypad") headset_->tone(value);
        return;
    }
    QString peer;
    QJsonObject call;
    for (auto it = syncs_.cbegin(); it != syncs_.cend(); ++it) {
        if (it->call.value("callId").toString() == callId) {
            peer = it.key();
            call = it->call;
            break;
        }
    }
    if (peer.isEmpty()) return;
    if (!session_->allows(DevicePermissions::Kind::Calls, peer)) return;
    if (call.value("iphoneUid").isDouble()) {
        if (action != "answer" && action != "decline") return;
        performIphoneCall(peer, static_cast<quint32>(call.value("iphoneUid").toDouble()), action == "answer");
        return;
    }
    sendCallCommand(peer, call, action, value);
}

void CallsPage::performIphoneCall(const QString& peerId, quint32 uid, bool answer) {
    const bool ok = notifications_ != nullptr && notifications_->actOnCall(peerId, uid, answer);
    const QString text = ok ? (answer ? L::t("Answer sent to the iPhone.") : L::t("Decline sent to the iPhone."))
                            : L::t("The iPhone did not take that action.");
    say(text);
    if (windowPeer_ == peerId && callWindow_ != nullptr) callWindow_->setStatus(text);
}

bool CallsPage::sendCallCommand(const QString& peerId, const QJsonObject& call, const QString& action, const QString& value) {
    if (!phoneOnline(peerId) || !hasCapability(peerId, "calls-remote")
        || !session_->allows(DevicePermissions::Kind::Calls, peerId)) return false;
    const std::string state = call.value("state").toString().toStdString();
    const std::vector<std::string> actions = actionsOf(call);
    const bool hasValue = !value.isEmpty();
    if (!callActionAvailable(state, actions, action.toStdString())
        || !callCommandValid(action.toStdString(), value.toStdString(), hasValue)) return false;
    const QString callId = call.value("callId").toString();
    PhoneSync& sync = syncFor(peerId);
    const QString id = wire::requestId();
    QJsonObject message = wire::body("calls", "command");
    message.insert("requestId", id);
    message.insert("callId", callId);
    message.insert("action", action);
    if (hasValue) message.insert("value", value);
    sync.track(message, nowMs());
    if (!session_->sendFeature(peerId, wire::encode(message))) {
        sync.pending.remove(id);
        const QString text = L::t("Could not reach the phone.");
        say(text);
        if (windowPeer_ == peerId && callWindow_ != nullptr) callWindow_->setStatus(text);
        return false;
    }
    if (action == "mute") {
        liveMuted_ = value == "true";
        if (windowPeer_ == peerId && windowCallId_ == callId && callWindow_ != nullptr) {
            callWindow_->updateCall([&] {
                const Device* device = session_->device(peerId);
                return device != nullptr ? QString::fromStdString(device->name) : QString();
            }(), call, liveMuted_);
        }
    }
    say(L::t("Waiting for the phone…"));
    if (windowPeer_ == peerId && callWindow_ != nullptr) callWindow_->setStatus(QString());
    render();
    return true;
}

void CallsPage::render() {
    syncPermissions();
    const auto rows = phoneRows(session_, {"calls", "messages"});
    const LiveView live = currentLive();
    if (emptyNote_ != nullptr) emptyNote_->setVisible(rows.empty() && live.peer.isEmpty());
    if (rows.empty() && live.peer.isEmpty()) {
        selected_ = QString();
        rendered_ = false;
        lastRenderKey_.clear();
        liveKey_.clear();
        liveTimerLabel_ = nullptr;
        liveShownCall_ = {};
        liveShownPeer_.clear();
        if (liveHost_ != nullptr) liveHost_->hide();
        if (callCard_ != nullptr) callCard_->hide();
        if (messageCard_ != nullptr) messageCard_->hide();
        if (recentSection_ != nullptr) recentSection_->hide();
        if (historySection_ != nullptr) historySection_->hide();
        updateButtons();
        return;
    }
    if (!rows.empty()) {
        const bool exists = std::any_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; });
        if (!exists) {
            // MainWindow keeps the menu choice; with no saved choice the first online phone is shown.
            selected_ = rows.front().id;
        }
    } else {
        // An iPhone's ANCS call can be live while the iPhone is not on the LAN.
        selected_ = QString();
    }
    if (shownPeer_ != selected_) {
        shownPeer_ = selected_;
        threadOpen_ = false;
        composeOpen_ = false;
        clearThreadOpen();
        setLabel(composeStatus_, QString());
        setLabel(threadsStatus_, QString());
    }
    ensureRequests();

    const Device* phone = selected_.isEmpty() ? nullptr : session_->device(selected_);
    const bool online = phone != nullptr && phone->online && phone->trust == 1;
    const bool callsFeature = online && hasCapability(selected_, "calls");
    const bool callsOn = callsFeature && session_->allows(DevicePermissions::Kind::Calls, selected_);
    const bool messagesFeature = online && hasCapability(selected_, "messages");
    const bool messagesOn = messagesFeature && session_->allows(DevicePermissions::Kind::Messages, selected_);

    QByteArray key = stateSignature(selected_, syncs_, live.call, live.peer, threadOpen_, composeOpen_,
        openThreadPeer_, openThreadId_, openThreadAddress_);
    key += QByteArray("|") + (callsFeature ? "1" : "0") + (callsOn ? "1" : "0")
        + (messagesFeature ? "1" : "0") + (messagesOn ? "1" : "0")
        + (hasCapability(selected_, "calls-remote") ? "1" : "0")
        + (hasCapability(selected_, "messages-sync") ? "1" : "0")
        + (phoneOnline(selected_) ? "1" : "0");
    if (rendered_ && key == lastRenderKey_) {
        updateButtons();
        renderLive();
        return;
    }
    lastRenderKey_ = key;
    rendered_ = true;

    renderLive();

    const bool hasPhone = !selected_.isEmpty();
    callCard_->setVisible(hasPhone);
    messageCard_->setVisible(hasPhone);
    callForm_->setVisible(hasPhone && callsOn);
    callOffNote_->setVisible(hasPhone && !callsOn);
    if (hasPhone && !callsOn) {
        if (callsFeature) setLabel(callOffNote_, L::t("Calls are off for this phone. Turn on Calls in Devices."));
        else setLabel(callOffNote_, L::t("This phone does not take calls in Nexus."));
    }
    recentSection_->setVisible(hasPhone && callsOn);
    historySection_->setVisible(hasPhone && callsOn && callsFeature && hasCapability(selected_, "calls-remote"));
    if (hasPhone && callsOn) {
        renderRecent();
        if (hasCapability(selected_, "calls-remote")) renderHistory();
    }

    messageBody_->setVisible(hasPhone && messagesOn);
    messageOffNote_->setVisible(hasPhone && !messagesOn);
    if (hasPhone && !messagesOn) {
        if (messagesFeature) setLabel(messageOffNote_, L::t("Messages are off for this phone. Turn on Messages in Devices."));
        else setLabel(messageOffNote_, L::t("This phone does not take messages in Nexus."));
    } else if (hasPhone) {
        renderMessages();
    }
    updateButtons();
}

void CallsPage::renderLive() {
    const LiveView live = currentLive();
    const QString key = live.peer + "\n" + live.call.value("callId").toString();
    if (key != liveKey_) {
        liveKey_ = key;
        liveKeypadOpen_ = false;
        liveMuted_ = false;
    }
    liveShownPeer_ = live.peer;
    liveShownCall_ = live.call;
    liveTimerLabel_ = nullptr;
    clearLayout(live_);
    if (live.peer.isEmpty()) {
        liveHost_->hide();
        return;
    }
    liveHost_->show();
    const Device* device = session_->device(live.peer);
    const QString phoneName = device != nullptr ? QString::fromStdString(device->name) : QString();
    const QString callId = live.call.value("callId").toString();
    QFrame* card = nullptr;
    auto* cardLayout = cardColumn(card, liveHost_);
    auto* titleRow = new QHBoxLayout;
    titleRow->setContentsMargins(0, 0, 0, 0);
    auto* title = new QLabel(callerText(live.call), card);
    QFont titleFont = title->font();
    titleFont.setWeight(QFont::DemiBold);
    titleFont.setPointSizeF(titleFont.pointSizeF() * 1.1);
    title->setFont(titleFont);
    title->setWordWrap(true);
    titleRow->addWidget(title, 1);
    liveTimerLabel_ = noteLabel("", card);
    titleRow->addWidget(liveTimerLabel_, 0, Qt::AlignVCenter);
    cardLayout->addLayout(titleRow);
    const QString caption = callCaption(live.call, phoneName);
    if (!caption.isEmpty()) cardLayout->addWidget(noteLabel(caption, card));
    auto* controls = new QHBoxLayout;
    controls->setContentsMargins(0, 0, 0, 0);
    controls->setSpacing(8);
    const auto addControl = [&](const QString& text, const QString& action, const QString& value, bool accent, bool destructive = false) {
        auto* control = accent ? accentButton(text, card) : button(text, card);
        if (destructive) control->setObjectName("destructive");
        connect(control, &QPushButton::clicked, this, [this, callId, action, value] {
            performCallAction(callId, action, value);
        });
        controls->addWidget(control);
    };
    if (actionAvailable(live.call, "answer")) addControl("Answer", "answer", {}, true);
    if (actionAvailable(live.call, "decline")) addControl("Decline", "decline", {}, false);
    if (actionAvailable(live.call, "end")) addControl("End", "end", {}, true, true);
    if (actionAvailable(live.call, "hold")) addControl("Hold", "hold", {}, false);
    if (actionAvailable(live.call, "resume")) addControl("Resume", "resume", {}, true);
    if (actionAvailable(live.call, "mute")) addControl(liveMuted_ ? "Unmute" : "Mute", "mute", liveMuted_ ? "false" : "true", false);
    if (actionAvailable(live.call, "keypad")) {
        auto* keypad = button("Keypad", card);
        connect(keypad, &QPushButton::clicked, this, [this, key] {
            if (key == liveKey_) liveKeypadOpen_ = !liveKeypadOpen_;
            renderLive();
        });
        controls->addWidget(keypad);
    }
    controls->addStretch();
    cardLayout->addLayout(controls);
    if (liveKeypadOpen_ && actionAvailable(live.call, "keypad")) {
        auto* keys = new QGridLayout;
        keys->setContentsMargins(0, 0, 0, 0);
        keys->setSpacing(6);
        const QStringList digits = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
        for (int index = 0; index < digits.size(); ++index) {
            auto* key = button(digits.at(index), card);
            key->setMinimumWidth(54);
            const QString value = digits.at(index);
            connect(key, &QPushButton::clicked, this, [this, callId, value] {
                performCallAction(callId, "keypad", value);
            });
            keys->addWidget(key, index / 3, index % 3);
        }
        cardLayout->addLayout(keys);
    }
    live_->addWidget(card);
    updateLiveClock();
}

void CallsPage::updateLiveClock() {
    if (liveTimerLabel_ == nullptr) return;
    const QString state = liveShownCall_.value("state").toString();
    if (state != "active" && state != "held") {
        liveTimerLabel_->clear();
        liveTimerLabel_->hide();
        return;
    }
    const qint64 since = static_cast<qint64>(liveShownCall_.value("since").toDouble());
    const qint64 seconds = since > 0 ? std::max<qint64>(0, (nowMs() - since) / 1000) : 0;
    liveTimerLabel_->setText(clockText(seconds));
    liveTimerLabel_->show();
}

void CallsPage::renderRecent() {
    clearLayout(recent_);
    PhoneSync& sync = syncFor(selected_);
    const Device* device = session_->device(selected_);
    const QString phoneName = device != nullptr ? QString::fromStdString(device->name) : QString();
    clearCalls_->setEnabled(!sync.recent.isEmpty() || !sync.history.isEmpty());
    if (sync.recent.isEmpty()) {
        recent_->addWidget(noteLabel("Numbers you call from this PC show up here.", recent_->parentWidget()));
        return;
    }
    std::vector<QJsonObject> entries;
    for (const auto& value : sync.recent) entries.push_back(value.toObject());
    std::sort(entries.begin(), entries.end(), [](const QJsonObject& left, const QJsonObject& right) {
        return left.value("time").toDouble() > right.value("time").toDouble();
    });
    for (const auto& entry : entries) {
        const QString number = entry.value("number").toString();
        const QString name = entry.value("name").toString();
        const QString title = !name.isEmpty() ? name : (!number.isEmpty() ? number : L::t("Unknown caller"));
        const bool missed = entry.value("missed").toBool();
        QString caption = missed ? L::t("Missed") : phoneName;
        const QString when = timeText(entry.value("time").toDouble());
        if (!when.isEmpty()) caption += (caption.isEmpty() ? "" : " · ") + when;
        if (!name.isEmpty() && !number.isEmpty()) caption = number + " · " + caption;
        std::vector<QPushButton*> actions;
        if (!number.isEmpty() && phoneOnline(selected_) && session_->allows(DevicePermissions::Kind::Calls, selected_)) {
            auto* again = button("Call Again");
            connect(again, &QPushButton::clicked, this, [this, number, name] { dial(number, name); });
            actions.push_back(again);
        }
        auto* row = card(title, caption, actions, {}, recent_->parentWidget());
        if (missed) {
            if (auto* heading = row->findChild<QLabel*>()) heading->setStyleSheet("color: #c42b1c;");
        }
        recent_->addWidget(row);
    }
}

void CallsPage::renderHistory() {
    clearLayout(historyRows_);
    PhoneSync& sync = syncFor(selected_);
    historyHost_->setVisible(!historyCollapsed_);
    historyStatus_->setVisible(!historyCollapsed_ && !historyStatus_->text().isEmpty());
    loadMoreHistory_->setVisible(!historyCollapsed_ && !sync.historyCursor.isEmpty());
    refreshHistory_->setEnabled(phoneOnline(selected_) && hasCapability(selected_, "calls-remote"));
    if (sync.history.isEmpty()) {
        historyRows_->addWidget(noteLabel("No call history from this phone yet.", historyRows_->parentWidget()));
        return;
    }
    std::vector<QJsonObject> entries;
    for (const auto& value : sync.history) entries.push_back(value.toObject());
    std::sort(entries.begin(), entries.end(), [](const QJsonObject& left, const QJsonObject& right) {
        return left.value("time").toDouble() > right.value("time").toDouble();
    });
    for (const auto& entry : entries) {
        const bool missed = entry.value("missed").toBool();
        const QString number = entry.value("number").toString();
        std::vector<QPushButton*> actions;
        if (!number.isEmpty() && smsAddressAllowed(number.toStdString())) {
            auto* again = button("Call Again");
            connect(again, &QPushButton::clicked, this, [this, number, name = entry.value("name").toString()] { dial(number, name); });
            actions.push_back(again);
        }
        auto* row = card(displayNumberOrName(entry), historyCaption(entry), actions, {}, historyRows_->parentWidget());
        if (missed) {
            if (auto* heading = row->findChild<QLabel*>()) heading->setStyleSheet("color: #c42b1c;");
        }
        historyRows_->addWidget(row);
    }
}

void CallsPage::renderMessages() {
    const Device* phone = session_->device(selected_);
    const bool online = phone != nullptr && phone->online && phone->trust == 1;
    const bool feature = online && hasCapability(selected_, "messages");
    const bool on = feature && session_->allows(DevicePermissions::Kind::Messages, selected_);
    const bool sync = on && hasCapability(selected_, "messages-sync");
    if (messagesCollapsed_) {
        messageBody_->hide();
        messageOffNote_->hide();
        return;
    }
    messageBody_->setVisible(on);
    messageOffNote_->setVisible(!on);
    if (!on) {
        if (feature) setLabel(messageOffNote_, L::t("Messages are off for this phone. Turn on Messages in Devices."));
        else setLabel(messageOffNote_, L::t("This phone does not take messages in Nexus."));
        return;
    }
    messagesLimitNote_->setVisible(sync);
    if (!sync) {
        threadsPanel_->hide();
        threadPanel_->hide();
        composePanel_->show();
        setLabel(composeNote_, L::t("The message opens on the phone. Tap Send there."));
        composeNote_->show();
        send_->hide();
        openPhone_->show();
        cancelCompose_->hide();
        body_->setFixedHeight(96);
        updateButtons();
        return;
    }
    if (composeOpen_) {
        threadsPanel_->hide();
        threadPanel_->hide();
        composePanel_->show();
        composeNote_->hide();
        send_->show();
        openPhone_->show();
        cancelCompose_->show();
        updateButtons();
        return;
    }
    composePanel_->hide();
    if (threadOpen_) {
        threadsPanel_->hide();
        threadPanel_->show();
        renderConversation();
        return;
    }
    threadPanel_->hide();
    threadsPanel_->show();
    renderThreads();
}

void CallsPage::renderThreads() {
    clearLayout(threads_);
    PhoneSync& sync = syncFor(selected_);
    loadMoreThreads_->setVisible(!sync.threadsCursor.isEmpty());
    loadMoreThreads_->setEnabled(phoneOnline(selected_));
    refreshThreads_->setEnabled(phoneOnline(selected_));
    newMessage_->setEnabled(phoneOnline(selected_) && hasCapability(selected_, "messages-sync"));
    struct Row {
        QJsonObject item;
        QString threadId, address, name, body, state;
        double time = 0;
        int unread = 0;
        bool local = false;
    };
    std::vector<Row> rows;
    QSet<QString> realThreads, addresses;
    for (const auto& value : sync.threads) {
        const auto item = value.toObject();
        Row row;
        row.item = item;
        row.threadId = item.value("threadId").toString();
        row.address = item.value("address").toString();
        row.name = item.value("name").toString();
        row.body = item.value("body").toString();
        row.time = item.value("time").toDouble();
        row.unread = item.value("unread").toInt();
        realThreads.insert(row.threadId);
        addresses.insert(row.address);
        rows.push_back(row);
    }
    for (const auto& value : sync.outbox) {
        const auto item = value.toObject();
        const QString itemThread = item.value("threadId").toString();
        const QString address = item.value("address").toString().isEmpty()
            ? (item.value("recipients").toArray().isEmpty() ? QString() : item.value("recipients").toArray().at(0).toString())
            : item.value("address").toString();
        if (address.isEmpty()) continue;
        if (!itemThread.isEmpty() && realThreads.contains(itemThread)) continue;
        if (itemThread.isEmpty() && addresses.contains(address)) continue;
        auto found = std::find_if(rows.begin(), rows.end(), [&](const Row& row) {
            return row.local && row.address == address;
        });
        if (found == rows.end()) {
            Row row;
            row.local = true;
            row.address = address;
            row.name = address;
            row.body = item.value("body").toString();
            row.state = item.value("state").toString();
            row.time = item.value("time").toDouble();
            rows.push_back(row);
        } else {
            found->body = item.value("body").toString();
            found->state = item.value("state").toString();
            found->time = std::max(found->time, item.value("time").toDouble());
        }
    }
    std::sort(rows.begin(), rows.end(), [](const Row& left, const Row& right) { return left.time > right.time; });
    if (rows.empty()) {
        threads_->addWidget(noteLabel("No conversations from this phone yet.", threads_->parentWidget()));
        return;
    }
    for (const auto& row : rows) {
        QString caption;
        if (!row.body.isEmpty()) {
            const QString preview = row.body.size() > 160 ? row.body.left(160) + "…" : row.body;
            caption = preview;
        }
        QStringList meta;
        if (row.local) meta << smsStateText(row.state, row.item.value("error").toString());
        else if (row.unread > 0) meta << L::f("%lld unread", row.unread);
        const QString when = timeText(row.time);
        if (!when.isEmpty()) meta << when;
        if (!meta.isEmpty()) {
            if (!caption.isEmpty()) caption += "\n";
            caption += meta.join(" · ");
        }
        auto* open = button("Open");
        const QString threadId = row.threadId;
        const QString address = row.address;
        const QString name = row.name;
        const bool local = row.local;
        connect(open, &QPushButton::clicked, this, [this, threadId, address, name, local] {
            openThreadPeer_ = selected_;
            openThreadId_ = local ? QString() : threadId;
            openThreadAddress_ = address;
            openThreadName_ = name;
            threadOpen_ = true;
            composeOpen_ = false;
            setLabel(threadStatus_, QString());
            if (!openThreadId_.isEmpty()) loadThread(selected_, openThreadId_, false);
            render();
        });
        threads_->addWidget(card(row.name.isEmpty() ? row.address : row.name, caption, {open}, {}, threads_->parentWidget()));
    }
}

void CallsPage::renderConversation() {
    clearLayout(bubbles_);
    PhoneSync& sync = syncFor(selected_);
    QString address = openThreadAddress_;
    QString name = openThreadName_;
    if (!openThreadId_.isEmpty()) {
        for (const auto& value : sync.threads) {
            const auto row = value.toObject();
            if (row["threadId"].toString() == openThreadId_) {
                if (!row["address"].toString().isEmpty()) address = row["address"].toString();
                if (!row["name"].toString().isEmpty()) name = row["name"].toString();
                break;
            }
        }
    }
    openThreadAddress_ = address;
    openThreadName_ = name;
    threadTitle_->setText(!name.isEmpty() ? name : address);
    threadAddress_->setText(!name.isEmpty() && !address.isEmpty() ? address : QString());
    threadAddress_->setVisible(!name.isEmpty() && !address.isEmpty());
    const bool addressOk = smsAddressAllowed(address.toStdString());
    threadInput_->setEnabled(hasCapability(selected_, "messages-sync")
        && session_->allows(DevicePermissions::Kind::Messages, selected_) && addressOk);
    if (!addressOk) threadInput_->setPlaceholderText(L::t("This conversation cannot receive SMS from Nexus."));
    else threadInput_->setPlaceholderText(L::t("Message"));
    loadOlder_->setVisible(!openThreadId_.isEmpty() && !sync.before.isEmpty());

    struct Message {
        QJsonObject item;
        bool outgoing = false;
        bool local = false;
    };
    std::vector<Message> messages;
    QSet<QString> seen;
    for (const auto& value : sync.messages) {
        const auto item = value.toObject();
        if (!openThreadId_.isEmpty()) {
            if (item["threadId"].toString() != openThreadId_) continue;
        } else {
            if (item["address"].toString() != address) continue;
        }
        const QString id = item["messageId"].toString();
        if (!id.isEmpty() && seen.contains(id)) continue;
        if (!id.isEmpty()) seen.insert(id);
        Message entry;
        entry.item = item;
        entry.outgoing = item["direction"].toString() == "outgoing";
        messages.push_back(entry);
    }
    for (const auto& value : sync.outbox) {
        const auto item = value.toObject();
        if (item["kind"].toString() != "send") continue;
        const QString itemThread = item["threadId"].toString();
        const QString itemAddress = item["address"].toString().isEmpty()
            ? (item["recipients"].toArray().isEmpty() ? QString() : item["recipients"].toArray().at(0).toString())
            : item["address"].toString();
        const bool matches = (!openThreadId_.isEmpty() && itemThread == openThreadId_)
            || (itemAddress == address && (itemThread.isEmpty() || openThreadId_.isEmpty()));
        if (!matches) continue;
        const QString id = item["messageId"].toString();
        if (!id.isEmpty() && seen.contains(id)) continue;
        if (!id.isEmpty()) seen.insert(id);
        Message entry;
        entry.item = item;
        entry.outgoing = true;
        entry.local = true;
        messages.push_back(entry);
    }
    std::sort(messages.begin(), messages.end(), [](const Message& left, const Message& right) {
        const double lt = left.item.value("time").toDouble();
        const double rt = right.item.value("time").toDouble();
        if (lt != rt) return lt < rt;
        return left.item.value("messageId").toString() < right.item.value("messageId").toString();
    });
    if (messages.empty()) {
        bubbles_->addWidget(noteLabel("No messages in this conversation yet.", bubbles_->parentWidget()));
    }
    for (const auto& entry : messages) {
        auto* host = new QWidget(bubbles_->parentWidget());
        auto* line = new QHBoxLayout(host);
        line->setContentsMargins(0, 0, 0, 0);
        auto* bubble = new QFrame(host);
        bubble->setObjectName("card");
        bubble->setMaximumWidth(560);
        auto* bubbleColumn = new QVBoxLayout(bubble);
        bubbleColumn->setContentsMargins(12, 8, 12, 8);
        bubbleColumn->setSpacing(4);
        auto* body = label(entry.item.value("body").toString(), bubble);
        body->setTextInteractionFlags(Qt::TextSelectableByMouse);
        bubbleColumn->addWidget(body);
        QStringList meta;
        if (entry.outgoing) {
            meta << L::t("You");
            const QString status = smsStateText(entry.item.value("state").toString(), entry.item.value("error").toString());
            if (!status.isEmpty()) meta << status;
        } else {
            meta << (name.isEmpty() ? address : name);
            const QString status = smsStateText(entry.item.value("state").toString(), entry.item.value("error").toString());
            if (!status.isEmpty()) meta << status;
        }
        const QString when = timeText(entry.item.value("time").toDouble());
        if (!when.isEmpty()) meta << when;
        auto* metaLabel = noteLabel(meta.join(" · "), bubble);
        QFont small = metaLabel->font();
        small.setPointSizeF(small.pointSizeF() * 0.9);
        metaLabel->setFont(small);
        bubbleColumn->addWidget(metaLabel);
        if (entry.outgoing) {
            line->addStretch();
            line->addWidget(bubble);
        } else {
            line->addWidget(bubble);
            line->addStretch();
        }
        bubbles_->addWidget(host);
    }
    updateButtons();
}

void CallsPage::renderCompose() {
    updateButtons();
}

}
