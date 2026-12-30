#include "Sidebar.hpp"

#include "L.hpp"
#include "ui/Ui.hpp"

#include <QEnterEvent>
#include <QEvent>
#include <QHBoxLayout>
#include <QLabel>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QScrollArea>
#include <QToolButton>
#include <QVBoxLayout>

namespace nexus {

SidebarDeviceRow::SidebarDeviceRow(QWidget* parent) : QAbstractButton(parent) {
    setCheckable(true);
    setCursor(Qt::PointingHandCursor);
    setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
}

void SidebarDeviceRow::setDevice(const SidebarDevice& device) {
    device_ = device;
    setToolTip(device.online ? device.name : device.name + " · " + L::t("not online"));
    update();
}

QSize SidebarDeviceRow::sizeHint() const {
    return {200, 36};
}

void SidebarDeviceRow::enterEvent(QEnterEvent* event) {
    hovered_ = true;
    update();
    QAbstractButton::enterEvent(event);
}

void SidebarDeviceRow::leaveEvent(QEvent* event) {
    hovered_ = false;
    update();
    QAbstractButton::leaveEvent(event);
}

void SidebarDeviceRow::paintEvent(QPaintEvent*) {
    QPainter painter(this);
    painter.setRenderHint(QPainter::Antialiasing);
    const QRectF area = QRectF(rect()).adjusted(0, 1, 0, -1);
    const QColor text = palette().color(QPalette::WindowText);
    if (isChecked() || hovered_) {
        QColor fill = isChecked() ? accentColor(this) : QColor(127, 127, 127);
        fill.setAlphaF(isChecked() ? 0.16 : 0.13);
        QPainterPath path;
        path.addRoundedRect(area, 9, 9);
        painter.fillPath(path, fill);
    }
    const QRectF mark(area.left() + 12, area.center().y() - 10, 20, 20);
    paintPlatform(painter, device_.platform, mark, markColor(device_.platform, text));
    if (device_.online) {
        // The dot sits on the mark's lower right corner, ringed with the sidebar's colour so it reads on any mark.
        const QPointF centre(mark.right() - 1, mark.bottom() - 1);
        painter.setPen(QPen(palette().color(QPalette::Window).darker(isChecked() ? 100 : 104), 2));
        painter.setBrush(QColor(0x34, 0xC7, 0x59));
        painter.drawEllipse(centre, 4.5, 4.5);
    }

    QFont font = this->font();
    painter.setFont(font);
    const QFontMetrics metrics(font);
    qreal right = area.right() - 10;
    if (!device_.battery.isEmpty()) {
        QColor faint = text;
        faint.setAlphaF(0.62);
        painter.setPen(faint);
        const int width = metrics.horizontalAdvance(device_.battery);
        painter.drawText(QRectF(right - width, area.top(), width, area.height()), Qt::AlignVCenter | Qt::AlignRight, device_.battery);
        right -= width + 8;
    }
    QColor nameColor = isChecked() ? accentColor(this) : text;
    if (!device_.online && !isChecked()) {
        nameColor.setAlphaF(0.7);
    }
    painter.setPen(nameColor);
    const QRectF nameRect(mark.right() + 12, area.top(), right - mark.right() - 12, area.height());
    painter.drawText(nameRect, Qt::AlignVCenter | Qt::AlignLeft, metrics.elidedText(device_.name, Qt::ElideRight, static_cast<int>(nameRect.width())));
}

Sidebar::Sidebar(QWidget* parent) : QWidget(parent) {
    setObjectName("sidebar");
    setAttribute(Qt::WA_StyledBackground);
    setFixedWidth(260);
    auto* outer = new QVBoxLayout(this);
    outer->setContentsMargins(10, 16, 10, 10);
    outer->setSpacing(2);

    auto* header = new QHBoxLayout;
    header->setContentsMargins(8, 0, 0, 12);
    header->setSpacing(10);
    auto* logo = new QLabel(this);
    logo->setPixmap(QIcon(":/nexus/logo.png").pixmap(36, 36));
    logo->setFixedSize(36, 36);
    header->addWidget(logo);
    auto* titles = new QVBoxLayout;
    titles->setSpacing(0);
    auto* name = new QLabel("Nexus", this);
    QFont font = name->font();
    font.setPointSizeF(font.pointSizeF() * 1.25);
    font.setWeight(QFont::Bold);
    name->setFont(font);
    titles->addWidget(name);
    device_ = new QLabel(this);
    device_->setObjectName("navDevice");
    titles->addWidget(device_);
    header->addLayout(titles, 1);
    outer->addLayout(header);

    auto* scroll = new QScrollArea(this);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    scroll->viewport()->setAutoFillBackground(false);
    auto* host = new QWidget(scroll);
    host->setAutoFillBackground(false);
    auto* column = new QVBoxLayout(host);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(2);
    addSection("devices", "Devices", Glyph::Screens, column);
    addSection("share", "Share", Glyph::Transfer, column);
    addSection("screen", "Screen", Glyph::Display, column);
    addSection("phone", "Phone", Glyph::Phone, column);
    addSection("media", "Media", Glyph::Headphones, column);
    myDevices_ = new QToolButton(host);
    myDevices_->setObjectName("navGroup");
    myDevices_->setText(L::t("My devices"));
    myDevices_->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
    myDevices_->setArrowType(Qt::DownArrow);
    myDevices_->setCheckable(true);
    myDevices_->setChecked(true);
    myDevices_->setFocusPolicy(Qt::StrongFocus);
    column->addWidget(myDevices_, 0, Qt::AlignLeft);
    auto* deviceList = new QWidget(host);
    deviceRows_ = new QVBoxLayout(deviceList);
    deviceRows_->setContentsMargins(0, 0, 0, 0);
    deviceRows_->setSpacing(0);
    column->addWidget(deviceList);
    connect(myDevices_, &QToolButton::toggled, deviceList, [this, deviceList](bool expanded) {
        myDevices_->setArrowType(expanded ? Qt::DownArrow : Qt::RightArrow);
        deviceList->setVisible(expanded);
    });
    column->addStretch();
    scroll->setWidget(host);
    outer->addWidget(scroll, 1);

    auto* bottom = new QVBoxLayout;
    bottom->setSpacing(0);
    addSection("web", "Nexus Web", Glyph::Link, bottom);
    addSection("settings", "Settings", Glyph::Gear, bottom);
    outer->addLayout(bottom);
    setDevices({});
    tint();
}

QPushButton* Sidebar::addSection(const QString& key, const QString& title, Glyph glyph, QVBoxLayout* into) {
    auto* item = new QPushButton(L::t(title), this);
    item->setObjectName("navItem");
    item->setCheckable(true);
    item->setCursor(Qt::PointingHandCursor);
    item->setIconSize(QSize(20, 20));
    // The count sits at the right end of the row, as a pill.
    auto* row = new QHBoxLayout(item);
    row->setContentsMargins(0, 0, 10, 0);
    row->addStretch();
    auto* badge = new QLabel(item);
    badge->setObjectName("navBadge");
    badge->setAlignment(Qt::AlignCenter);
    badge->hide();
    row->addWidget(badge);
    connect(item, &QPushButton::clicked, this, [this, key] {
        setCurrent(key);
        emit sectionChosen(key);
    });
    into->addWidget(item);
    items_[key] = {item, title, glyph, 0};
    return item;
}

void Sidebar::setSectionVisible(const QString& section, bool visible) {
    items_.at(section).button->setVisible(visible);
}

void Sidebar::setCurrent(const QString& section, const QString& device) {
    current_ = section;
    currentDevice_ = device;
    tint();
}

void Sidebar::setDeviceName(const QString& name) {
    device_->setText(name);
}

void Sidebar::setBadge(const QString& section, int count) {
    const auto found = items_.find(section);
    if (found == items_.end() || found->second.badge == count) {
        return;
    }
    found->second.badge = count;
    auto* badge = found->second.button->findChild<QLabel*>("navBadge");
    badge->setText(count > 99 ? QStringLiteral("99+") : QString::number(count));
    badge->setVisible(count > 0);
}

void Sidebar::setDevices(const std::vector<SidebarDevice>& devices) {
    while (rows_.size() > devices.size()) {
        delete rows_.back();
        rows_.pop_back();
    }
    while (rows_.size() < devices.size()) {
        auto* row = new SidebarDeviceRow(deviceRows_->parentWidget());
        connect(row, &SidebarDeviceRow::clicked, this, [this, row] {
            setCurrent("devices", row->id());
            emit deviceChosen(row->id());
        });
        deviceRows_->addWidget(row);
        rows_.push_back(row);
    }
    for (size_t index = 0; index < devices.size(); ++index) {
        rows_[index]->setDevice(devices[index]);
    }
    myDevices_->setVisible(!devices.empty());
    deviceRows_->parentWidget()->setVisible(!devices.empty() && myDevices_->isChecked());
    tint();
}

void Sidebar::changeEvent(QEvent* event) {
    QWidget::changeEvent(event);
    if (event->type() == QEvent::PaletteChange) {
        tint();
    }
}

void Sidebar::tint() {
    const QColor plain = palette().color(QPalette::WindowText);
    const QColor accent = accentColor(this);
    const bool onDevice = current_ == "devices" && !currentDevice_.isEmpty();
    for (auto& [key, item] : items_) {
        const bool selected = key == current_ && !onDevice;
        item.button->setChecked(selected);
        item.button->setIcon(glyphIcon(item.glyph, selected ? accent : plain));
    }
    for (auto* row : rows_) {
        row->setChecked(onDevice && row->id() == currentDevice_);
        row->update();
    }
}

}
