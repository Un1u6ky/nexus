#include "DevicesPage.hpp"

#include "DeviceFacts.hpp"
#include "DevicePage.hpp"
#include "FindPage.hpp"
#include "Direct.hpp"
#include "DirectPolicy.hpp"
#include "L.hpp"
#include "PresenceCenter.hpp"
#include "Session.hpp"
#include "TrustSections.hpp"
#include "ui/Ui.hpp"

#include <QAbstractButton>
#include <QApplication>
#include <QEnterEvent>
#include <QGridLayout>
#include <QHBoxLayout>
#include <QLabel>
#include <QMessageBox>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QResizeEvent>
#include <QScrollArea>
#include <QStackedWidget>
#include <QStyleOption>
#include <QTimer>
#include <QVBoxLayout>

#include <algorithm>
#include <cmath>
#include <functional>

namespace nexus {

namespace {

enum class Dot { None, Online, Waiting, Offline };

bool isPhone(const std::string& platform) {
    return platform == "ios" || platform == "ipados" || platform == "android";
}

QColor faded(QColor color, qreal alpha) {
    color.setAlphaF(alpha);
    return color;
}

// The platform tile: a circle in the platform's colour with a white mark, and a dot for online (green),
// waiting for confirmation (orange), or not online (grey).
void paintTile(QPainter& painter, const QRectF& circle, const QString& platform, Dot dot, const QColor& ring) {
    painter.save();
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setPen(Qt::NoPen);
    painter.setBrush(platformColor(platform));
    painter.drawEllipse(circle);
    const qreal inset = circle.width() * 0.24;
    paintPlatform(painter, platform, circle.adjusted(inset, inset, -inset, -inset), Qt::white);
    if (dot != Dot::None) {
        const qreal radius = std::max<qreal>(4.5, circle.width() * 0.12);
        const QPointF centre(circle.right() - radius * 0.7, circle.bottom() - radius * 0.7);
        painter.setPen(QPen(ring, 2.2));
        painter.setBrush(dot == Dot::Online ? QColor(0x34, 0xC7, 0x59) : dot == Dot::Waiting ? QColor(0xFF, 0x95, 0x00) : QColor(0x8E, 0x8E, 0x93));
        painter.drawEllipse(centre, radius, radius);
    }
    painter.restore();
}

// A plug, for a computer that runs on power and has no battery.
void paintPlug(QPainter& painter, const QRectF& box, const QColor& color) {
    painter.save();
    painter.setRenderHint(QPainter::Antialiasing);
    QPen pen(color, 1.6, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin);
    painter.setPen(pen);
    painter.setBrush(Qt::NoBrush);
    const qreal w = box.width();
    const qreal x = box.left();
    const qreal y = box.top();
    painter.drawLine(QPointF(x + w * 0.38, y + w * 0.08), QPointF(x + w * 0.38, y + w * 0.3));
    painter.drawLine(QPointF(x + w * 0.62, y + w * 0.08), QPointF(x + w * 0.62, y + w * 0.3));
    QPainterPath body;
    body.moveTo(x + w * 0.22, y + w * 0.3);
    body.lineTo(x + w * 0.78, y + w * 0.3);
    body.lineTo(x + w * 0.78, y + w * 0.5);
    body.quadTo(x + w * 0.78, y + w * 0.72, x + w * 0.5, y + w * 0.72);
    body.quadTo(x + w * 0.22, y + w * 0.72, x + w * 0.22, y + w * 0.5);
    body.closeSubpath();
    painter.drawPath(body);
    painter.drawLine(QPointF(x + w * 0.5, y + w * 0.72), QPointF(x + w * 0.5, y + w * 0.94));
    painter.restore();
}

QColor chargeColor(int percent, const std::string& state, const QColor& text) {
    if (state == "charging" || state == "full") return QColor(0x34, 0xC7, 0x59);
    if (percent >= 0 && percent <= 20) return QColor(0xE5, 0x48, 0x4D);
    return text;
}

// The charge at the right of a card: a short bar and the percent, or a plug for a computer on power.
// Answers how wide it was; nothing is drawn (0) for a phone that has not told its charge.
qreal paintCharge(QPainter& painter, qreal right, qreal centreY, int percent, const std::string& state, bool computer, const QFont& font, const QColor& text) {
    painter.save();
    painter.setRenderHint(QPainter::Antialiasing);
    const QFontMetricsF metrics(font);
    qreal width = 0;
    if (percent >= 0) {
        const QString label = QString("%1%").arg(percent);
        const qreal labelWidth = metrics.horizontalAdvance(label);
        painter.setFont(font);
        painter.setPen(text);
        painter.drawText(QRectF(right - labelWidth, centreY - 10, labelWidth, 20), Qt::AlignVCenter | Qt::AlignRight, label);
        const QRectF bar(right - labelWidth - 8 - 26, centreY - 6, 24, 12);
        painter.setPen(QPen(faded(text, 0.55), 1.2));
        painter.setBrush(Qt::NoBrush);
        painter.drawRoundedRect(bar, 3, 3);
        painter.fillRect(QRectF(bar.right() + 1, centreY - 2.5, 2, 5), faded(text, 0.55));
        const qreal fill = std::clamp(percent, 0, 100) / 100.0 * (bar.width() - 3);
        painter.setPen(Qt::NoPen);
        painter.setBrush(chargeColor(percent, state, text));
        painter.drawRoundedRect(QRectF(bar.left() + 1.5, bar.top() + 1.5, std::max<qreal>(fill, 1.5), bar.height() - 3), 1.5, 1.5);
        width = labelWidth + 8 + 28;
    } else if (computer) {
        paintPlug(painter, QRectF(right - 18, centreY - 9, 18, 18), faded(text, 0.7));
        width = 18;
    }
    painter.restore();
    return width;
}

// A tile drawn by itself, at a given size.
class TileMark : public QWidget {
public:
    TileMark(const QString& platform, Dot dot, int size, QWidget* parent) : QWidget(parent), platform_(platform), dot_(dot) { setFixedSize(size, size); }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        paintTile(painter, QRectF(rect()).adjusted(1, 1, -1, -1), platform_, dot_, palette().color(QPalette::Window));
    }

private:
    QString platform_;
    Dot dot_;
};

// The charge of a device on its page or of this computer, with "On power" for a computer without a battery.
class ChargeLabel : public QWidget {
public:
    ChargeLabel(int percent, const std::string& state, bool computer, QWidget* parent) : QWidget(parent), percent_(percent), state_(state), computer_(computer) {
        setMinimumSize(computer && percent < 0 ? 110 : 90, 24);
    }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        const QColor text = palette().color(QPalette::WindowText);
        const qreal width = paintCharge(painter, width_(), height() / 2.0, percent_, state_, computer_, font(), text);
        if (percent_ < 0 && computer_) {
            painter.setPen(faded(text, 0.62));
            painter.drawText(QRectF(0, 0, width_() - width - 6, height()), Qt::AlignVCenter | Qt::AlignRight, L::t("On power"));
        }
    }

private:
    qreal width_() const { return width() - 1; }
    int percent_;
    std::string state_;
    bool computer_;
};

}

