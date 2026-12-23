#include "NotificationsPage.hpp"

#include "AncsClient.hpp"
#include "Core.hpp"
#include "CodeClipboard.hpp"
#include "DesktopNotify.hpp"
#include "DesktopPortal.hpp"
#include "FeatureWire.hpp"
#include "L.hpp"
#include "Session.hpp"
#include "ui/Ui.hpp"

#include <QClipboard>
#include <QComboBox>
#include <QDBusConnection>
#include <QDateTime>
#include <QFile>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QScrollArea>
#include <QTimer>
#include <QVBoxLayout>

namespace nexus {
namespace {

// An iPhone's notification is kept in the list under this id.
std::string iphoneId(quint32 uid) {
    return "ancs-" + std::to_string(uid);
}

}

NotificationsPage::NotificationsPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    file_ = session_->dataDir() + "/notifications.txt";
    QScrollArea* scroll = nullptr;
    auto* column = scrollColumn(scroll, parent);
    detail_ = scroll;
    column->addWidget(noteLabel("Notifications from an Android phone show here and as a banner."));
    popups_ = new Switch;
    bool on = true;
    QFile saved(file_);
    if (saved.open(QIODevice::ReadOnly)) {
        on = QString::fromUtf8(saved.readAll()).trimmed() != "off";
    }
    popups_->setChecked(on);
    column->addWidget(settingRow("Show as desktop notifications", "A new notification from the phone also pops up on this PC.", popups_));
    copyFile_ = session_->dataDir() + "/copy-codes.txt";
    copyCodes_ = new Switch;
    bool copyOn = true;
    QFile copySaved(copyFile_);
    if (copySaved.open(QIODevice::ReadOnly)) {
        copyOn = QString::fromUtf8(copySaved.readAll()).trimmed() != "off";
    }
    copyCodes_->setChecked(copyOn);
    column->addWidget(settingRow("Copy codes at once", "Two minutes later the clipboard goes back.", copyCodes_));
    codeClipboard_ = new CodeClipboard(this);

    QFrame* how = nullptr;
    auto* howColumn = cardColumn(how);
    auto* howTitle = label("Notifications of an Android phone", how);
    QFont bold = howTitle->font();
    bold.setWeight(QFont::DemiBold);
    howTitle->setFont(bold);
    howColumn->addWidget(howTitle);
    nearby_ = noteLabel("", how);
    howColumn->addWidget(nearby_);
    column->addWidget(how);

