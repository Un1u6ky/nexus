#include "L.hpp"
#include "DevicePage.hpp"

#include "Session.hpp"
#include "Uuid.hpp"
#include "ui/Ui.hpp"

#include "TrustSections.hpp"

#include <QDateTime>
#include <QFile>
#include <QGridLayout>
#include <QHBoxLayout>
#include <QLabel>
#include <QLocale>
#include <QPainter>
#include <QScrollArea>
#include <QStackedWidget>
#include <QTimer>
#include <QVBoxLayout>

#include <algorithm>
#include <chrono>
#include <thread>

namespace nexus {
namespace {

std::int64_t nowMs() {
    return QDateTime::currentMSecsSinceEpoch();
}

// One device on the page, in the window's language.
struct InfoCard {
    QString title;
    QString platform;
    QString caption;
    QString model;
    QString system;
    QString state;
    QString note;
    int percent = -1;
    bool known = false;
    bool dimmed = false;
};

// The platform mark in white on a circle of the platform's colour, as on the Mac and Windows tiles.
class PlatformBadge : public QWidget {
public:
    PlatformBadge(const QString& platform, bool dimmed, QWidget* parent) : QWidget(parent), platform_(platform), dimmed_(dimmed) {
        setFixedSize(44, 44);
    }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        QColor fill = platformColor(platform_);
        fill.setAlphaF(dimmed_ ? 0.45 : 1.0);
        painter.setPen(Qt::NoPen);
        painter.setBrush(fill);
        painter.drawEllipse(rect());
        paintPlatform(painter, platform_, QRectF(10, 10, 24, 24), Qt::white);
    }

private:
    QString platform_;
    bool dimmed_;
};

// A battery drawn to its level: green while it charges, red at 20% or less with no charger.
class BatteryMark : public QWidget {
public:
    BatteryMark(int percent, const QString& state, QWidget* parent) : QWidget(parent), percent_(percent), state_(state) {
        setFixedSize(34, 16);
    }

    static QColor tint(int percent, const QString& state, const QWidget* widget) {
        if (state == "charging" || state == "full") return QColor(0x34, 0xC7, 0x59);
        if (percent >= 0 && percent <= 20) return QColor(0xE5, 0x48, 0x4D);
        return widget->palette().color(QPalette::WindowText);
    }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        QColor outline = palette().color(QPalette::WindowText);
        outline.setAlphaF(0.55);
        painter.setPen(QPen(outline, 1.4));
        painter.setBrush(Qt::NoBrush);
        const QRectF body(1, 1, 28, 14);
        painter.drawRoundedRect(body, 4, 4);
        painter.setPen(Qt::NoPen);
        painter.setBrush(outline);
        painter.drawRoundedRect(QRectF(30.5, 5, 2.5, 6), 1.2, 1.2);
        if (percent_ >= 0) {
            const double width = std::max(3.0, (body.width() - 5) * std::min(percent_, 100) / 100.0);
            painter.setBrush(tint(percent_, state_, this));
            painter.drawRoundedRect(QRectF(body.left() + 2.5, body.top() + 2.5, width, body.height() - 5), 2, 2);
        }
    }

private:
    int percent_;
    QString state_;
};

QLabel* dim(const QString& text, QWidget* parent) {
    auto* label = new QLabel(text, parent);
    label->setProperty("role", "note");
    return label;
}

