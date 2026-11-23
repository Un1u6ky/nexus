#include "ContactsPage.hpp"
#include "SystemClipboard.hpp"

#include "FeatureWire.hpp"
#include "L.hpp"
#include "PhoneRows.hpp"

#include <QClipboard>
#include <QFile>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QTimer>
#include <QToolButton>
#include <QVBoxLayout>

namespace nexus {
namespace {

QJsonArray labelled(const std::vector<std::pair<std::string, std::string>>& values) {
    QJsonArray array;
    for (const auto& [label, value] : values) {
        array.append(QJsonObject{{"label", QString::fromStdString(label)}, {"value", QString::fromStdString(value)}});
    }
    return array;
}

std::vector<std::pair<std::string, std::string>> labelled(const QJsonArray& array) {
    std::vector<std::pair<std::string, std::string>> values;
    for (const auto& value : array) {
        const QJsonObject entry = value.toObject();
        values.emplace_back(entry.value("label").toString().toStdString(), entry.value("value").toString().toStdString());
    }
    return values;
}

Contact contactOf(const QJsonObject& entry) {
    Contact contact;
    contact.id = entry.value("id").toString().toStdString();
    contact.name = entry.value("name").toString().toStdString();
    contact.org = entry.value("org").toString().toStdString();
    contact.phones = labelled(entry.value("phones").toArray());
    contact.emails = labelled(entry.value("emails").toArray());
    return contact;
}

QString explain(const QString& reason) {
    if (reason == "disabled") return "Contacts are not shared on the phone. Turn on Contacts in Nexus on the phone, under Settings › Share from this phone.";
    if (reason == "denied") return "The phone has no access to Contacts. Allow it on an iPhone in Settings › Nexus › Contacts, on Android in Settings › Apps › Nexus › Permissions.";
    return reason;
}

}

ContactsPage::ContactsPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    phones_ = new DeviceListWidget(side_);
    sideColumn->addWidget(phones_, 1);

    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(10);
    auto* header = new QHBoxLayout;
    header->addWidget(pageTitle("Contacts", detail_), 1);
    auto* refresh = iconButton(Glyph::Refresh, "Refresh", detail_);
    header->addWidget(refresh);
    column->addLayout(header);
    search_ = new QLineEdit(detail_);
    search_->setPlaceholderText(L::t("Search"));
    search_->setClearButtonEnabled(true);
    search_->setMaximumWidth(420);
    column->addWidget(search_);
    status_ = noteLabel("", detail_);
    column->addWidget(status_);
    list_ = new DeviceListWidget(detail_);
    column->addWidget(list_, 1);
    cardColumn_ = cardColumn(card_, detail_);
    card_->hide();
    column->addWidget(card_);

    readCache();
    connect(phones_, &DeviceListWidget::picked, this, [this](const QString& id) {
        selected_ = id;
        load();
    });
    connect(refresh, &QToolButton::clicked, this, &ContactsPage::load);
    connect(search_, &QLineEdit::textChanged, this, &ContactsPage::fill);
    connect(list_, &DeviceListWidget::picked, this, &ContactsPage::showContact);
    connect(session_, &Session::featureArrived, this, [this](const QString& peerId, const QString& feature, const QString& json) {
        if (feature == "contacts") {
            receive(peerId, json);
        }
    });
    fill();
}

void ContactsPage::shown() {
    render();
    if (!selected_.isEmpty() && (phone_ != selected_ || items_.empty()) && !loading_) {
        load();
    }
}

void ContactsPage::load() {
    if (selected_.isEmpty()) {
        return;
    }
    // Another phone's list must not stay on screen as if it were this one's.
    if (phone_ != selected_) {
        items_.clear();
        updated_ = {};
        picked_.clear();
    }
    phone_ = selected_;
    incoming_.clear();
    statusText_.clear();
    ask(0);
}

void ContactsPage::ask(int offset) {
    QJsonObject message = wire::body("contacts", "list");
    const QString id = wire::requestId();
    message.insert("requestId", id);
    message.insert("offset", offset);
    message.insert("limit", 200);
    request_ = id;
    loading_ = true;
    session_->sendFeature(phone_, wire::encode(message));
    fill();
    QTimer::singleShot(8000, this, [this, id] {
        if (request_ != id || !loading_) {
            return;
        }
        loading_ = false;
        statusText_ = "The phone did not answer. Open Nexus on the phone and keep it on screen.";
        fill();
    });
}