    iphoneFile_ = session_->dataDir() + "/iphone-notifications.txt";
    bool iphoneOn = false;
    QFile iphoneSaved(iphoneFile_);
    if (iphoneSaved.open(QIODevice::ReadOnly)) {
        const QStringList lines = QString::fromUtf8(iphoneSaved.readAll()).split('\n');
        iphoneOn = lines.value(0).trimmed() == "on";
        iphonePath_ = lines.value(1).trimmed();
        iphoneName_ = lines.value(2).trimmed();
    }
    QFrame* iphone = nullptr;
    auto* iphoneColumn = cardColumn(iphone);
    auto* iphoneRow = new QHBoxLayout;
    auto* iphoneTitle = label("Notifications of an iPhone", iphone);
    iphoneTitle->setFont(bold);
    iphoneRow->addWidget(iphoneTitle, 1);
    iphoneOn_ = new Switch;
    iphoneOn_->setChecked(iphoneOn);
    iphoneRow->addWidget(iphoneOn_);
    iphoneColumn->addLayout(iphoneRow);
    iphoneColumn->addWidget(noteLabel("An iPhone sends them over Bluetooth, as to an accessory.", iphone));
    iphones_ = new QComboBox(iphone);
    iphones_->setVisible(false);
    iphoneColumn->addWidget(iphones_);
    iphoneStatus_ = noteLabel("", iphone);
    iphoneColumn->addWidget(iphoneStatus_);
    column->addWidget(iphone);
    ancs_ = new AncsClient(this);
    typer_ = new DesktopPortal(session_->dataDir() + "/code-portal-token.txt", this);
    typerStop_ = new QTimer(this);
    typerStop_->setSingleShot(true);
    connect(typerStop_, &QTimer::timeout, typer_, &DesktopPortal::stop);
    QDBusConnection::sessionBus().connect("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "ActionInvoked", this, SLOT(actionInvoked(uint, QString)));
    QDBusConnection::sessionBus().connect("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "NotificationClosed", this, SLOT(notificationClosed(uint, uint)));

    groups_ = new QVBoxLayout;
    groups_->setContentsMargins(0, 0, 0, 0);
    groups_->setSpacing(12);
    column->addLayout(groups_);

    auto* header = new QHBoxLayout;
    header->addWidget(sectionTitle("On this PC"), 1);
    clear_ = button("Clear");
    header->addWidget(clear_, 0, Qt::AlignBottom);
    column->addLayout(header);
    note_ = noteLabel("");
    note_->setVisible(false);
    column->addWidget(note_);
    noteTimer_ = new QTimer(this);
    noteTimer_->setSingleShot(true);
    connect(noteTimer_, &QTimer::timeout, this, [this] { note_->setVisible(false); });
    auto* host = new QWidget;
    items_ = new QVBoxLayout(host);
    items_->setContentsMargins(0, 0, 0, 0);
    items_->setSpacing(8);
    column->addWidget(host);
    column->addStretch();

    connect(copyCodes_, &Switch::toggled, this, [this](bool value) {
        QFile file(copyFile_);
        if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            file.write(value ? "on" : "off");
        }
    });
    connect(popups_, &Switch::toggled, this, [this](bool value) {
        QFile file(file_);
        if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            file.write(value ? "on" : "off");
        }
    });
    connect(clear_, &QPushButton::clicked, this, [this] {
        list_.clear();
        iphoneItems_.clear();
        for (const quint32 id : shown_) {
            notify::close(id);
        }
        shown_.clear();
        codes_.clear();
        replying_.clear();
        draft_.clear();
        fill();
    });
    connect(session_, &Session::featureArrived, this, [this](const QString& peerId, const QString& feature, const QString& json) {
        if (feature == "notifications") {
            receive(peerId, json);
        }
    });
    connect(ancs_, &AncsClient::posted, this, &NotificationsPage::iphonePosted);
    connect(ancs_, &AncsClient::removed, this, &NotificationsPage::iphoneRemoved);
    connect(ancs_, &AncsClient::cleared, this, &NotificationsPage::iphoneCleared);
    connect(ancs_, &AncsClient::changed, this, &NotificationsPage::showIphoneStatus);
    connect(ancs_, &AncsClient::failed, this, [this](const QString& text) {
        iphoneNote_ = text;
        showIphoneStatus();
    });
    connect(iphoneOn_, &Switch::toggled, this, [this] {
        iphoneNote_.clear();
        listIphones();
        applyIphone();
    });
    // A paired iPhone can be gone or paired anew under another address while Nexus runs.
    iphoneLook_ = new QTimer(this);
    iphoneLook_->setInterval(15000);
    connect(iphoneLook_, &QTimer::timeout, this, &NotificationsPage::lookForIphone);
    iphoneLook_->start();
    connect(iphones_, &QComboBox::activated, this, [this](int index) {
        iphonePath_ = iphones_->itemData(index).toString();
        iphoneName_ = iphones_->itemText(index);
        iphoneNote_.clear();
        applyIphone();
    });
    fill();
    listIphones();
    applyIphone();
}

// The paired iPhones BlueZ knows. One is taken as it is; the list shows only when there are more.
void NotificationsPage::listIphones() {
    const auto phones = AncsClient::paired();
    iphones_->clear();
    bool known = false;
    for (const auto& phone : phones) {
        iphones_->addItem(phone.name, phone.path);
        if (phone.path == iphonePath_) {
            known = true;
            iphoneName_ = phone.name;
            iphones_->setCurrentIndex(iphones_->count() - 1);
        }
    }
    if (!known) {
        iphonePath_ = phones.isEmpty() ? QString() : phones.first().path;
        iphoneName_ = phones.isEmpty() ? QString() : phones.first().name;
    }
    iphones_->setVisible(phones.size() > 1 && iphoneOn_->isChecked());
}

