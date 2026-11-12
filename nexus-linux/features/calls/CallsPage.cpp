#include "CallsPage.hpp"

#include "FeatureWire.hpp"
#include "L.hpp"
#include "MessageDraft.hpp"
#include "PhoneNumber.hpp"
#include "PhoneRows.hpp"

#include <QHBoxLayout>
#include <QLabel>
#include <QLineEdit>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QScrollArea>
#include <QVBoxLayout>

namespace nexus {

CallsPage::CallsPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    phones_ = new DeviceListWidget(side_);
    sideColumn->addWidget(phones_, 1);

    QScrollArea* scroll = nullptr;
    auto* column = scrollColumn(scroll, parent);
    detail_ = scroll;
    column->addWidget(pageTitle("Calls & Messages"));
    column->addWidget(noteLabel("The phone shows its own Call prompt or dialer and you tap Call there: Nexus places no call by itself. Phone numbers clicked in other apps can open Nexus too."));
    status_ = noteLabel("");
    status_->hide();
    column->addWidget(status_);

    QFrame* callCard = nullptr;
    auto* callColumn = cardColumn(callCard);
    auto* callTitle = sectionTitle("Call", callCard);
    callTitle->setContentsMargins(0, 0, 0, 0);
    callColumn->addWidget(callTitle);
    auto* callRow = new QHBoxLayout;
    number_ = new QLineEdit(callCard);
    number_->setPlaceholderText(L::t("Phone number"));
    call_ = accentButton("Call", callCard);
    callRow->addWidget(number_, 1);
    callRow->addWidget(call_);
    callColumn->addLayout(callRow);
    column->addWidget(callCard);

    QFrame* messageCard = nullptr;
    auto* messageColumn = cardColumn(messageCard);
    auto* messageTitle = sectionTitle("Message", messageCard);
    messageTitle->setContentsMargins(0, 0, 0, 0);
    messageColumn->addWidget(messageTitle);
    messageColumn->addWidget(noteLabel("The phone opens the message ready to send and you tap Send: Nexus sends no SMS by itself, and on an iPhone no app can read SMS and iMessage.", messageCard));
    to_ = new QLineEdit(messageCard);
    to_->setPlaceholderText(L::t("To: numbers or email addresses, separated by commas"));
    messageColumn->addWidget(to_);
    body_ = new QPlainTextEdit(messageCard);
    body_->setPlaceholderText(L::t("Message"));
    body_->setFixedHeight(96);
    body_->setTabChangesFocus(true);
    messageColumn->addWidget(body_);
    send_ = accentButton("Open on the phone", messageCard);
    messageColumn->addWidget(send_, 0, Qt::AlignLeft);
    column->addWidget(messageCard);

    column->addWidget(sectionTitle("Recent calls"));
    auto* host = new QWidget;
    recent_ = new QVBoxLayout(host);
    recent_->setContentsMargins(0, 0, 0, 0);
    recent_->setSpacing(8);
    column->addWidget(host);
    column->addStretch();

    connect(phones_, &DeviceListWidget::picked, this, [this](const QString& id) {
        selected_ = id;
        render();
    });
    connect(call_, &QPushButton::clicked, this, [this] { dial(number_->text(), {}); });
    connect(number_, &QLineEdit::returnPressed, this, [this] { dial(number_->text(), {}); });
    connect(number_, &QLineEdit::textChanged, this, &CallsPage::render);
    connect(to_, &QLineEdit::textChanged, this, &CallsPage::render);
    connect(body_, &QPlainTextEdit::textChanged, this, &CallsPage::render);
    connect(send_, &QPushButton::clicked, this, &CallsPage::compose);
    connect(session_, &Session::featureArrived, this, &CallsPage::receive);
    fillRecent();
}

void CallsPage::say(const QString& text) {
    status_->setText(text);
    status_->setVisible(!text.isEmpty());
}

bool CallsPage::dial(const QString& number, const QString& name) {
    const auto clean = cleanPhoneNumber(number.toStdString());
    const Device* phone = session_->device(selected_);
    if (!clean) {
        say(L::t("That is not a phone number."));
        return false;
    }
    if (phone == nullptr) {
        say(L::t("No trusted phone is on this network."));
        return false;
    }
    QJsonObject message = wire::body("calls", "dial");
    message.insert("number", QString::fromStdString(*clean));
    if (!name.isEmpty()) {
        message.insert("name", wire::cut(name, 128));
    }
    const QString phoneName = QString::fromStdString(phone->name);
    if (!session_->sendFeature(selected_, wire::encode(message))) {
        say(L::f("%@ did not take it. Open Nexus there and try again.", phoneName));
        return false;
    }
    dialed_.insert(dialed_.begin(), {QString::fromStdString(*clean), name, phoneName, QDateTime::currentDateTime()});
    if (dialed_.size() > 30) {
        dialed_.resize(30);
    }
    number_->clear();
    say(L::f("%@ shows the call. Tap Call on the phone.", phoneName));
    fillRecent();
    return true;
}

void CallsPage::compose() {
    const Device* phone = session_->device(selected_);
    const auto recipients = messageRecipients(to_->text().toStdString());
    const QString text = wire::cut(body_->toPlainText(), 4096);
    if (phone == nullptr || (recipients.empty() && text.isEmpty())) {
        return;
    }
    QJsonArray people;
    for (const auto& recipient : recipients) {
        people.append(QString::fromStdString(recipient));
    }
    QJsonObject message = wire::body("messages", "compose");
    message.insert("recipients", people);
    message.insert("body", text);
    const QString phoneName = QString::fromStdString(phone->name);
    if (!session_->sendFeature(selected_, wire::encode(message))) {
        say(L::f("%@ did not take it. Open Nexus there and try again.", phoneName));
        return;
    }
    body_->clear();
    say(L::f("%@ opens the message. Tap Send on the phone.", phoneName));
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
        }
        return true;
    }
    return false;
}

void CallsPage::receive(const QString& peerId, const QString& feature, const QString& json) {
    if (feature != "calls" && feature != "messages") {
        return;
    }
    const QString kind = wire::parse(json).value("kind").toString();
    if (kind == "error") {
        say(wire::parse(json).value("reason").toString());
    } else if (kind == "dial" || kind == "compose") {
        // Another computer asks this one to call or to write: a Linux computer has no phone line.
        session_->sendFeature(peerId, wire::error(feature, {}, L::t("This PC cannot place calls or send messages. Ask a phone.")));
    }
}

void CallsPage::fillRecent() {
    clearLayout(recent_);
    if (dialed_.empty()) {
        recent_->addWidget(noteLabel("Numbers you call from this PC show up here."));
        return;
    }
    for (const auto& entry : dialed_) {
        auto* again = button("Call Again");
        const QString number = entry.number;
        const QString name = entry.name;
        connect(again, &QPushButton::clicked, this, [this, number, name] { dial(number, name); });
        const QString when = QLocale().toString(entry.date, QLocale::ShortFormat);
        recent_->addWidget(card(entry.name.isEmpty() ? entry.number : entry.name + " · " + entry.number, entry.phone + " · " + when, {again}));
    }
}

void CallsPage::render() {
    const auto rows = phoneRows(session_, {"calls", "messages"});
    keepSelection(rows, selected_);
    phones_->setRows(rows, selected_);
    const bool phone = !selected_.isEmpty();
    call_->setEnabled(phone && !number_->text().trimmed().isEmpty());
    send_->setEnabled(phone && (!to_->text().trimmed().isEmpty() || !body_->toPlainText().trimmed().isEmpty()));
}

}
