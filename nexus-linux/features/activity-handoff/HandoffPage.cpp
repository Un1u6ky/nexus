#include "HandoffPage.hpp"
#include "SystemClipboard.hpp"

#include "DesktopNotify.hpp"
#include "FeatureWire.hpp"
#include "HandoffLink.hpp"
#include "L.hpp"
#include "Session.hpp"
#include "ui/Ui.hpp"

#include <QClipboard>
#include <QDesktopServices>
#include <QFile>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QLabel>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QSaveFile>
#include <QScrollArea>
#include <QUrl>
#include <QVBoxLayout>

namespace nexus {
namespace {

// The last links and texts, newest first: five, as on the Mac, Windows, the iPhone, and Android.
constexpr int kHistory = 5;

}

HandoffPage::HandoffPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    file_ = session_->dataDir() + "/handoff.json";

    QScrollArea* scroll = nullptr;
    auto* column = scrollColumn(scroll, parent);
    detail_ = scroll;
    column->addWidget(noteLabel("Send a link or a piece of text to another device. A link opens there, any other text lands on its clipboard."));

    QFrame* compose = nullptr;
    auto* composeColumn = cardColumn(compose);
    target_ = label("");
    // One line: a word-wrapped label left room above and below it until the first send laid the card out again.
    target_->setWordWrap(false);
    QFont bold = target_->font();
    bold.setWeight(QFont::DemiBold);
    target_->setFont(bold);
    composeColumn->addWidget(target_);
    draft_ = new QPlainTextEdit(compose);
    draft_->setPlaceholderText(L::t("A link or text"));
    draft_->setFixedHeight(84);
    draft_->setTabChangesFocus(true);
    composeColumn->addWidget(draft_);
    auto* buttons = new QHBoxLayout;
    sendButton_ = accentButton("Send");
    auto* paste = button("Paste");
    buttons->addWidget(sendButton_);
    buttons->addWidget(paste);
    buttons->addStretch();
    composeColumn->addLayout(buttons);
    status_ = noteLabel("");
    status_->hide();
    composeColumn->addWidget(status_);
    // As tall as what is in it: given more, the card spread its rows apart until the first send laid it out again.
    compose->setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Fixed);
    column->addWidget(compose);

    openLinks_ = new Switch;
    column->addWidget(settingRow("Open links right away", "When this is off, a link that arrives is copied instead of opened.", openLinks_));

    auto* recentHeader = new QHBoxLayout;
    recentHeader->addWidget(sectionTitle("Recent"));
    recentHeader->addStretch();
    clearHistory_ = button("Clear all");
    recentHeader->addWidget(clearHistory_);
    column->addLayout(recentHeader);
    connect(clearHistory_, &QPushButton::clicked, this, [this] {
        items_.clear();
        save();
        fillHistory();
    });
    auto* historyHost = new QWidget;
    history_ = new QVBoxLayout(historyHost);
    history_->setContentsMargins(0, 0, 0, 0);
    history_->setSpacing(8);
    column->addWidget(historyHost);
    column->addStretch();

    load();
    openLinks_->setChecked(opens_);
    connect(openLinks_, &Switch::toggled, this, [this](bool on) {
        opens_ = on;
        save();
    });
    connect(sendButton_, &QPushButton::clicked, this, &HandoffPage::send);
    connect(paste, &QPushButton::clicked, this, [this] {
        const QString text = SystemClipboard::instance()->text();
        if (!text.trimmed().isEmpty()) {
            draft_->setPlainText(text.trimmed());
        }
    });
    connect(draft_, &QPlainTextEdit::textChanged, this, &HandoffPage::render);
    connect(session_, &Session::featureArrived, this, [this](const QString& peerId, const QString& feature, const QString& json) {
        if (feature == "handoff") {
            receive(peerId, json);
        }
    });
    fillHistory();
}

void HandoffPage::send() {
    const QString typed = draft_->toPlainText().trimmed();
    const Device* device = session_->device(selected_);
    if (typed.isEmpty() || device == nullptr) {
        return;
    }
    QJsonObject message = wire::body("handoff", "open");
    const auto link = handoffLink(typed.toStdString());
    if (link) {
        message.insert("url", QString::fromStdString(*link));
    } else {
        message.insert("text", wire::cut(typed, 60000));
    }
    const QString name = QString::fromStdString(device->name);
    if (!session_->sendFeature(selected_, wire::encode(message))) {
        status_->setText(L::f("%@ did not take it. Open Nexus there and try again.", name));
        status_->show();
        return;
    }
    remember({name, false, link ? QString::fromStdString(*link) : typed, link.has_value(), QDateTime::currentDateTime()});
    draft_->clear();
    status_->setText(L::f("Sent to %@.", name));
    status_->show();
}