// One device under My devices: tile, name, status, charge, chevron.
class DeviceCard : public QAbstractButton {
public:
    struct Data {
        QString id;
        QString name;
        QString platform;
        bool online = false;
        QString status;
        int percent = -1;
        std::string state = "none";
    };

    explicit DeviceCard(const Data& data, QWidget* parent) : QAbstractButton(parent), data_(data) {
        setObjectName("deviceCard");
        setCursor(Qt::PointingHandCursor);
        setAttribute(Qt::WA_Hover);
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
        setToolTip(data.name);
    }
    QSize sizeHint() const override { return {320, 76}; }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        QStyleOption option;
        option.initFrom(this);
        style()->drawPrimitive(QStyle::PE_Widget, &option, &painter, this);
        painter.setRenderHint(QPainter::Antialiasing);
        const QColor text = palette().color(QPalette::WindowText);
        const QRectF area = QRectF(rect()).adjusted(16, 0, -14, 0);
        const qreal middle = area.center().y();
        paintTile(painter, QRectF(area.left(), middle - 22, 44, 44), data_.platform, data_.online ? Dot::Online : Dot::Offline, palette().color(QPalette::Base));
        // The chevron, then the charge, then the name gets all that is left.
        painter.setPen(QPen(faded(text, 0.45), 1.6, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        const qreal cx = area.right() - 4;
        painter.drawPolyline(QPolygonF{QPointF(cx - 4, middle - 6), QPointF(cx + 1, middle), QPointF(cx - 4, middle + 6)});
        const bool computer = !isPhone(data_.platform.toStdString());
        const qreal charge = paintCharge(painter, area.right() - 20, middle, data_.percent, data_.state, computer, font(), faded(text, 0.85));
        const qreal left = area.left() + 44 + 14;
        const qreal right = area.right() - 20 - (charge > 0 ? charge + 14 : 0);
        QFont nameFont = font();
        nameFont.setWeight(QFont::DemiBold);
        painter.setFont(nameFont);
        painter.setPen(text);
        const QFontMetrics nameMetrics(nameFont);
        painter.drawText(QRectF(left, middle - 22, right - left, 22), Qt::AlignLeft | Qt::AlignVCenter, nameMetrics.elidedText(data_.name, Qt::ElideRight, static_cast<int>(right - left)));
        painter.setFont(font());
        const QFontMetrics metrics(font());
        painter.setPen(data_.online ? QColor(0x34, 0xC7, 0x59) : faded(text, 0.45));
        painter.drawText(QRectF(left, middle + 1, 12, 20), Qt::AlignLeft | Qt::AlignVCenter, QStringLiteral("●"));
        painter.setPen(faded(text, 0.62));
        painter.drawText(QRectF(left + 14, middle + 1, right - left - 14, 20), Qt::AlignLeft | Qt::AlignVCenter, metrics.elidedText(data_.status, Qt::ElideRight, static_cast<int>(right - left - 14)));
    }

private:
    Data data_;
};

// Cards in two columns, or one in a narrow window.
class CardGrid : public QWidget {
public:
    explicit CardGrid(QWidget* parent) : QWidget(parent) {
        grid_ = new QGridLayout(this);
        grid_->setContentsMargins(0, 0, 0, 0);
        grid_->setHorizontalSpacing(12);
        grid_->setVerticalSpacing(12);
    }
    void setCards(const std::vector<QWidget*>& cards) {
        for (QWidget* card : cards_) {
            delete card;
        }
        cards_ = cards;
        columns_ = 0;
        lay();
    }

protected:
    void resizeEvent(QResizeEvent* event) override {
        QWidget::resizeEvent(event);
        lay();
    }

private:
    void lay() {
        const int columns = width() >= 620 ? 2 : 1;
        if (columns == columns_) {
            return;
        }
        columns_ = columns;
        for (QWidget* card : cards_) {
            grid_->removeWidget(card);
        }
        for (int index = 0; index < static_cast<int>(cards_.size()); ++index) {
            grid_->addWidget(cards_[static_cast<size_t>(index)], index / columns, index % columns);
        }
        for (int column = 0; column < 2; ++column) {
            grid_->setColumnStretch(column, column < columns ? 1 : 0);
        }
    }

