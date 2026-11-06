#include "Ui.hpp"

#include <QApplication>
#include <QHBoxLayout>
#include <QLabel>
#include <QLayout>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QToolButton>
#include <QVBoxLayout>

namespace nexus {

QColor accentColor(const QWidget* widget) {
    return (widget ? widget->palette() : QApplication::palette()).color(QPalette::Highlight);
}

QColor secondaryColor(const QWidget* widget) {
    QColor color = (widget ? widget->palette() : QApplication::palette()).color(QPalette::WindowText);
    color.setAlphaF(0.65);
    return color;
}

QLabel* pageTitle(const QString& text, QWidget* parent) {
    auto* label = new QLabel(text, parent);
    QFont font = label->font();
    font.setPointSizeF(font.pointSizeF() * 1.75);
    font.setWeight(QFont::DemiBold);
    label->setFont(font);
    label->setWordWrap(true);
    return label;
}

QLabel* sectionTitle(const QString& text, QWidget* parent) {
    auto* label = new QLabel(text, parent);
    QFont font = label->font();
    font.setPointSizeF(font.pointSizeF() * 1.3);
    font.setWeight(QFont::DemiBold);
    label->setFont(font);
    label->setContentsMargins(0, 8, 0, 0);
    return label;
}

QLabel* noteLabel(const QString& text, QWidget* parent) {
    auto* label = new QLabel(text, parent);
    label->setWordWrap(true);
    label->setTextInteractionFlags(Qt::TextSelectableByMouse);
    QPalette palette = label->palette();
    palette.setColor(QPalette::WindowText, secondaryColor(label));
    label->setPalette(palette);
    return label;
}

QLabel* errorLabel(QWidget* parent) {
    auto* label = new QLabel(parent);
    label->setWordWrap(true);
    QPalette palette = label->palette();
    palette.setColor(QPalette::WindowText, QColor(220, 60, 60));
    label->setPalette(palette);
    label->hide();
    return label;
}

QPushButton* accentButton(const QString& text, QWidget* parent) {
    auto* button = new QPushButton(text, parent);
    button->setObjectName("accent");
    return button;
}

QToolButton* iconButton(Glyph glyph, const QString& tip, QWidget* parent) {
    auto* button = new QToolButton(parent);
    button->setIcon(glyphIcon(glyph, button->palette().color(QPalette::ButtonText)));
    button->setIconSize(QSize(20, 20));
    button->setToolTip(tip);
    button->setAccessibleName(tip);
    button->setAutoRaise(true);
    button->setMinimumSize(36, 32);
    return button;
}

QFrame* card(const QString& title, const QString& caption, const std::vector<QPushButton*>& buttons, const QString& platform, QWidget* parent) {
    auto* frame = new QFrame(parent);
    frame->setObjectName("card");
    auto* row = new QHBoxLayout(frame);
    row->setContentsMargins(16, 16, 16, 16);
    row->setSpacing(16);
    if (!platform.isEmpty()) {
        auto* mark = new QLabel(frame);
        mark->setPixmap(platformIcon(platform, accentColor(frame), 28).pixmap(28, 28));
        mark->setFixedSize(28, 28);
        row->addWidget(mark);
    }
    auto* text = new QVBoxLayout;
    text->setSpacing(2);
    auto* name = new QLabel(title, frame);
    QFont font = name->font();
    font.setWeight(QFont::DemiBold);
    name->setFont(font);
    name->setWordWrap(true);
    text->addWidget(name);
    if (!caption.isEmpty()) {
        text->addWidget(noteLabel(caption, frame));
    }
    row->addLayout(text, 1);
    for (auto* button : buttons) {
        button->setParent(frame);
        row->addWidget(button);
    }
    return frame;
}

void clearLayout(QLayout* layout) {
    if (layout == nullptr) {
        return;
    }
    while (QLayoutItem* item = layout->takeAt(0)) {
        if (QWidget* widget = item->widget()) {
            widget->deleteLater();
        }
        if (QLayout* child = item->layout()) {
            clearLayout(child);
        }
        delete item;
    }
}

DeviceListWidget::DeviceListWidget(QWidget* parent) : QListWidget(parent) {
    setItemDelegate(new DeviceRowDelegate(this));
    setFrameShape(QFrame::NoFrame);
    setSelectionMode(QAbstractItemView::SingleSelection);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
    setMouseTracking(true);
    viewport()->setAutoFillBackground(false);
    connect(this, &QListWidget::currentItemChanged, this, [this](QListWidgetItem* current, QListWidgetItem*) {
        if (!filling_ && current != nullptr) {
            emit picked(current->data(DeviceRowDelegate::IdRole).toString());
        }
    });
}

void DeviceListWidget::setRows(const std::vector<ListRow>& rows, const QString& selectedId) {
    filling_ = true;
    bool same = count() == static_cast<int>(rows.size());
    for (int index = 0; same && index < count(); ++index) {
        same = item(index)->data(DeviceRowDelegate::IdRole).toString() == rows[static_cast<size_t>(index)].id;
    }
    if (!same) {
        clear();
        for (const auto& row : rows) {
            auto* entry = new QListWidgetItem(row.name);
            entry->setData(DeviceRowDelegate::IdRole, row.id);
            addItem(entry);
        }
    }
    for (int index = 0; index < count(); ++index) {
        const auto& row = rows[static_cast<size_t>(index)];
        auto* entry = item(index);
        entry->setText(row.name);
        entry->setData(DeviceRowDelegate::SummaryRole, row.summary);
        entry->setData(DeviceRowDelegate::PlatformRole, row.platform);
    }
    setCurrentItem(nullptr);
    for (int index = 0; index < count(); ++index) {
        if (item(index)->data(DeviceRowDelegate::IdRole).toString() == selectedId) {
            setCurrentRow(index);
            break;
        }
    }
    filling_ = false;
    viewport()->update();
}

QString DeviceListWidget::selectedId() const {
    auto* current = currentItem();
    return current == nullptr ? QString() : current->data(DeviceRowDelegate::IdRole).toString();
}

void DeviceRowDelegate::paint(QPainter* painter, const QStyleOptionViewItem& option, const QModelIndex& index) const {
    painter->save();
    painter->setRenderHint(QPainter::Antialiasing);
    const QRect area = option.rect.adjusted(2, 3, -2, -3);
    const QPalette& palette = option.palette;
    const bool selected = option.state & QStyle::State_Selected;
    const bool hovered = option.state & QStyle::State_MouseOver;
    if (selected || hovered) {
        QColor fill = palette.color(QPalette::Highlight);
        fill.setAlphaF(selected ? 0.18 : 0.08);
        QPainterPath path;
        path.addRoundedRect(area, 8, 8);
        painter->fillPath(path, fill);
    }

    const QRect mark(area.left() + 10, area.center().y() - 14, 28, 28);
    paintPlatform(*painter, index.data(PlatformRole).toString(), mark, palette.color(QPalette::Highlight));

    const QRect text = area.adjusted(50, 8, -10, -8);
    QFont nameFont = option.font;
    nameFont.setWeight(QFont::DemiBold);
    painter->setFont(nameFont);
    painter->setPen(palette.color(QPalette::WindowText));
    const QFontMetrics nameMetrics(nameFont);
    const QString name = nameMetrics.elidedText(index.data(Qt::DisplayRole).toString(), Qt::ElideRight, text.width());
    painter->drawText(QRect(text.left(), text.top(), text.width(), nameMetrics.height()), Qt::AlignLeft | Qt::AlignVCenter, name);

    QColor secondary = palette.color(QPalette::WindowText);
    secondary.setAlphaF(0.65);
    painter->setFont(option.font);
    painter->setPen(secondary);
    const QFontMetrics metrics(option.font);
    const QString summary = metrics.elidedText(index.data(SummaryRole).toString(), Qt::ElideRight, text.width());
    painter->drawText(QRect(text.left(), text.top() + nameMetrics.height() + 2, text.width(), metrics.height()), Qt::AlignLeft | Qt::AlignVCenter, summary);

    if (index.row() + 1 < index.model()->rowCount()) {
        QColor divider = palette.color(QPalette::WindowText);
        divider.setAlphaF(0.12);
        painter->setPen(QPen(divider, 1));
        const int y = option.rect.bottom();
        painter->drawLine(option.rect.left() + 50, y, option.rect.right() - 8, y);
    }
    painter->restore();
}

QSize DeviceRowDelegate::sizeHint(const QStyleOptionViewItem& option, const QModelIndex&) const {
    const QFontMetrics metrics(option.font);
    return {option.rect.width(), metrics.height() * 2 + 30};
}

}
