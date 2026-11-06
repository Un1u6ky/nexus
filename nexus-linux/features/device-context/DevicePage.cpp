#include "DevicePage.hpp"

#include "Session.hpp"
#include "Uuid.hpp"
#include "ui/Ui.hpp"

#include <QDateTime>
#include <QFile>
#include <QHBoxLayout>
#include <QLabel>
#include <QLocale>
#include <QScrollArea>
#include <QStackedWidget>
#include <QTimer>
#include <QVBoxLayout>

#include <chrono>
#include <thread>

namespace nexus {
namespace {

std::int64_t nowMs() {
    return QDateTime::currentMSecsSinceEpoch();
}

}

DevicePage::DevicePage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    side_ = noteLabel("Model, system, and battery of this PC and of paired devices nearby.", parent);
    side_->setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Maximum);

    auto* scroll = new QScrollArea(parent);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    auto* host = new QWidget(scroll);
    host->setMaximumWidth(640);
    auto* column = new QVBoxLayout(host);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    column->addWidget(pageTitle("Device info", host));
    column->addWidget(noteLabel("Model, system, and battery of this PC and of paired devices nearby.", host));
    auto* cardsHost = new QWidget(host);
    cards_ = new QVBoxLayout(cardsHost);
    cards_->setContentsMargins(0, 0, 0, 0);
    cards_->setSpacing(12);
    column->addWidget(cardsHost);
    column->addStretch();
    auto* holder = new QWidget(scroll);
    auto* align = new QHBoxLayout(holder);
    align->setContentsMargins(0, 0, 0, 0);
    align->addWidget(host);
    align->addStretch();
    scroll->setWidget(holder);
    detail_ = scroll;

    QFile saved(session_->dataDir() + "/device-details.txt");
    if (saved.open(QIODevice::ReadOnly)) {
        details_ = readDetails(saved.readAll().toStdString());
    }
    connect(session_, &Session::deviceStatusRequested, this, &DevicePage::reply);
    connect(session_, &Session::deviceStatus, this, &DevicePage::save);
    auto* timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, &DevicePage::poll);
    timer->start(1000);
}

void DevicePage::shown() {
    pageAsked_ = 0;
    shownKey_.clear();
    poll();
    render();
}

void DevicePage::poll() {
    if (session_->core() == nullptr) {
        return;
    }
    if (details_.empty() && !session_->dataDir().isEmpty()) {
        QFile saved(session_->dataDir() + "/device-details.txt");
        if (saved.open(QIODevice::ReadOnly)) {
            details_ = readDetails(saved.readAll().toStdString());
        }
    }
    const std::int64_t now = nowMs();
    const bool open = detail_->isVisible();
    const bool pageDue = open && (pageAsked_ == 0 || now - pageAsked_ >= 30000);
    if (pageDue) {
        pageAsked_ = now;
    }
    if (!open) {
        pageAsked_ = 0;
    }
    for (const auto& device : session_->devices()) {
        if (device.trust != 1 || !device.online || QString::fromStdString(device.id) == session_->localId() || !sharesDetails(device.capabilities)) {
            continue;
        }
        const auto saved = details_.find(device.id);
        const auto asked = asked_.find(device.id);
        const std::optional<std::int64_t> updated = saved == details_.end() ? std::nullopt : std::optional<std::int64_t>(saved->second.updated);
        const std::optional<std::int64_t> when = asked == asked_.end() ? std::nullopt : std::optional<std::int64_t>(asked->second);
        if (!shouldAsk(updated, when, pageDue, now)) {
            continue;
        }
        asked_[device.id] = now;
        NexusUuid uuid{};
        if (parseUuid(device.id, uuid.bytes)) {
            nexus_request_device_status(session_->core()->raw(), &uuid);
        }
    }
    if (open) {
        render();
    }
}

void DevicePage::reply(const QString& peer) {
    if (session_->core() == nullptr) {
        return;
    }
    const DeviceFacts facts = readDeviceFacts();
    NexusUuid uuid{};
    if (parseUuid(peer.toStdString(), uuid.bytes)) {
        session_->core()->check(nexus_reply_device_status(session_->core()->raw(), &uuid, facts.model.c_str(), facts.systemName.c_str(), facts.percent, facts.state.c_str()));
    }
}

void DevicePage::save(const QString& peer, const QString& model, const QString& system, const QString& state, int percent) {
    DeviceDetail detail;
    detail.model = model.toStdString();
    detail.systemName = system.toStdString();
    detail.percent = percent;
    detail.state = state.isEmpty() ? "none" : state.toStdString();
    detail.updated = nowMs();
    details_[peer.toStdString()] = detail;
    store();
    render();
}

void DevicePage::store() {
    QFile file(session_->dataDir() + "/device-details.txt");
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(QByteArray::fromStdString(writeDetails(details_)));
    }
}

void DevicePage::render() {
    if (!detail_->isVisible()) {
        return;
    }
    const DeviceFacts local = readDeviceFacts();
    struct Card {
        QString title;
        QString caption;
        QString platform;
    };
    std::vector<Card> cards;
    cards.push_back({"This PC", QString::fromStdString(local.model + "\n" + local.systemName + "\n" + batteryLine(local.percent, local.state)), "linux"});
    for (const auto& device : session_->devices()) {
        if (device.trust != 1 || QString::fromStdString(device.id) == session_->localId()) {
            continue;
        }
        const auto saved = details_.find(device.id);
        QString caption;
        if (saved != details_.end()) {
            const auto& detail = saved->second;
            const QString time = QLocale().toString(QDateTime::fromMSecsSinceEpoch(detail.updated).time(), QLocale::ShortFormat);
            caption = QString::fromStdString(detail.model + "\n" + detail.systemName + "\n" + batteryLine(detail.percent, detail.state)) + "\nUpdated " + time;
        } else if (sharesDetails(device.capabilities)) {
            caption = "Waiting for details.";
        } else {
            caption = "This device does not share its details.";
        }
        cards.push_back({QString::fromStdString(device.name), caption, QString::fromStdString(device.platform)});
    }
    QString key;
    for (const auto& card : cards) {
        key += card.title + card.caption + card.platform + "|";
    }
    if (key == shownKey_) {
        return;
    }
    shownKey_ = key;
    clearLayout(cards_);
    for (const auto& item : cards) {
        cards_->addWidget(card(item.title, item.caption, {}, item.platform, cards_->parentWidget()));
    }
}

}