void NotificationsPage::applyIphone() {
    saveIphone();
    if (iphoneOn_->isChecked() && !iphonePath_.isEmpty()) {
        ancs_->start(iphonePath_, iphoneName_);
    } else {
        ancs_->stop();
        iphoneCleared();
    }
    showIphoneStatus();
}

void NotificationsPage::saveIphone() {
    QFile file(iphoneFile_);
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(((iphoneOn_->isChecked() ? "on\n" : "off\n") + iphonePath_ + "\n" + iphoneName_ + "\n").toUtf8());
    }
}

void NotificationsPage::showIphoneStatus() {
    QString text;
    if (!iphoneOn_->isChecked()) {
        text = L::t("Off. Turn it on to see the iPhone's notifications here.");
    } else if (iphonePath_.isEmpty()) {
        text = L::t("No paired iPhone. Pair it in Settings › Bluetooth of this PC; Nexus takes it up by itself.");
    } else {
        text = ancs_->statusValue().isEmpty() ? L::t(ancs_->status()) : L::f(ancs_->status(), ancs_->statusValue());
    }
    if (!iphoneNote_.isEmpty()) {
        text += "\n" + L::t(iphoneNote_);
    }
    iphoneStatus_->setText(text);
}

void NotificationsPage::iphonePosted(const IphoneNotification& item) {
    if (!iphoneAllowed()) {
        return;
    }
    const bool fresh = !iphoneItems_.contains(item.uid);
    iphoneItems_.insert(item.uid, item);
    PhoneNotification row;
    row.id = iphoneId(item.uid);
    row.peer = iphoneName_.toStdString();
    row.app = item.app;
    row.title = item.heading();
    row.body = item.body();
    row.time = item.time;
    list_.post(row);
    // What was on the iPhone before the connection does not pop up. What it delivers silently (a Focus
    // is on) does: otherwise it was seen only inside Nexus.
    if (fresh && !item.preExisting) {
        iphonePublished_.insert(item.uid);
        QJsonObject message;
        message.insert("feature", "notifications");
        message.insert("kind", "post");
        message.insert("id", QString::fromStdString(row.id));
        message.insert("app", QString::fromStdString(row.app));
        message.insert("title", QString::fromStdString(row.title));
        message.insert("body", QString::fromStdString(row.body));
        message.insert("time", static_cast<qint64>(row.time));
        message.insert("reply", false);
        if (auto* core = session_->core()) {
            core->webPublishPhoneNotification(iphoneDeviceId().toStdString(), QString::fromUtf8(QJsonDocument(message).toJson(QJsonDocument::Compact)).toStdString());
        }
        arrived(iphonePath_ + "\n" + QString::number(item.uid), row, item.call);
        if (!detail_->isVisible()) {
            emit unreadChanged(++unread_);
        }
    }
    fill();
}

void NotificationsPage::iphoneRemoved(quint32 uid) {
    iphoneItems_.remove(uid);
    if (iphonePublished_.remove(uid)) {
        QJsonObject message;
        message.insert("feature", "notifications");
        message.insert("kind", "dismiss");
        message.insert("id", QString::fromStdString(iphoneId(uid)));
        if (auto* core = session_->core()) {
            core->webPublishPhoneNotification(iphoneDeviceId().toStdString(), QString::fromUtf8(QJsonDocument(message).toJson(QJsonDocument::Compact)).toStdString());
        }
    }
    if (list_.dismiss(iphoneId(uid), iphoneName_.toStdString())) {
        notify::close(shown_.take(iphonePath_ + "\n" + QString::number(uid)));
        fill();
    }
}

// The iPhone numbers its notifications anew after a reconnect, so the old ones go.
void NotificationsPage::iphoneCleared() {
    if (!iphonePublished_.isEmpty()) {
        const QString deviceId = iphoneDeviceId();
        for (const quint32 uid : iphonePublished_) {
            QJsonObject message;
            message.insert("feature", "notifications");
            message.insert("kind", "dismiss");
            message.insert("id", QString::fromStdString(iphoneId(uid)));
            if (auto* core = session_->core()) {
                core->webPublishPhoneNotification(deviceId.toStdString(), QString::fromUtf8(QJsonDocument(message).toJson(QJsonDocument::Compact)).toStdString());
            }
        }
        iphonePublished_.clear();
    }
    iphoneItems_.clear();
    if (list_.dropPrefix("ancs-")) {
        fill();
    }
}