    QGridLayout* grid_;
    std::vector<QWidget*> cards_;
    int columns_ = 0;
};

// A row that opens to show more, as AdwExpanderRow: its title, a count, and a chevron that turns.
class ExpanderRow : public QFrame {
public:
    std::function<void(bool)> toggled;

    ExpanderRow(const QString& title, QWidget* parent) : QFrame(parent) {
        setObjectName("card");
        auto* column = new QVBoxLayout(this);
        column->setContentsMargins(0, 0, 0, 0);
        column->setSpacing(0);
        header_ = new QPushButton(this);
        header_->setObjectName("expanderHeader");
        header_->setCursor(Qt::PointingHandCursor);
        auto* row = new QHBoxLayout(header_);
        row->setContentsMargins(16, 12, 16, 12);
        title_ = new QLabel(L::t(title), header_);
        QFont bold = title_->font();
        bold.setWeight(QFont::DemiBold);
        title_->setFont(bold);
        title_->setAttribute(Qt::WA_TransparentForMouseEvents);
        row->addWidget(title_);
        count_ = new QLabel(header_);
        count_->setObjectName("navBadge");
        count_->setAlignment(Qt::AlignCenter);
        count_->setAttribute(Qt::WA_TransparentForMouseEvents);
        count_->hide();
        row->addWidget(count_);
        row->addStretch();
        chevron_ = new QLabel(header_);
        chevron_->setAttribute(Qt::WA_TransparentForMouseEvents);
        row->addWidget(chevron_);
        header_->setMinimumHeight(48);
        column->addWidget(header_);
        body_ = new QWidget(this);
        bodyColumn_ = new QVBoxLayout(body_);
        bodyColumn_->setContentsMargins(16, 4, 16, 16);
        bodyColumn_->setSpacing(10);
        body_->hide();
        column->addWidget(body_);
        QObject::connect(header_, &QPushButton::clicked, this, [this] { setExpanded(!expanded_); });
        dress();
    }

    QVBoxLayout* body() const { return bodyColumn_; }
    bool expanded() const { return expanded_; }
    void setExpanded(bool expanded) {
        if (expanded == expanded_) {
            return;
        }
        expanded_ = expanded;
        body_->setVisible(expanded_);
        dress();
        if (toggled) {
            toggled(expanded_);
        }
    }
    void setCount(int count) {
        count_->setText(QString::number(count));
        count_->setVisible(count > 0);
    }

private:
    void dress() { chevron_->setText(expanded_ ? QStringLiteral("⌄") : QStringLiteral("›")); }

