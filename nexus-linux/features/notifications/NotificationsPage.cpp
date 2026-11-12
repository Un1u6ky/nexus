#include "NotificationsPage.hpp"

#include "AncsClient.hpp"
#include "DesktopNotify.hpp"
#include "FeatureWire.hpp"
#include "L.hpp"
#include "Session.hpp"
#include "ui/Ui.hpp"

#include <QClipboard>
#include <QComboBox>
#include <QDateTime>
#include <QFile>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QLabel>
#include <QPushButton>
#include <QScrollArea>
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
    column->addWidget(pageTitle("Notifications"));
    column->addWidget(noteLabel("Notifications of your phones show here and as desktop notifications: messages, calls, and the apps. A code from a text message comes with Copy. An iPhone sends them over Bluetooth, an Android phone through Nexus."));
    popups_ = new Switch;
    bool on = true;
    QFile saved(file_);
    if (saved.open(QIODevice::ReadOnly)) {
        on = QString::fromUtf8(saved.readAll()).trimmed() != "off";
    }
    popups_->setChecked(on);
    column->addWidget(settingRow("Show as desktop notifications", "A new notification from the phone also pops up on this PC.", popups_));

    QFrame* how = nullptr;
    auto* howColumn = cardColumn(how);
    auto* howTitle = label("Notifications of an Android phone", how);
    QFont bold = howTitle->font();
    bold.setWeight(QFont::DemiBold);
    howTitle->setFont(bold);
    howColumn->addWidget(howTitle);
    howColumn->addWidget(noteLabel("On the Android phone, open Nexus › Settings › Share from this phone, turn on Notifications, and allow notification access. Messages, incoming calls, and app notifications then come here while the phone and this PC are on the same network. Nexus has to run on the phone; turn on background work in its settings to keep them coming while it is closed.", how));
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
    iphoneColumn->addWidget(noteLabel("An iPhone gives its notifications over Bluetooth. Pair the iPhone in Settings › Bluetooth of this PC, turn this on, and allow notifications on the iPhone when it asks. They come while the iPhone is near this PC, also when Nexus is closed on it, and a call comes with Answer and Decline.", iphone));
    iphones_ = new QComboBox(iphone);
    iphones_->setVisible(false);
    iphoneColumn->addWidget(iphones_);
    iphoneStatus_ = noteLabel("", iphone);
    iphoneColumn->addWidget(iphoneStatus_);
    column->addWidget(iphone);
    ancs_ = new AncsClient(this);

    auto* header = new QHBoxLayout;
    header->addWidget(sectionTitle("On this PC"), 1);
    clear_ = button("Clear");
    header->addWidget(clear_, 0, Qt::AlignBottom);
    column->addLayout(header);
    auto* host = new QWidget;
    items_ = new QVBoxLayout(host);
    items_->setContentsMargins(0, 0, 0, 0);
    items_->setSpacing(8);
    column->addWidget(host);
    column->addStretch();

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
        text = L::t("No paired iPhone. Pair it in Settings › Bluetooth of this PC, then turn this on again.");
    } else {
        text = ancs_->statusValue().isEmpty() ? L::t(ancs_->status()) : L::f(ancs_->status(), ancs_->statusValue());
    }
    if (!iphoneNote_.isEmpty()) {
        text += "\n" + L::t(iphoneNote_);
    }
    iphoneStatus_->setText(text);
}

void NotificationsPage::iphonePosted(const IphoneNotification& item) {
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
    // What was on the iPhone before the connection, and what it shows silently, does not pop up.
    if (fresh && !item.silent && !item.preExisting) {
        popup(iphonePath_ + "\n" + QString::number(item.uid), row);
        if (!detail_->isVisible()) {
            emit unreadChanged(++unread_);
        }
    }
    fill();
}

void NotificationsPage::iphoneRemoved(quint32 uid) {
    iphoneItems_.remove(uid);
    if (list_.dismiss(iphoneId(uid), iphoneName_.toStdString())) {
        notify::close(shown_.take(iphonePath_ + "\n" + QString::number(uid)));
        fill();
    }
}

// The iPhone numbers its notifications anew after a reconnect, so the old ones go.
void NotificationsPage::iphoneCleared() {
    iphoneItems_.clear();
    if (list_.dropPrefix("ancs-")) {
        fill();
    }
}

void NotificationsPage::popup(const QString& key, const PhoneNotification& item) {
    if (!popups_->isChecked()) {
        return;
    }
    const QString app = QString::fromStdString(item.app);
    const QString peer = QString::fromStdString(item.peer);
    const QString caption = app.isEmpty() ? peer : app + " · " + peer;
    const QString body = QString::fromStdString(item.body);
    shown_.insert(key, notify::show(QString::fromStdString(item.title), body.isEmpty() ? caption : body + "\n" + caption, shown_.value(key)));
}

bool NotificationsPage::iphoneConnected() const {
    return ancs_->connected();
}

void NotificationsPage::shown() {
    if (unread_ != 0) {
        unread_ = 0;
        emit unreadChanged(0);
    }
    render();
}

void NotificationsPage::receive(const QString& peerId, const QString& json) {
    const QJsonObject message = wire::parse(json);
    const QString kind = message.value("kind").toString();
    const Device* device = session_->device(peerId);
    const std::string peer = device != nullptr ? device->name : std::string("Phone");
    const QString key = peerId + "\n" + message.value("id").toString();
    if (kind == "dismiss") {
        if (list_.dismiss(message.value("id").toString().toStdString(), peer)) {
            notify::close(shown_.take(key));
            fill();
        }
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
    list_.post(item);
    popup(key, item);
    if (!detail_->isVisible()) {
        emit unreadChanged(++unread_);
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
        const auto code = call ? std::nullopt : oneTimeCode(item.body).has_value() ? oneTimeCode(item.body) : oneTimeCode(item.title);
        if (code) {
            const QString digits = QString::fromStdString(*code);
            auto* copy = accentButton(L::f("Copy %@", digits));
            connect(copy, &QPushButton::clicked, this, [digits] { QGuiApplication::clipboard()->setText(digits); });
            actions.push_back(copy);
        }
        items_->addWidget(card(QString::fromStdString(item.title), caption, actions));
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