// The mark and the name on the left, the battery on the right, and under a thin line the model
// and the operating system.
QFrame* infoCard(const InfoCard& item, QWidget* parent) {
    QFrame* frame = nullptr;
    auto* column = cardColumn(frame, parent);
    column->setSpacing(12);
    auto* top = new QHBoxLayout;
    top->setSpacing(14);
    top->addWidget(new PlatformBadge(item.platform, item.dimmed, frame));
    auto* names = new QVBoxLayout;
    names->setSpacing(2);
    auto* name = new QLabel(item.title, frame);
    QFont bold = name->font();
    bold.setWeight(QFont::DemiBold);
    bold.setPointSizeF(bold.pointSizeF() * 1.1);
    name->setFont(bold);
    name->setWordWrap(true);
    names->addWidget(name);
    names->addWidget(dim(item.caption, frame));
    top->addLayout(names, 1);
    if (item.known && item.state != "none") {
        auto* battery = new QVBoxLayout;
        battery->setSpacing(2);
        auto* level = new QHBoxLayout;
        level->setSpacing(8);
        level->addStretch();
        level->addWidget(new BatteryMark(item.percent, item.state, frame));
        if (item.percent >= 0) {
            auto* percent = new QLabel(QString("%1%").arg(item.percent), frame);
            QFont strong = percent->font();
            strong.setWeight(QFont::DemiBold);
            percent->setFont(strong);
            QPalette palette = percent->palette();
            palette.setColor(QPalette::WindowText, BatteryMark::tint(item.percent, item.state, frame));
            percent->setPalette(palette);
            level->addWidget(percent);
        }
        battery->addLayout(level);
        auto* state = dim(L::t(item.state == "charging" ? "Charging" : item.state == "full" ? "Full" : "On battery"), frame);
        state->setAlignment(Qt::AlignRight);
        battery->addWidget(state);
        top->addLayout(battery);
    }
    column->addLayout(top);
    auto* line = new QFrame(frame);
    line->setFixedHeight(1);
    QColor rule = frame->palette().color(QPalette::WindowText);
    rule.setAlphaF(0.12);
    line->setStyleSheet(QString("background: %1; border: none;").arg(rule.name(QColor::HexArgb)));
    column->addWidget(line);
    if (!item.known) {
        column->addWidget(dim(item.note, frame));
        return frame;
    }
    auto* facts = new QGridLayout;
    facts->setHorizontalSpacing(24);
    facts->setVerticalSpacing(6);
    facts->setColumnStretch(1, 1);
    int row = 0;
    const auto fact = [&](const char* title, const QString& value) {
        if (value.trimmed().isEmpty()) {
            return;
        }
        facts->addWidget(dim(L::t(title), frame), row, 0);
        auto* text = new QLabel(value, frame);
        text->setWordWrap(true);
        text->setTextInteractionFlags(Qt::TextSelectableByMouse);
        facts->addWidget(text, row++, 1);
    };
    fact("Model", item.model);
    fact("Operating system", item.system);
    if (item.state == "none") {
        fact("Battery", L::t("No battery"));
    }
    column->addLayout(facts);
    return frame;
}

}

DevicePage::DevicePage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    auto* scroll = new QScrollArea(parent);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    auto* host = new QWidget(scroll);
    auto* column = new QVBoxLayout(host);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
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
    align->addWidget(host, 1);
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
    const bool open = detail_->isVisible() || watching_;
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
    if (detail_->isVisible()) {
        render();
    }
}

void DevicePage::setWatching(bool watching) {
    if (watching == watching_) {
        return;
    }
    watching_ = watching;
    if (watching_) {
        pageAsked_ = 0;
        poll();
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
    emit detailsChanged();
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
    std::vector<InfoCard> cards;
    InfoCard self;
    self.title = L::t("This PC");
    self.platform = "linux";
    self.caption = "Linux";
    self.model = QString::fromStdString(local.model);
    self.system = QString::fromStdString(local.systemName);
    self.percent = local.percent;
    self.state = QString::fromStdString(local.state);
    self.known = true;
    cards.push_back(self);
    for (const auto& device : session_->devices()) {
        if (device.trust != 1 || QString::fromStdString(device.id) == session_->localId()) {
            continue;
        }
        InfoCard item;
        item.title = QString::fromStdString(device.name);
        item.dimmed = !device.online;
        const auto saved = details_.find(device.id);
        const std::string shown = presentationPlatform(device.platform, device.capabilities, saved != details_.end() ? saved->second.systemName : std::string());
        item.platform = QString::fromStdString(shown);
        item.caption = L::t(QString::fromStdString(platformName(shown)));
        if (saved != details_.end()) {
            const auto& detail = saved->second;
            const QString time = QLocale().toString(QDateTime::fromMSecsSinceEpoch(detail.updated).time(), QLocale::ShortFormat);
            item.caption += " · " + (device.online ? L::f("Updated %@", time) : L::t("Offline"));
            item.model = QString::fromStdString(detail.model);
            item.system = QString::fromStdString(detail.systemName);
            item.percent = detail.percent;
            item.state = QString::fromStdString(detail.state);
            item.known = true;
        } else {
            if (!device.online) {
                item.caption += " · " + L::t("Offline");
            }
            item.note = L::t(sharesDetails(device.capabilities) ? "Waiting for details." : "This device does not share its details.");
        }
        cards.push_back(item);
    }
    QString key;
    for (const auto& card : cards) {
        key += card.title + card.caption + card.platform + card.model + card.system + card.state + card.note + QString::number(card.percent) + (card.dimmed ? "d|" : "|");
    }
    if (key == shownKey_) {
        return;
    }
    shownKey_ = key;
    clearLayout(cards_);
    for (const auto& item : cards) {
        cards_->addWidget(infoCard(item, cards_->parentWidget()));
    }
}

}