    QPushButton* header_ = nullptr;
    QLabel* title_ = nullptr;
    QLabel* count_ = nullptr;
    QLabel* chevron_ = nullptr;
    QWidget* body_ = nullptr;
    QVBoxLayout* bodyColumn_ = nullptr;
    bool expanded_ = false;
};

// Looking for devices: the network mark with two rings spreading from it. It runs only while it is on screen,
// so it costs nothing the rest of the time; with animations off in the system it stays still.
class SearchPulse : public QWidget {
public:
    explicit SearchPulse(QWidget* parent) : QWidget(parent) {
        setFixedSize(96, 96);
        timer_ = new QTimer(this);
        timer_->setInterval(33);
        QObject::connect(timer_, &QTimer::timeout, this, [this] {
            phase_ = std::fmod(phase_ + 0.033 / 2.2, 1.0);
            update();
        });
    }
    void setRunning(bool running) {
        running_ = running;
        sync();
    }

protected:
    void showEvent(QShowEvent* event) override {
        QWidget::showEvent(event);
        sync();
    }
    void hideEvent(QHideEvent* event) override {
        QWidget::hideEvent(event);
        sync();
    }
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        const QColor accent = accentColor(this);
        const QPointF centre = QRectF(rect()).center();
        for (const qreal offset : {0.0, 0.5}) {
            const qreal t = std::fmod(phase_ + offset, 1.0);
            const qreal radius = 20 + t * 26;
            painter.setPen(QPen(faded(accent, 0.55 * (1 - t)), 2));
            painter.setBrush(Qt::NoBrush);
            painter.drawEllipse(centre, radius, radius);
        }
        painter.setPen(Qt::NoPen);
        painter.setBrush(faded(accent, 0.16));
        painter.drawEllipse(centre, 20, 20);
        paintGlyph(painter, Glyph::Screens, QRectF(centre.x() - 12, centre.y() - 12, 24, 24), accent);
    }

private:
    void sync() {
        const bool run = running_ && isVisible() && QApplication::isEffectEnabled(Qt::UI_AnimateMenu);
        if (run && !timer_->isActive()) {
            timer_->start();
        } else if (!run && timer_->isActive()) {
            timer_->stop();
        }
    }

    QTimer* timer_ = nullptr;
    qreal phase_ = 0;
    bool running_ = false;
};

namespace {

// One of the four tiles on a device's page: Find, Files, Camera, Microphone, Screen, Pointer.
class ActionTile : public QAbstractButton {
public:
    ActionTile(Glyph glyph, const QString& text, QWidget* parent) : QAbstractButton(parent), glyph_(glyph) {
        setObjectName("actionTile");
        setText(L::t(text));
        setCursor(Qt::PointingHandCursor);
        setAttribute(Qt::WA_Hover);
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
    }
    QSize sizeHint() const override { return {140, 88}; }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        QStyleOption option;
        option.initFrom(this);
        style()->drawPrimitive(QStyle::PE_Widget, &option, &painter, this);
        painter.setRenderHint(QPainter::Antialiasing);
        const QColor accent = accentColor(this);
        QColor color = isChecked() ? accent : palette().color(QPalette::WindowText);
        if (!isEnabled()) {
            color = faded(color, 0.38);
        }
        const QRectF icon(width() / 2.0 - 13, 16, 26, 26);
        if (isChecked()) {
            painter.setPen(Qt::NoPen);
            painter.setBrush(faded(accent, 0.16));
            painter.drawEllipse(icon.center(), 22, 22);
        }
        paintGlyph(painter, glyph_, icon, color);
        painter.setPen(color);
        const QFontMetrics metrics(font());
        painter.drawText(QRectF(6, 52, width() - 12, 24), Qt::AlignCenter, metrics.elidedText(text(), Qt::ElideRight, width() - 12));
    }

private:
    Glyph glyph_;
};

// "Online · LAN · BLE" or "Not online". Only a device's own page adds what it is doing (Active, In background),
// as on the Mac and Windows: the list says only whether a device is there.
QString statusLine(const Device& device, const QString& presence = {}) {
    QStringList parts;
    parts << L::t(device.online ? "Online" : "Not online");
    if (device.online && device.lan) parts << (device.direct ? L::t("Nexus Direct") : QString("LAN"));
    if (device.online && device.bluetooth) parts << "BLE";
    if (device.online && !presence.isEmpty()) parts << L::t(presence);
    return parts.join(" · ");
}

}

