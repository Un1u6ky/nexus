#include "Drawer.hpp"

#include "ui/Ui.hpp"

#include <QKeyEvent>
#include <QLabel>
#include <QMouseEvent>
#include <QPainter>
#include <QPropertyAnimation>
#include <QPushButton>
#include <QScrollArea>
#include <QVariantAnimation>
#include <QVBoxLayout>

namespace nexus {
namespace {

constexpr int kPanelWidth = 280;
constexpr int kSlideMs = 220;

}

Drawer::Drawer(QWidget* parent) : QWidget(parent) {
    setAttribute(Qt::WA_NoSystemBackground);
    setFocusPolicy(Qt::StrongFocus);
    hide();
    parent->installEventFilter(this);

    panel_ = new QWidget(this);
    panel_->setObjectName("drawer");
    panel_->setAutoFillBackground(true);
    auto* outer = new QVBoxLayout(panel_);
    outer->setContentsMargins(0, 0, 0, 0);
    outer->setSpacing(0);
    auto* titleHost = new QWidget(panel_);
    auto* titleRow = new QVBoxLayout(titleHost);
    titleRow->setContentsMargins(20, 20, 20, 12);
    titleRow->addWidget(pageTitle("Nexus", titleHost));
    outer->addWidget(titleHost);
    auto* scroll = new QScrollArea(panel_);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    auto* host = new QWidget(scroll);
    items_ = new QVBoxLayout(host);
    items_->setContentsMargins(0, 0, 0, 12);
    items_->setSpacing(0);
    items_->addStretch();
    scroll->setWidget(host);
    outer->addWidget(scroll, 1);

    slide_ = new QPropertyAnimation(panel_, "pos", this);
    slide_->setDuration(kSlideMs);
    slide_->setEasingCurve(QEasingCurve::InOutQuad);
    connect(slide_, &QPropertyAnimation::valueChanged, this, [this](const QVariant& value) {
        setShade(1.0 + value.toPoint().x() / static_cast<qreal>(kPanelWidth));
    });
    connect(slide_, &QPropertyAnimation::finished, this, [this] {
        if (closing_) {
            hide();
        }
    });
}

void Drawer::addItem(const QString& title, Glyph glyph) {
    const int index = static_cast<int>(buttons_.size());
    auto* button = new QPushButton(title, panel_);
    button->setObjectName("drawerItem");
    button->setIcon(glyphIcon(glyph, palette().color(QPalette::WindowText)));
    button->setIconSize(QSize(22, 22));
    button->setCursor(Qt::PointingHandCursor);
    button->setCheckable(true);
    connect(button, &QPushButton::clicked, this, [this, index] {
        emit chosen(index);
        close();
    });
    items_->insertWidget(items_->count() - 1, button);
    buttons_.push_back(button);
    glyphs_.push_back(glyph);
}

void Drawer::open(int current) {
    for (size_t index = 0; index < buttons_.size(); ++index) {
        const bool selected = static_cast<int>(index) == current;
        buttons_[index]->setChecked(selected);
        const QColor color = selected ? accentColor(this) : palette().color(QPalette::WindowText);
        buttons_[index]->setIcon(glyphIcon(glyphs_[index], color));
    }
    closing_ = false;
    fit();
    show();
    raise();
    setFocus();
    slide_->stop();
    slide_->setStartValue(QPoint(-kPanelWidth, 0));
    slide_->setEndValue(QPoint(0, 0));
    slide_->start();
}

void Drawer::close() {
    if (!isVisible() || closing_) {
        return;
    }
    closing_ = true;
    slide_->stop();
    slide_->setStartValue(panel_->pos());
    slide_->setEndValue(QPoint(-kPanelWidth, 0));
    slide_->start();
}

void Drawer::paintEvent(QPaintEvent*) {
    QPainter painter(this);
    painter.fillRect(rect(), QColor(0, 0, 0, static_cast<int>(0.35 * 255 * shade_)));
    QColor border = palette().color(QPalette::WindowText);
    border.setAlphaF(0.15);
    const int edge = panel_->geometry().right() + 1;
    painter.fillRect(QRect(edge, 0, 1, height()), border);
}

void Drawer::mousePressEvent(QMouseEvent* event) {
    if (!panel_->geometry().contains(event->pos())) {
        close();
    }
}

void Drawer::keyPressEvent(QKeyEvent* event) {
    if (event->key() == Qt::Key_Escape) {
        close();
        return;
    }
    QWidget::keyPressEvent(event);
}

bool Drawer::eventFilter(QObject* watched, QEvent* event) {
    if (watched == parent() && event->type() == QEvent::Resize) {
        fit();
    }
    return QWidget::eventFilter(watched, event);
}

void Drawer::fit() {
    auto* host = parentWidget();
    setGeometry(0, 0, host->width(), host->height());
    panel_->resize(kPanelWidth, host->height());
}

void Drawer::setShade(qreal value) {
    shade_ = std::clamp(value, 0.0, 1.0);
    update();
}

}