std::optional<std::string> NotificationsPage::codeOf(const PhoneNotification& item, bool call) {
    if (call) {
        return std::nullopt;
    }
    auto code = oneTimeCode(item.body);
    return code ? code : oneTimeCode(item.title);
}

void NotificationsPage::arrived(const QString& key, const PhoneNotification& item, bool call) {
    const auto code = codeOf(item, call);
    // The code is ready to paste before the notification is read.
    if (code && copyCodes_->isChecked()) {
        codeClipboard_->copy(QString::fromStdString(*code), true);
    }
    popup(key, item, code);
}

void NotificationsPage::popup(const QString& key, const PhoneNotification& item, const std::optional<std::string>& code) {
    if (!popups_->isChecked()) {
        return;
    }
    const QString app = QString::fromStdString(item.app);
    const QString peer = QString::fromStdString(item.peer);
    const QString caption = app.isEmpty() ? peer : app + " · " + peer;
    const QString title = QString::fromStdString(item.title);
    const QString body = QString::fromStdString(item.body);
    const quint32 earlier = shown_.value(key);
    if (!code) {
        codes_.remove(earlier);
        shown_.insert(key, notify::show(title, body.isEmpty() ? caption : body + "\n" + caption, earlier));
        return;
    }
    // A message with a code shows the code as its title, the way the Mac and Windows do.
    const QString digits = QString::fromStdString(*code);
    const QString source = title.isEmpty() ? caption : title + " · " + caption;
    QStringList actions;
    // Paste types the code with GNOME's remote desktop, which starts without a dialog only there.
    if (typer_->mutterAvailable()) {
        actions << "paste" << L::t("Paste");
    }
    actions << "copy" << L::t("Copy");
    codes_.remove(earlier);
    const quint32 id = notify::show(L::f("Code %@", digits), body.isEmpty() ? source : body + "\n" + source, earlier, actions);
    shown_.insert(key, id);
    if (id != 0) {
        codes_.insert(id, digits);
    }
}

void NotificationsPage::actionInvoked(uint id, const QString& key) {
    const auto found = codes_.constFind(id);
    if (found == codes_.constEnd()) {
        return;
    }
    const QString code = *found;
    // The code always goes to the clipboard; Paste also types it.
    codeClipboard_->copy(code, false);
    if (key == "paste") {
        paste(code);
    }
}

void NotificationsPage::notificationClosed(uint id, uint) {
    codes_.remove(id);
}

void NotificationsPage::paste(const QString& code) {
    // Into Nexus's own window the code is only copied, like on Windows.
    if (QGuiApplication::applicationState() == Qt::ApplicationActive || !typer_->mutterAvailable()) {
        return;
    }
    typer_->start(false, [this, code](bool ok, const QString&) {
        if (!ok) {
            return;
        }
        // The notification closes first and the keyboard goes back to the window that had it.
        QTimer::singleShot(350, this, [this, code] {
            for (const QChar letter : code) {
                if (letter.isDigit()) {
                    const quint32 keysym = 0x30 + static_cast<quint32>(letter.digitValue());
                    typer_->keysym(keysym, true);
                    typer_->keysym(keysym, false);
                }
            }
            // GNOME shows that the PC is controlled while the session is open, so it closes soon.
            typerStop_->start(1500);
        });
    });
}

bool NotificationsPage::iphoneConnected() const {
    return ancs_->connected();
}

QString NotificationsPage::iphoneDevicePath() const {
    return ancs_->path();
}

void NotificationsPage::addGroup(const QString& title, QWidget* group) {
    groups_->addWidget(sectionTitle(title));
    groups_->addWidget(group);
}

void NotificationsPage::shown() {
    if (unread_ != 0) {
        unread_ = 0;
        emit unreadChanged(0);
    }
    render();
}