DevicesPage::DevicesPage(Session* session, PresenceCenter* presence, DevicePage* details, FindPage* find, QWidget* parent)
    : Page(parent), session_(session), presence_(presence), details_(details), find_(find) {
    stack_ = new QStackedWidget(parent);

    // Home.
    QScrollArea* homeScroll = nullptr;
    auto* home = scrollColumn(homeScroll, stack_);
    home->setSpacing(12);
    auto* thisHost = new QWidget;
    auto* thisColumn = new QVBoxLayout(thisHost);
    thisColumn->setContentsMargins(0, 0, 0, 0);
    thisPc_ = thisHost;
    home->addWidget(thisHost);
    home->addWidget(sectionTitle("My devices"));
    grid_ = new CardGrid(nullptr);
    home->addWidget(grid_);
    noDevices_ = noteLabel("Your confirmed devices show up here. Add one below.");
    home->addWidget(noDevices_);
    home->addSpacing(6);

    add_ = new ExpanderRow("Add device", nullptr);
    auto* searching = new QHBoxLayout;
    searching->setSpacing(14);
    pulse_ = new SearchPulse(nullptr);
    searching->addWidget(pulse_);
    auto* searchText = new QVBoxLayout;
    searchText->setSpacing(4);
    searchText->addStretch();
    searchText->addWidget(label("Looking for new devices on this network…"));
    searchText->addWidget(noteLabel("A device shows up here when Nexus is open on it."));
    searchText->addStretch();
    searching->addLayout(searchText, 1);
    add_->body()->addLayout(searching);
    trustStatus_ = noteLabel("");
    trustStatus_->hide();
    add_->body()->addWidget(trustStatus_);
    waiting_ = new QVBoxLayout;
    waiting_->setSpacing(8);
    add_->body()->addLayout(waiting_);
    add_->toggled = [this](bool) { pulse_->setRunning(onScreen_ && add_->expanded()); };
    home->addWidget(add_);

    blocked_ = new ExpanderRow("Blocked devices", nullptr);
    blockedRows_ = new QVBoxLayout;
    blockedRows_->setSpacing(8);
    blocked_->body()->addLayout(blockedRows_);
    home->addWidget(blocked_);
    home->addStretch();
    stack_->addWidget(homeScroll);

    // A device's page.
    QScrollArea* deviceScroll = nullptr;
    device_ = scrollColumn(deviceScroll, stack_);
    device_->setSpacing(12);
    stack_->addWidget(deviceScroll);

    ringReset_ = new QTimer(this);
    ringReset_->setSingleShot(true);
    ringReset_->setInterval(20000);
    connect(ringReset_, &QTimer::timeout, this, [this] {
        ringing_.clear();
        deviceKey_ = "\x01";
        renderDevice();
    });
    // The device stopped the sound on its side: Stop Sound goes back to Find.
    connect(find_, &FindPage::answered, this, [this](const QString& id) {
        if (ringing_ != id) {
            return;
        }
        ringing_.clear();
        ringReset_->stop();
        deviceKey_ = "\x01";
        renderDevice();
    });
    connect(find_, &FindPage::directChanged, this, &DevicesPage::render);
    connect(presence_, &PresenceCenter::changed, this, &DevicesPage::render);
    connect(details_, &DevicePage::detailsChanged, this, &DevicesPage::render);
}

QWidget* DevicesPage::detail() {
    return stack_;
}

void DevicesPage::setOnScreen(bool on) {
    onScreen_ = on;
    details_->setWatching(on);
    pulse_->setRunning(on && add_->expanded() && stack_->currentIndex() == 0);
}

void DevicesPage::expandAll() {
    add_->setExpanded(true);
    blocked_->setExpanded(true);
}

void DevicesPage::shown() {
    session_->refresh();
    render();
}

void DevicesPage::showHome() {
    open_.clear();
    stack_->setCurrentIndex(0);
    pulse_->setRunning(onScreen_ && add_->expanded());
    renderHome();
    emit pageChanged({});
}

void DevicesPage::openDevice(const QString& id) {
    if (session_->trustedRecord(id) == nullptr) {
        showHome();
        return;
    }
    if (open_ != id) {
        findError_.clear();
    }
    open_ = id;
    deviceKey_ = "\x01";
    stack_->setCurrentIndex(1);
    pulse_->setRunning(false);
    renderDevice();
    emit pageChanged(id);
}

void DevicesPage::render() {
    if (!open_.isEmpty()) {
        const TrustedRecord* record = session_->trustedRecord(open_);
        // Removed or blocked from elsewhere: back to the list.
        if (record == nullptr || record->trust != 1) {
            showHome();
            return;
        }
        renderDevice();
        return;
    }
    renderHome();
}

