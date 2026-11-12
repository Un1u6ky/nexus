#include "Sidebar.hpp"

#include "L.hpp"
#include "ui/Ui.hpp"

#include <QHBoxLayout>
#include <QLabel>
#include <QPushButton>
#include <QScrollArea>
#include <QVBoxLayout>

namespace nexus {

Sidebar::Sidebar(QWidget* parent) : QWidget(parent) {
    setObjectName("sidebar");
    setAttribute(Qt::WA_StyledBackground);
    setFixedWidth(272);
    auto* outer = new QVBoxLayout(this);
    outer->setContentsMargins(12, 16, 12, 12);
    outer->setSpacing(4);

    auto* header = new QHBoxLayout;
    header->setContentsMargins(6, 0, 0, 8);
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
    items_ = new QVBoxLayout(host);
    items_->setContentsMargins(0, 0, 0, 0);
    items_->setSpacing(2);
    items_->addStretch();
    scroll->setWidget(host);
    outer->addWidget(scroll, 1);

    settings_ = new QPushButton(L::t("Settings"), this);
    settings_->setObjectName("navItem");
    settings_->setCheckable(true);
    settings_->setCursor(Qt::PointingHandCursor);
    settings_->setIconSize(QSize(20, 20));
    outer->addWidget(settings_);
    connect(settings_, &QPushButton::clicked, this, [this] {
        setCurrent(-1);
        emit settingsChosen();
    });
    tint();
}

void Sidebar::addGroup(const QString& title) {
    auto* group = new QLabel(L::t(title).toUpper(), this);
    group->setObjectName("navGroup");
    items_->insertWidget(items_->count() - 1, group);
}

void Sidebar::addItem(const QString& title, Glyph glyph) {
    const int index = static_cast<int>(buttons_.size());
    auto* item = new QPushButton(L::t(title), this);
    item->setObjectName("navItem");
    item->setCheckable(true);
    item->setCursor(Qt::PointingHandCursor);
    item->setIconSize(QSize(20, 20));
    connect(item, &QPushButton::clicked, this, [this, index] {
        setCurrent(index);
        emit chosen(index);
    });
    items_->insertWidget(items_->count() - 1, item);
    buttons_.push_back(item);
    glyphs_.push_back(glyph);
    titles_.push_back(L::t(title));
    badges_.push_back(0);
    tint();
}

void Sidebar::setCurrent(int index) {
    current_ = index;
    tint();
}

void Sidebar::setDeviceName(const QString& name) {
    device_->setText(name);
}

void Sidebar::setBadge(int index, int count) {
    if (index < 0 || index >= static_cast<int>(buttons_.size()) || badges_[static_cast<size_t>(index)] == count) {
        return;
    }
    badges_[static_cast<size_t>(index)] = count;
    const QString& title = titles_[static_cast<size_t>(index)];
    buttons_[static_cast<size_t>(index)]->setText(count > 0 ? QString("%1  ·  %2").arg(title).arg(count) : title);
}

void Sidebar::tint() {
    const QColor plain = palette().color(QPalette::WindowText);
    const QColor accent = accentColor(this);
    for (size_t index = 0; index < buttons_.size(); ++index) {
        const bool selected = static_cast<int>(index) == current_;
        buttons_[index]->setChecked(selected);
        buttons_[index]->setIcon(glyphIcon(glyphs_[index], selected ? accent : plain));
    }
    settings_->setChecked(current_ < 0);
    settings_->setIcon(glyphIcon(Glyph::Gear, current_ < 0 ? accent : plain));
}

}