void NotificationsPage::lookForIphone() {
    if (!iphoneOn_->isChecked() || ancs_->connected()) {
        return;
    }
    const QString old = iphonePath_;
    listIphones();
    if (iphonePath_ != old) {
        iphoneNote_.clear();
        applyIphone();
    }
}

void NotificationsPage::say(const QString& text, bool brief) {
    note_->setText(text);
    note_->setVisible(!text.isEmpty());
    noteTimer_->stop();
    if (brief) {
        // The line only confirms the send, so it goes away by itself.
        noteTimer_->start(3000);
    }
}

void NotificationsPage::sendReply(const PhoneNotification& item, const QString& text) {
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty() || item.peerId.empty()) {
        return;
    }
    QJsonObject message = wire::body("notifications", "reply");
    message.insert("id", QString::fromStdString(item.id));
    message.insert("text", wire::cut(trimmed, 4096));
    if (!session_->sendFeature(QString::fromStdString(item.peerId), wire::encode(message))) {
        say(L::f("%@ did not take it. Open Nexus there and try again.", QString::fromStdString(item.peer)), false);
        return;
    }
    replying_.clear();
    draft_.clear();
    say(L::t("Reply sent."), true);
    fill();
}

QString NotificationsPage::iphoneDeviceId() const {
    QString match;
    int iphones = 0;
    QString only;
    for (const auto& record : session_->trusted()) {
        if (record.trust != 1 || record.platform != "ios") {
            continue;
        }
        ++iphones;
        only = QString::fromStdString(record.id);
        if (QString::fromStdString(record.name) == iphoneName_) {
            match = only;
        }
    }
    return !match.isEmpty() ? match : iphones == 1 ? only : QString();
}

// The Bluetooth iPhone is matched to a confirmed iPhone by name, or is the only one, as on Windows.
bool NotificationsPage::iphoneAllowed() const {
    const QString id = iphoneDeviceId();
    return id.isEmpty() || session_->allows(DevicePermissions::Kind::Notifications, id);
}

void NotificationsPage::receive(const QString& peerId, const QString& json) {
    // A phone whose page turned its notifications off is not shown here.
    if (!session_->allows(DevicePermissions::Kind::Notifications, peerId)) {
        return;
    }
    const QJsonObject message = wire::parse(json);
    const QString kind = message.value("kind").toString();
    if (kind == "error") {
        // The phone could not pass a reply on; its reason is English and is shown translated.
        const QString reason = message.value("reason").toString();
        if (!reason.isEmpty()) {
            say(L::t(reason), false);
        }
        return;
    }
    const Device* device = session_->device(peerId);
    const std::string peer = device != nullptr ? device->name : std::string("Phone");
    const QString key = peerId + "\n" + message.value("id").toString();
    if (kind == "dismiss") {
        // Read or cleared on the phone: its desktop notification goes, the list keeps it until Clear.
        list_.forgetReply(message.value("id").toString().toStdString(), peer);
        notify::close(shown_.take(key));
        if (replying_ == key) {
            replying_.clear();
            draft_.clear();
        }
        fill();
        return;
    }
    if (kind != "post") {
        return;
    }
    PhoneNotification item;
    item.id = message.value("id").toString().toStdString();
    item.peer = peer;
    item.app = message.value("app").toString().left(128).toStdString();
    item.title = message.value("title").toString().left(256).toStdString();
    item.body = message.value("body").toString().left(4096).toStdString();
    item.time = static_cast<std::uint64_t>(message.value("time").toDouble());
    item.peerId = peerId.toStdString();
    item.reply = message.value("reply").toBool();
    // The same message posted again only updates its entry, without a second desktop notification.
    if (list_.post(item)) {
        arrived(key, item, false);
        if (!detail_->isVisible()) {
            emit unreadChanged(++unread_);
        }
    }
    fill();
}