void DevicesPage::renderHome() {
    const DeviceFacts local = readDeviceFacts();
    const TrustSections sections = trustSections(session_->devices(), session_->trusted(), session_->localId().toStdString());
    const auto& known = details_->details();
    std::vector<DeviceCard::Data> cards;
    for (const auto& device : session_->devices()) {
        if (device.trust != 1 || QString::fromStdString(device.id) == session_->localId()) {
            continue;
        }
        DeviceCard::Data data;
        data.id = QString::fromStdString(device.id);
        data.name = QString::fromStdString(device.name);
        const auto detail = known.find(device.id);
        const std::string display = presentationPlatform(device.platform, device.capabilities, detail != known.end() ? detail->second.systemName : std::string());
        data.platform = QString::fromStdString(display);
        data.online = device.online;
        data.status = statusLine(device);
        if (detail != known.end()) {
            data.percent = detail->second.percent;
            data.state = detail->second.state;
        }
        cards.push_back(data);
    }
    std::sort(cards.begin(), cards.end(), [](const DeviceCard::Data& a, const DeviceCard::Data& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });

    const QString trusting = session_->trusting();
    QString key = session_->deviceName() + QString::fromStdString(local.model + local.systemName + local.state) + QString::number(local.percent) + trusting + session_->trustStatus();
    for (const auto& card : cards) key += "c" + card.id + card.name + card.platform + card.status + QString::number(card.percent) + QString::fromStdString(card.state) + (card.online ? "1" : "0");
    for (const auto& card : sections.waiting) key += "w" + QString::fromStdString(card.id + card.title + card.caption + card.platform) + (card.canConfirm ? "1" : "0");
    for (const auto& card : sections.blocked) {
        const auto detail = known.find(card.id);
        key += "b" + QString::fromStdString(card.id + card.title + card.platform + (detail != known.end() ? detail->second.systemName : std::string()));
    }
    if (key == homeKey_) {
        return;
    }
    homeKey_ = key;

    // This computer.
    clearLayout(thisPc_->layout());
    QFrame* self = nullptr;
    auto* selfColumn = cardColumn(self, thisPc_);
    auto* selfRow = new QHBoxLayout;
    selfRow->setSpacing(14);
    selfRow->addWidget(new TileMark("linux", Dot::None, 48, self));
    auto* selfText = new QVBoxLayout;
    selfText->setSpacing(2);
    auto* selfName = label("", self);
    selfName->setText(session_->deviceName());
    QFont bold = selfName->font();
    bold.setWeight(QFont::DemiBold);
    bold.setPointSizeF(bold.pointSizeF() * 1.1);
    selfName->setFont(bold);
    selfText->addWidget(selfName);
    QStringList facts;
    facts << L::t("This PC");
    if (!local.model.empty()) facts << QString::fromStdString(local.model);
    if (!local.systemName.empty()) facts << QString::fromStdString(local.systemName);
    auto* selfFacts = noteLabel("", self);
    selfFacts->setText(facts.join(" · "));
    selfText->addWidget(selfFacts);
    selfRow->addLayout(selfText, 1);
    selfRow->addWidget(new ChargeLabel(local.percent, local.state, true, self), 0, Qt::AlignVCenter);
    selfColumn->addLayout(selfRow);
    thisPc_->layout()->addWidget(self);

    // My devices.
    std::vector<QWidget*> widgets;
    for (const auto& data : cards) {
        auto* card = new DeviceCard(data, grid_);
        const QString id = data.id;
        connect(card, &QAbstractButton::clicked, this, [this, id] { openDevice(id); });
        widgets.push_back(card);
    }
    grid_->setCards(widgets);
    grid_->setVisible(!cards.empty());
    noDevices_->setVisible(cards.empty());

    // Add device: the devices waiting for confirmation. A new one opens the row by itself.
    const int waiting = static_cast<int>(sections.waiting.size());
    if (waitingCount_ >= 0 && waiting > waitingCount_) {
        add_->setExpanded(true);
    } else if (waitingCount_ < 0 && waiting > 0) {
        add_->setExpanded(true);
    }
    waitingCount_ = waiting;
    add_->setCount(waiting);
    const QString status = session_->trustStatus();
    trustStatus_->setText(L::t(status));
    trustStatus_->setVisible(!status.isEmpty());
    clearLayout(waiting_);
    for (const auto& item : sections.waiting) {
        const QString id = QString::fromStdString(item.id);
        auto* row = new QHBoxLayout;
        row->setSpacing(12);
        row->addWidget(new TileMark(QString::fromStdString(item.platform), Dot::Waiting, 36, nullptr));
        auto* text = new QVBoxLayout;
        text->setSpacing(0);
        auto* name = label("");
        name->setText(QString::fromStdString(item.title));
        name->setFont(bold);
        text->addWidget(name);
        auto* caption = noteLabel("");
        caption->setText(L::t(QString::fromStdString(item.caption)));
        text->addWidget(caption);
        row->addLayout(text, 1);
        auto* confirm = accentButton(trusting == id ? "Waiting" : "Confirm");
        confirm->setEnabled(item.canConfirm && trusting.isEmpty());
        connect(confirm, &QPushButton::clicked, this, [this, id] { session_->trustDevice(id); });
        row->addWidget(confirm);
        waiting_->addLayout(row);
    }

    // Blocked.
    blocked_->setCount(static_cast<int>(sections.blocked.size()));
    clearLayout(blockedRows_);
    if (sections.blocked.empty()) {
        blockedRows_->addWidget(noteLabel("Blocked devices are not shown on the other pages."));
    }
    for (const auto& item : sections.blocked) {
        const QString id = QString::fromStdString(item.id);
        auto* row = new QHBoxLayout;
        row->setSpacing(12);
        const auto detail = known.find(item.id);
        const std::string shown = presentationPlatform(item.platform, std::vector<std::string>{}, detail != known.end() ? detail->second.systemName : std::string());
        row->addWidget(new TileMark(QString::fromStdString(shown), Dot::None, 32, nullptr));
        auto* name = label("");
        name->setText(QString::fromStdString(item.title));
        row->addWidget(name, 1);
        auto* unblock = button("Unblock");
        connect(unblock, &QPushButton::clicked, this, [this, id] { session_->removeTrusted(id); });
        row->addWidget(unblock);
        blockedRows_->addLayout(row);
    }
}