void HandoffPage::receive(const QString& peerId, const QString& json) {
    const QJsonObject message = wire::parse(json);
    if (message.value("kind").toString() != "open") {
        return;
    }
    const Device* device = session_->device(peerId);
    const QString sender = device != nullptr ? QString::fromStdString(device->name) : L::t("Device");
    const QString url = message.value("url").toString();
    const QString text = message.value("text").toString();
    if (!url.isEmpty() && handoffOpens(url.toStdString())) {
        remember({sender, true, url, true, QDateTime::currentDateTime()});
        // A device whose page turned links off has them put on the clipboard instead.
        if (opens_ && session_->allows(DevicePermissions::Kind::Links, peerId)) {
            QDesktopServices::openUrl(QUrl(url));
            notify::show(L::f("Link from %@", sender), url);
        } else {
            SystemClipboard::instance()->setText(url);
            notify::show(L::f("Link from %@", sender), L::t("The link is on the clipboard."));
        }
    } else if (!text.isEmpty()) {
        remember({sender, true, text, false, QDateTime::currentDateTime()});
        SystemClipboard::instance()->setText(text);
        notify::show(L::f("Text from %@", sender), L::t("The text is on the clipboard."));
    }
}

void HandoffPage::remember(Item item) {
    items_.insert(items_.begin(), std::move(item));
    if (items_.size() > kHistory) {
        items_.resize(kHistory);
    }
    save();
    fillHistory();
}

void HandoffPage::load() {
    QFile file(file_);
    if (!file.open(QIODevice::ReadOnly)) {
        return;
    }
    const QJsonObject saved = QJsonDocument::fromJson(file.readAll()).object();
    opens_ = saved.value("openLinks").toBool(true);
    for (const auto& value : saved.value("history").toArray()) {
        const QJsonObject entry = value.toObject();
        Item item;
        item.peer = entry.value("peer").toString();
        item.incoming = entry.value("incoming").toBool();
        item.shown = entry.value("shown").toString();
        item.link = entry.value("link").toBool();
        item.date = QDateTime::fromSecsSinceEpoch(static_cast<qint64>(entry.value("date").toDouble()));
        if (!item.shown.isEmpty() && static_cast<int>(items_.size()) < kHistory) {
            items_.push_back(item);
        }
    }
}

void HandoffPage::save() const {
    QJsonArray history;
    for (const auto& item : items_) {
        history.append(QJsonObject{{"peer", item.peer}, {"incoming", item.incoming}, {"shown", item.shown}, {"link", item.link}, {"date", static_cast<double>(item.date.toSecsSinceEpoch())}});
    }
    QSaveFile file(file_);
    const auto data = QJsonDocument(QJsonObject{{"openLinks", opens_}, {"history", history}}).toJson(QJsonDocument::Compact);
    if (file.open(QIODevice::WriteOnly) && file.write(data) == data.size()) {
        file.commit();
    }
}

void HandoffPage::fillHistory() {
    clearHistory_->setEnabled(!items_.empty());
    clearLayout(history_);
    if (items_.empty()) {
        history_->addWidget(noteLabel("Nothing sent or received yet."));
        return;
    }
    for (std::size_t index = 0; index < items_.size(); ++index) {
        const auto& item = items_[index];
        const QString when = QLocale().toString(item.date, QLocale::ShortFormat);
        const QString caption = item.incoming ? L::f("From %@ · %@", item.peer, when) : L::f("To %@ · %@", item.peer, when);
        const QString shown = item.shown.size() > 140 ? item.shown.left(140) + "…" : item.shown;
        std::vector<QPushButton*> actions;
        const QString full = item.shown;
        if (const auto link = handoffLink(full.toStdString())) {
            auto* open = button("Open");
            const QUrl url(QString::fromStdString(*link));
            connect(open, &QPushButton::clicked, this, [url] { QDesktopServices::openUrl(url); });
            actions.push_back(open);
        }
        auto* copy = button("Copy");
        connect(copy, &QPushButton::clicked, this, [full] { SystemClipboard::instance()->setText(full); });
        actions.push_back(copy);
        auto* remove = button("Delete");
        connect(remove, &QPushButton::clicked, this, [this, index] {
            if (index >= items_.size()) return;
            items_.erase(items_.begin() + index);
            save();
            fillHistory();
        });
        actions.push_back(remove);
        history_->addWidget(card(shown, caption, actions));
    }
}

void HandoffPage::render() {
    std::vector<ListRow> rows;
    for (const auto* device : session_->peers("handoff")) {
        rows.push_back({QString::fromStdString(device->id), QString::fromStdString(device->name), "Online", QString::fromStdString(presentationPlatform(device->platform, device->capabilities))});
    }
    std::sort(rows.begin(), rows.end(), [](const ListRow& a, const ListRow& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });
    const bool reachable = std::any_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; });
    const Device* device = reachable ? session_->device(selected_) : nullptr;
    const Device* chosen = session_->device(selected_);
    target_->setText(device != nullptr ? L::f("Open on %@", QString::fromStdString(device->name))
            : chosen != nullptr ? L::f("%@ is not on this network.", QString::fromStdString(chosen->name))
                                : L::t("No trusted device with Activity handoff is on this network."));
    sendButton_->setEnabled(device != nullptr && !draft_->toPlainText().trimmed().isEmpty());
}

}