void NotificationsPage::fill() {
    clearLayout(items_);
    clear_->setVisible(!list_.items().empty());
    if (list_.items().empty()) {
        items_->addWidget(noteLabel("Nothing yet."));
        return;
    }
    for (const auto& item : list_.items()) {
        const QString app = QString::fromStdString(item.app);
        const QString peer = QString::fromStdString(item.peer);
        const QString when = QLocale().toString(QDateTime::fromSecsSinceEpoch(static_cast<qint64>(item.time)), QLocale::ShortFormat);
        QString caption = (app.isEmpty() ? peer : app + " · " + peer) + " · " + when;
        const QString body = QString::fromStdString(item.body);
        if (!body.isEmpty()) {
            caption = (body.size() > 400 ? body.left(400) + "…" : body) + "\n" + caption;
        }
        std::vector<QPushButton*> actions;
        // An iPhone's notification comes with the actions the iPhone offers for it.
        const quint32 uid = item.id.compare(0, 5, "ancs-") == 0 ? static_cast<quint32>(std::strtoul(item.id.c_str() + 5, nullptr, 10)) : 0;
        const auto iphone = item.id.compare(0, 5, "ancs-") == 0 ? iphoneItems_.constFind(uid) : iphoneItems_.constEnd();
        if (iphone != iphoneItems_.constEnd()) {
            for (const bool positive : {true, false}) {
                const QString text = QString::fromStdString(positive ? iphone->positive : iphone->negative);
                if (text.isEmpty()) {
                    continue;
                }
                auto* act = positive ? accentButton(text) : button(text);
                connect(act, &QPushButton::clicked, this, [this, uid, positive] {
                    iphoneNote_.clear();
                    showIphoneStatus();
                    ancs_->perform(uid, positive);
                });
                actions.push_back(act);
            }
        }
        const bool call = iphone != iphoneItems_.constEnd() && iphone->call;
        const auto code = codeOf(item, call);
        if (code) {
            const QString digits = QString::fromStdString(*code);
            auto* copy = accentButton(L::f("Copy %@", digits));
            connect(copy, &QPushButton::clicked, this, [this, digits] { codeClipboard_->copy(digits, false); });
            actions.push_back(copy);
        }
        // A message whose Android app takes a typed answer: the text goes back to the phone.
        const QString key = QString::fromStdString(item.peerId + "\n" + item.id);
        const bool canReply = item.reply && !item.peerId.empty();
        if (canReply && replying_ != key) {
            auto* reply = button("Reply");
            connect(reply, &QPushButton::clicked, this, [this, key] {
                replying_ = key;
                draft_.clear();
                fill();
            });
            actions.push_back(reply);
        }
        items_->addWidget(card(QString::fromStdString(item.title), caption, actions));
        if (canReply && replying_ == key) {
            auto* row = new QWidget;
            auto* line = new QHBoxLayout(row);
            line->setContentsMargins(0, 0, 0, 0);
            auto* field = new QLineEdit(row);
            field->setPlaceholderText(L::t("Message"));
            field->setText(draft_);
            auto* send = accentButton("Send", row);
            send->setEnabled(!draft_.trimmed().isEmpty());
            auto* cancel = button("Cancel", row);
            line->addWidget(field, 1);
            line->addWidget(send);
            line->addWidget(cancel);
            items_->addWidget(row);
            const PhoneNotification target = item;
            connect(field, &QLineEdit::textChanged, this, [this, send](const QString& text) {
                draft_ = text;
                send->setEnabled(!text.trimmed().isEmpty());
            });
            connect(field, &QLineEdit::returnPressed, this, [this, target, field] { sendReply(target, field->text()); });
            connect(send, &QPushButton::clicked, this, [this, target, field] { sendReply(target, field->text()); });
            connect(cancel, &QPushButton::clicked, this, [this] {
                replying_.clear();
                draft_.clear();
                fill();
            });
            field->setFocus();
        }
    }
}

void NotificationsPage::render() {
    QStringList names;
    for (const auto* phone : session_->peers("notifications", true)) {
        if (phone->platform == "android") {
            names << QString::fromStdString(phone->name);
        }
    }
    const QString text = names.isEmpty() ? L::t("No trusted Android phone is nearby.") : L::f("Nearby: %@", names.join(", "));
    if (text != nearbyText_) {
        nearbyText_ = text;
        nearby_->setText(text);
    }
}

}