void ContactsPage::receive(const QString& peerId, const QString& json) {
    const QJsonObject message = wire::parse(json);
    const QString kind = message.value("kind").toString();
    if (kind == "list") {
        session_->sendFeature(peerId, wire::error("contacts", message.value("requestId").toString(), L::t("This PC does not share its contacts.")));
        return;
    }
    if (peerId != phone_) {
        return;
    }
    if (kind == "error") {
        loading_ = false;
        statusText_ = explain(message.value("reason").toString());
        fill();
        return;
    }
    if (kind != "items" || message.value("requestId").toString() != request_) {
        return;
    }
    const QJsonArray page = message.value("items").toArray();
    for (const auto& value : page) {
        incoming_.push_back(contactOf(value.toObject()));
    }
    const int next = message.value("offset").toInt() + page.size();
    if (next < message.value("total").toInt() && !page.isEmpty()) {
        ask(next);
        return;
    }
    loading_ = false;
    items_ = incoming_;
    std::sort(items_.begin(), items_.end(), [](const Contact& left, const Contact& right) {
        return QString::fromStdString(left.name).localeAwareCompare(QString::fromStdString(right.name)) < 0;
    });
    updated_ = QDateTime::currentDateTime();
    statusText_ = items_.empty() ? QString("The phone has no contacts to show.") : QString();
    writeCache();
    fill();
}

void ContactsPage::fill() {
    const auto found = filterContacts(items_, search_->text().toStdString());
    std::vector<ListRow> rows;
    rows.reserve(found.size());
    for (const auto& contact : found) {
        rows.push_back({QString::fromStdString(contact.id), contact.name.empty() ? L::t("No name") : QString::fromStdString(contact.name), QString::fromStdString(contactSummary(contact)), "person"});
    }
    list_->setRows(rows, picked_);
    QString text;
    if (loading_) {
        text = L::t("Loading…");
    } else if (!statusText_.isEmpty()) {
        text = L::t(statusText_);
    } else if (items_.empty()) {
        text = L::t("Open Nexus on a trusted iPhone or Android phone, turn on Contacts in its Settings, then press Refresh.");
    } else if (updated_.isValid()) {
        text = L::f("%lld contacts · updated %@", static_cast<int>(items_.size()), QLocale().toString(updated_, QLocale::ShortFormat));
    }
    status_->setText(text);
    status_->setVisible(!text.isEmpty());
    if (std::none_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == picked_; })) {
        card_->hide();
    }
}

void ContactsPage::showContact(const QString& id) {
    picked_ = id;
    const auto found = std::find_if(items_.begin(), items_.end(), [&](const Contact& contact) { return QString::fromStdString(contact.id) == id; });
    clearLayout(cardColumn_);
    if (found == items_.end()) {
        card_->hide();
        return;
    }
    const QString name = QString::fromStdString(found->name);
    auto* title = sectionTitle(name.isEmpty() ? "No name" : name, card_);
    title->setContentsMargins(0, 0, 0, 0);
    cardColumn_->addWidget(title);
    if (!found->org.empty()) {
        cardColumn_->addWidget(noteLabel(QString::fromStdString(found->org), card_));
    }
    const auto addRow = [this, name](const QString& label, const QString& value, bool phone) {
        auto* row = new QHBoxLayout;
        auto* text = new QLabel(label.isEmpty() ? value : label + " · " + value, card_);
        text->setTextInteractionFlags(Qt::TextSelectableByMouse);
        row->addWidget(text, 1);
        if (phone) {
            auto* call = button("Call", card_);
            connect(call, &QPushButton::clicked, this, [this, value, name] { emit callRequested(value, name); });
            row->addWidget(call);
        }
        auto* copy = button("Copy", card_);
        connect(copy, &QPushButton::clicked, this, [value] { SystemClipboard::instance()->setText(value); });
        row->addWidget(copy);
        cardColumn_->addLayout(row);
    };
    for (const auto& [label, value] : found->phones) {
        addRow(QString::fromStdString(label), QString::fromStdString(value), true);
    }
    for (const auto& [label, value] : found->emails) {
        addRow(QString::fromStdString(label), QString::fromStdString(value), false);
    }
    card_->show();
}

void ContactsPage::readCache() {
    QFile file(session_->dataDir() + "/phone-contacts.json");
    if (!file.open(QIODevice::ReadOnly)) {
        return;
    }
    const QJsonObject saved = QJsonDocument::fromJson(file.readAll()).object();
    phone_ = saved.value("phone").toString();
    updated_ = QDateTime::fromSecsSinceEpoch(static_cast<qint64>(saved.value("updated").toDouble()));
    for (const auto& value : saved.value("items").toArray()) {
        items_.push_back(contactOf(value.toObject()));
    }
    selected_ = phone_;
}

void ContactsPage::writeCache() const {
    QJsonArray items;
    for (const auto& contact : items_) {
        items.append(QJsonObject{
            {"id", QString::fromStdString(contact.id)},
            {"name", QString::fromStdString(contact.name)},
            {"org", QString::fromStdString(contact.org)},
            {"phones", labelled(contact.phones)},
            {"emails", labelled(contact.emails)},
        });
    }
    QFile file(session_->dataDir() + "/phone-contacts.json");
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(QJsonDocument(QJsonObject{{"phone", phone_}, {"updated", static_cast<double>(updated_.toSecsSinceEpoch())}, {"items", items}}).toJson(QJsonDocument::Compact));
    }
}

void ContactsPage::render() {
    const auto rows = phoneRows(session_, {"contacts"});
    // The cached list stays on screen while its phone is away.
    if (std::none_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; }) && !rows.empty()) {
        selected_ = rows.front().id;
    }
    phones_->setRows(rows, selected_);
}

}