void DevicesPage::renderDevice() {
    const TrustedRecord* record = session_->trustedRecord(open_);
    if (record == nullptr) {
        return;
    }
    const Device* live = session_->device(open_);
    Device device;
    if (live != nullptr) {
        device = *live;
    } else {
        device.id = record->id;
        device.name = record->name;
        device.platform = record->platform;
        device.online = false;
    }
    const auto& known = details_->details();
    const auto detail = known.find(device.id);
    const bool phone = isPhone(device.platform);
    const QString name = QString::fromStdString(device.name);
    const QString status = statusLine(device, presence_->label(open_));
    using Kind = DevicePermissions::Kind;
    auto* directLink = find_->direct();
    QString key = open_ + name + status + (directLink ? directLink->peer() : QString()) + (ringing_ == open_ ? "r" : "") + findError_;
    if (detail != known.end()) {
        key += QString::fromStdString(detail->second.model + detail->second.systemName + detail->second.state) + QString::number(detail->second.percent);
    }
    const std::string shownPlatform = presentationPlatform(device.platform, device.capabilities, detail != known.end() ? detail->second.systemName : std::string());
    key += QString::fromStdString(shownPlatform);
    for (Kind kind : {Kind::Clipboard, Kind::Remote, Kind::Notifications, Kind::Links, Kind::Pointer}) {
        key += session_->allows(kind, open_) ? "1" : "0";
    }
    const auto allowed = [this](const QString& path) { return !canOpenTab || canOpenTab(path); };
    const std::vector<QString> paths = phone
        ? std::vector<QString>{"share/files", "media/camera", "media/microphone"}
        : std::vector<QString>{"share/files", "screen/desktop", "screen/pointer"};
    for (const auto& path : paths) {
        key += allowed(path) ? "1" : "0";
    }
    if (key == deviceKey_) {
        return;
    }
    deviceKey_ = key;
    clearLayout(device_);
    QWidget* host = device_->parentWidget();

    auto* back = new QPushButton("‹  " + L::t("Devices"), host);
    back->setObjectName("backLink");
    back->setCursor(Qt::PointingHandCursor);
    connect(back, &QPushButton::clicked, this, &DevicesPage::showHome);
    device_->addWidget(back, 0, Qt::AlignLeft);

    // The header: tile, name, model and system, status, charge.
    auto* header = new QHBoxLayout;
    header->setSpacing(16);
    header->addWidget(new TileMark(QString::fromStdString(shownPlatform), device.online ? Dot::Online : Dot::Offline, 64, host));
    auto* text = new QVBoxLayout;
    text->setSpacing(2);
    auto* title = pageTitle("", host);
    title->setText(name);
    text->addWidget(title);
    QStringList facts;
    if (detail != known.end() && !detail->second.model.empty()) facts << QString::fromStdString(detail->second.model);
    if (detail != known.end() && !detail->second.systemName.empty()) facts << QString::fromStdString(detail->second.systemName);
    if (facts.isEmpty()) facts << L::t(QString::fromStdString(platformName(shownPlatform)));
    auto* model = noteLabel("", host);
    model->setText(facts.join(" · "));
    text->addWidget(model);
    auto* state = noteLabel("", host);
    state->setText(status);
    text->addWidget(state);
    header->addLayout(text, 1);
    if (detail != known.end() && (detail->second.percent >= 0 || !phone)) {
        header->addWidget(new ChargeLabel(detail->second.percent, detail->second.state, !phone, host), 0, Qt::AlignVCenter);
    }
    device_->addLayout(header);
    if (directLink && (directLink->peer() == open_ ||
        (device.online && direct::canHost(device.platform, device.trust, device.bluetooth, device.lan)))) {
        const bool selected = directLink->peer() == open_;
        auto* action = button(selected ? "Stop Nexus Direct" : "Nexus Direct");
        action->setEnabled(selected || directLink->peer().isEmpty());
        connect(action, &QPushButton::clicked, this, [directLink, selected, id = open_] {
            if (selected) directLink->stop();
            else directLink->start(id);
        });
        device_->addWidget(action);
        if (!selected) {
            device_->addWidget(noteLabel("NetworkManager may share this PC’s internet connection over the temporary Wi-Fi network."));
        }
    }
    device_->addSpacing(4);

    auto* tiles = new QHBoxLayout;
    tiles->setSpacing(12);
    auto* findTile = new ActionTile(Glyph::Speaker, ringing_ == open_ ? "Stop Sound" : "Find", host);
    findTile->setCheckable(true);
    findTile->setChecked(ringing_ == open_);
    findTile->setEnabled(device.online);
    connect(findTile, &QAbstractButton::clicked, this, &DevicesPage::ringTile);
    tiles->addWidget(findTile);

    const QString id = open_;
    const auto addTile = [this, host, tiles, &allowed, id, online = device.online](
            Glyph glyph, const QString& title, const QString& path) {
        if (!allowed(path)) {
            return;
        }
        auto* tile = new ActionTile(glyph, title, host);
        tile->setEnabled(online);
        connect(tile, &QAbstractButton::clicked, this, [this, id, path] { emit openTab(path, id); });
        tiles->addWidget(tile);
    };
    addTile(Glyph::Transfer, "Files", paths[0]);
    if (phone) {
        addTile(Glyph::Camera, "Camera", paths[1]);
        addTile(Glyph::Microphone, "Microphone", paths[2]);
    } else {
        addTile(Glyph::Display, "Screen", paths[1]);
        addTile(Glyph::Pointer, "Pointer", paths[2]);
    }
    device_->addLayout(tiles);
    if (!device.online) {
        device_->addWidget(noteLabel(L::f("These work again when %@ is back on the network.", name), host));
    }
    if (!findError_.isEmpty()) {
        auto* error = errorLabel(host);
        error->setText(findError_);
        error->show();
        device_->addWidget(error);
    }

    // Permissions.
    device_->addWidget(sectionTitle("Permissions", host));
    const auto row = [this, host](Kind kind, const QString& title, const QString& note) {
        auto* toggle = new Switch;
        toggle->setChecked(session_->allows(kind, open_));
        const QString target = open_;
        connect(toggle, &Switch::toggled, this, [this, kind, target](bool on) { session_->setAllowed(kind, target, on); });
        device_->addWidget(settingRow(title, note, toggle, host));
    };
    row(Kind::Clipboard, "Shared clipboard", "Copies go to this device and come from it.");
    if (phone) {
        row(Kind::Remote, "Remote: control this PC", "Lock, sleep, volume, tracks, phone mouse and keyboard");
        row(Kind::Calls, "Calls", "Show and control calls from this phone.");
        row(Kind::Messages, "Messages", "Read and send messages through this phone.");
        row(Kind::Notifications, "Notifications on this PC", device.platform == "ios" ? "They come over Bluetooth, as to an accessory." : "They come through Nexus while the phone is on this network.");
    } else {
        row(Kind::Pointer, "Shared pointer", "The pointer and keyboard go to this computer and come from it");
        row(Kind::Links, "Open links from this device", "Off, its links go to the clipboard");
    }

    // Remove and Block, at the bottom right.
    device_->addSpacing(8);
    auto* actions = new QHBoxLayout;
    actions->addStretch();
    auto* remove = button("Remove", host);
    auto* block = button("Block", host);
    block->setObjectName("destructive");
    actions->addWidget(remove);
    actions->addWidget(block);
    device_->addLayout(actions);
    connect(remove, &QPushButton::clicked, this, [this, id] {
        session_->removeTrusted(id);
        showHome();
    });
    connect(block, &QPushButton::clicked, this, [this, id, name] {
        auto* box = new QMessageBox(QMessageBox::Warning, L::f("Block %@?", name), L::f("Block %@?", name), QMessageBox::NoButton, stack_->window());
        box->setInformativeText(L::t("It disappears from every page and cannot connect again until you unblock it."));
        auto* confirm = box->addButton(L::t("Block"), QMessageBox::DestructiveRole);
        box->addButton(L::t("Cancel"), QMessageBox::RejectRole);
        box->setAttribute(Qt::WA_DeleteOnClose);
        connect(box, &QMessageBox::finished, this, [this, box, confirm, id] {
            if (box->clickedButton() == confirm) {
                session_->blockDevice(id);
                showHome();
            }
        });
        box->open();
    });
    device_->addStretch();
}

void DevicesPage::ringTile() {
    // The second press stops the sound; the tile comes back by itself after 20 seconds.
    const bool play = ringing_ != open_;
    findError_ = find_->ring(open_, play);
    if (!findError_.isEmpty() || !play) {
        ringing_.clear();
        ringReset_->stop();
    } else {
        ringing_ = open_;
        ringReset_->start();
    }
    deviceKey_ = "\x01";
    renderDevice();
}

}
