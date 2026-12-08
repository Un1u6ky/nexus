#include "Ui.hpp"

#include "L.hpp"

#include <QApplication>
#include <QDir>
#include <QHBoxLayout>
#include <QLabel>
#include <QLayout>
#include <QPainter>
#include <QStyle>
#include <QPainterPath>
#include <QPixmap>
#include <QPushButton>
#include <QScrollArea>
#include <functional>
#include <QEvent>
#include <QStackedWidget>
#include <QStandardPaths>
#include <QToolButton>
#include <QVBoxLayout>
#include <QVariantAnimation>

namespace nexus {
namespace {

QString rgba(const QColor& color, int alpha) {
    return QString("rgba(%1,%2,%3,%4)").arg(color.red()).arg(color.green()).arg(color.blue()).arg(alpha);
}

// The arrow of a combo box. A style sheet only takes a picture, so it is drawn once into the cache.
QString arrowFile(const QColor& color, bool dark) {
    const QString folder = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    QDir().mkpath(folder);
    const QString path = folder + (dark ? "/arrow-dark.png" : "/arrow-light.png");
    QPixmap pixmap(24, 24);
    pixmap.fill(Qt::transparent);
    QPainter painter(&pixmap);
    painter.setRenderHint(QPainter::Antialiasing);
    QPen pen(color, 2.4);
    pen.setCapStyle(Qt::RoundCap);
    pen.setJoinStyle(Qt::RoundJoin);
    painter.setPen(pen);
    painter.drawPolyline(QPolygonF({QPointF(6, 9), QPointF(12, 15), QPointF(18, 9)}));
    painter.end();
    pixmap.save(path);
    return path;
}

}

namespace {
ThemeColors current;
}

const ThemeColors& themeColors() {
    return current;
}

void applyTheme(QApplication& app, bool dark) {
    const QColor window = dark ? QColor(21, 22, 28) : QColor(246, 247, 251);
    const QColor sidebar = dark ? QColor(27, 29, 37) : QColor(236, 238, 246);
    const QColor panel = dark ? QColor(30, 32, 41) : QColor(255, 255, 255);
    const QColor card = dark ? QColor(34, 36, 46) : QColor(255, 255, 255);
    const QColor stroke = dark ? QColor(48, 51, 63) : QColor(226, 229, 238);
    const QColor text = dark ? QColor(236, 238, 244) : QColor(27, 29, 41);
    const QColor accent = dark ? QColor(124, 151, 255) : QColor(61, 99, 242);
    const QColor accentHover = dark ? QColor(146, 169, 255) : QColor(49, 84, 218);
    const QColor accentText = dark ? QColor(14, 16, 32) : QColor(255, 255, 255);
    const QColor control = dark ? QColor(42, 45, 57) : QColor(255, 255, 255);
    const QColor controlStroke = dark ? QColor(58, 62, 76) : QColor(212, 216, 227);
    const QColor controlHover = dark ? QColor(52, 56, 70) : QColor(240, 242, 248);
    const QColor controlPressed = dark ? QColor(60, 64, 80) : QColor(229, 232, 242);
    const QColor field = dark ? QColor(24, 26, 33) : QColor(255, 255, 255);

    current = {window, sidebar, stroke};
    QPalette palette;
    palette.setColor(QPalette::Window, window);
    palette.setColor(QPalette::WindowText, text);
    palette.setColor(QPalette::Base, field);
    palette.setColor(QPalette::AlternateBase, window);
    palette.setColor(QPalette::Text, text);
    palette.setColor(QPalette::Button, control);
    palette.setColor(QPalette::ButtonText, text);
    palette.setColor(QPalette::Mid, stroke);
    palette.setColor(QPalette::Highlight, accent);
    palette.setColor(QPalette::HighlightedText, accentText);
    palette.setColor(QPalette::PlaceholderText, dark ? QColor(140, 144, 160) : QColor(130, 134, 150));
    palette.setColor(QPalette::ToolTipBase, card);
    palette.setColor(QPalette::ToolTipText, text);
    palette.setColor(QPalette::Link, accent);
    palette.setColor(QPalette::Disabled, QPalette::ButtonText, dark ? QColor(120, 124, 140) : QColor(160, 164, 178));
    palette.setColor(QPalette::Disabled, QPalette::WindowText, dark ? QColor(120, 124, 140) : QColor(160, 164, 178));
    palette.setColor(QPalette::Disabled, QPalette::Text, dark ? QColor(120, 124, 140) : QColor(160, 164, 178));
    app.setPalette(palette);

    QString sheet = R"(
QWidget#sidebar { background: @sidebar; }
QWidget#content, QWidget#detailArea { background: @window; }
QFrame#card { background: @card; border: 1px solid @stroke; border-radius: 12px; }
QFrame#sidePanel { background: @panel; border: 1px solid @stroke; border-radius: 14px; }
QFrame#infoBar { background: @tint; border: 1px solid @tintStroke; border-radius: 10px; }
QLabel#navGroup { color: @faint; font-size: 9pt; font-weight: 700; padding: 10px 12px 2px 12px; }
QLabel#navDevice { color: @faint; }
QLabel[role="note"] { color: @secondary; }
QPushButton#navItem { text-align: left; padding: 5px 12px; border: none; border-radius: 9px; background: transparent; color: @text; }
QPushButton#navItem:hover { background: @hover; }
QPushButton#navItem:checked { background: @tint; color: @accent; font-weight: 600; }
QLabel#navBadge { background: @accent; color: @accentText; border-radius: 9px; min-width: 18px; max-height: 18px; padding: 0 5px; font-size: 8pt; font-weight: 700; }
QWidget#viewSwitcher, QWidget#dataSwitcher { background: transparent; }
QPushButton#viewTab { border: none; border-radius: 8px; padding: 6px 14px; background: transparent; color: @text; font-weight: 600; }
QPushButton#viewTab:hover { background: @hover; }
QPushButton#viewTab:checked { background: @tint; color: @accent; }
QPushButton#dataTab { border: 1px solid @controlStroke; border-radius: 11px; padding: 3px 12px; background: transparent; color: @text; }
QPushButton#dataTab:hover { background: @hover; }
QPushButton#dataTab:checked { background: @tint; border-color: @accent; color: @accent; }
QToolButton#deviceMenu { border: 1px solid @controlStroke; border-radius: 8px; padding: 5px 10px; background: @control; color: @text; }
QToolButton#deviceMenu:hover { background: @controlHover; }
QToolButton#deviceMenu::menu-indicator { image: none; width: 0; }
QFrame#listRow { background: transparent; border: none; }
QFrame#listRow[separated="true"] { border-top: 1px solid @stroke; }
QFrame#listRow QPushButton { padding: 4px 12px; }
QFrame#listRow QComboBox { padding: 3px 10px; }
QAbstractButton#deviceCard, QAbstractButton#actionTile { background: @card; border: 1px solid @stroke; border-radius: 12px; }
QAbstractButton#deviceCard:hover, QAbstractButton#actionTile:hover { background: @controlHover; }
QAbstractButton#actionTile:checked { border-color: @accent; }
QAbstractButton#actionTile:disabled { background: @window; }
QPushButton#expanderHeader { background: transparent; border: none; border-radius: 12px; padding: 0; text-align: left; }
QPushButton#expanderHeader:hover { background: @hover; }
QPushButton#settingsLink { background: transparent; border: 1px solid transparent; border-radius: 7px; padding: 0; }
QPushButton#settingsLink:hover { background: @hover; }
QPushButton#settingsLink:pressed { background: @controlPressed; }
QPushButton#settingsLink:focus { border-color: @accent; }
QPushButton#settingsLink[separated="true"] { border-top-color: @stroke; }
QPushButton#settingsLink[separated="true"]:focus { border-color: @accent; }
QPushButton#backLink { background: transparent; border: none; color: @accent; padding: 2px 4px; font-weight: 600; }
QPushButton#backLink:hover { text-decoration: underline; }
QPushButton#destructive { background: #E01B24; color: white; border: 1px solid #E01B24; font-weight: 600; }
QPushButton#destructive:hover { background: #C01C28; border-color: #C01C28; }
QPushButton { background: @control; border: 1px solid @controlStroke; border-radius: 8px; padding: 6px 14px; color: @text; }
QPushButton:hover { background: @controlHover; }
QPushButton:pressed { background: @controlPressed; }
QPushButton:disabled { color: @disabled; background: @window; border-color: @stroke; }
QPushButton#accent { background: @accent; color: @accentText; border: 1px solid @accent; font-weight: 600; }
QPushButton#accent:hover { background: @accentHover; border-color: @accentHover; }
QPushButton#accent:disabled { background: @stroke; color: @disabled; border-color: @stroke; }
QPushButton#chip { border-radius: 14px; padding: 4px 12px; }
QPushButton#chip:checked { background: @tint; border-color: @accent; color: @accent; }
QToolButton { border: none; border-radius: 8px; padding: 6px; background: transparent; }
QToolButton:hover { background: @hover; }
QToolButton:pressed { background: @controlPressed; }
QLineEdit, QPlainTextEdit, QTextEdit { background: @field; border: 1px solid @controlStroke; border-radius: 8px; padding: 6px 10px; color: @text; selection-background-color: @accent; selection-color: @accentText; }
QLineEdit:focus, QPlainTextEdit:focus, QTextEdit:focus { border: 1px solid @accent; }
QComboBox { combobox-popup: 0; background: @control; border: 1px solid @controlStroke; border-radius: 8px; padding: 5px 10px; color: @text; }
QComboBox:hover { background: @controlHover; }
QComboBox::drop-down { border: none; width: 26px; }
QComboBox::down-arrow { image: url(@arrow); width: 12px; height: 12px; }
QComboBox QAbstractItemView { background: @card; border: 1px solid @stroke; border-radius: 8px; padding: 4px; outline: none; selection-background-color: @tint; selection-color: @text; }
QScrollArea, QListWidget { background: transparent; border: none; outline: none; }
QScrollArea > QWidget > QWidget { background: transparent; }
QScrollBar:vertical { background: transparent; width: 10px; margin: 2px; }
QScrollBar::handle:vertical { background: @scroll; border-radius: 3px; min-height: 32px; }
QScrollBar:horizontal { background: transparent; height: 10px; margin: 2px; }
QScrollBar::handle:horizontal { background: @scroll; border-radius: 3px; min-width: 32px; }
QScrollBar::add-line, QScrollBar::sub-line { width: 0; height: 0; }
QScrollBar::add-page, QScrollBar::sub-page { background: none; }
QToolTip { background: @card; color: @text; border: 1px solid @stroke; padding: 4px 8px; }
QMenu { background: @card; border: 1px solid @stroke; padding: 4px; }
QMenu::item { padding: 6px 20px; border-radius: 6px; color: @text; }
QMenu::item:selected { background: @tint; }
QMenu::separator { height: 1px; background: @stroke; margin: 4px 8px; }
QSlider::groove:horizontal { height: 4px; background: @stroke; border-radius: 2px; }
QSlider::sub-page:horizontal { background: @accent; border-radius: 2px; }
QSlider::handle:horizontal { width: 16px; height: 16px; margin: -6px 0; border-radius: 8px; background: @accent; }
QProgressBar { border: none; background: @stroke; border-radius: 3px; max-height: 6px; }
QProgressBar::chunk { background: @accent; border-radius: 3px; }
QCheckBox { spacing: 8px; color: @text; }
)";
    const QColor faint = QColor(text.red(), text.green(), text.blue(), 150);
    const std::pair<const char*, QString> values[] = {
        {"@sidebar", sidebar.name()},
        {"@window", window.name()},
        {"@panel", panel.name()},
        {"@card", card.name()},
        {"@tintStroke", rgba(accent, 90)},
        {"@tint", rgba(accent, dark ? 52 : 34)},
        {"@stroke", stroke.name()},
        {"@faint", rgba(faint, 150)},
        {"@secondary", rgba(text, 158)},
        {"@text", text.name()},
        {"@hover", "rgba(127,127,127,34)"},
        {"@scroll", "rgba(127,127,127,110)"},
        {"@accentHover", accentHover.name()},
        {"@accentText", accentText.name()},
        {"@accent", accent.name()},
        {"@controlStroke", controlStroke.name()},
        {"@controlHover", controlHover.name()},
        {"@controlPressed", controlPressed.name()},
        {"@control", control.name()},
        {"@disabled", palette.color(QPalette::Disabled, QPalette::ButtonText).name()},
        {"@field", field.name()},
        {"@arrow", arrowFile(faint, dark)},
    };
    for (const auto& [name, value] : values) {
        sheet.replace(name, value);
    }
    app.setStyleSheet(sheet);
}

QColor accentColor(const QWidget* widget) {
    return (widget ? widget->palette() : QApplication::palette()).color(QPalette::Highlight);
}

QColor secondaryColor(const QWidget* widget) {
    QColor color = (widget ? widget->palette() : QApplication::palette()).color(QPalette::WindowText);
    color.setAlphaF(0.62);
    return color;
}

QLabel* pageTitle(const QString& text, QWidget* parent) {
    auto* title = new QLabel(L::t(text), parent);
    QFont font = title->font();
    font.setPointSizeF(font.pointSizeF() * 1.7);
    font.setWeight(QFont::Bold);
    title->setFont(font);
    title->setWordWrap(true);
    return title;
}

QLabel* sectionTitle(const QString& text, QWidget* parent) {
    auto* title = new QLabel(L::t(text), parent);
    QFont font = title->font();
    font.setPointSizeF(font.pointSizeF() * 1.15);
    font.setWeight(QFont::DemiBold);
    title->setFont(font);
    title->setContentsMargins(0, 10, 0, 0);
    return title;
}

QLabel* noteLabel(const QString& text, QWidget* parent) {
    auto* note = new QLabel(L::t(text), parent);
    note->setWordWrap(true);
    note->setTextInteractionFlags(Qt::TextSelectableByMouse);
    // The colour comes from the style sheet, so it follows a change of the system theme.
    note->setProperty("role", "note");
    return note;
}

QLabel* label(const QString& text, QWidget* parent) {
    auto* plain = new QLabel(L::t(text), parent);
    plain->setWordWrap(true);
    return plain;
}

QLabel* errorLabel(QWidget* parent) {
    auto* error = new QLabel(parent);
    error->setWordWrap(true);
    QPalette palette = error->palette();
    palette.setColor(QPalette::WindowText, QColor(226, 76, 76));
    error->setPalette(palette);
    error->hide();
    return error;
}

QPushButton* button(const QString& text, QWidget* parent) {
    auto* plain = new QPushButton(L::t(text), parent);
    plain->setCursor(Qt::PointingHandCursor);
    return plain;
}

QPushButton* accentButton(const QString& text, QWidget* parent) {
    auto* accent = button(text, parent);
    accent->setObjectName("accent");
    return accent;
}

namespace {

// Calls back when the widget's palette changes: the system went light or dark.
class PaletteWatch : public QObject {
public:
    PaletteWatch(QWidget* widget, std::function<void()> changed) : QObject(widget), changed_(std::move(changed)) { widget->installEventFilter(this); }

protected:
    bool eventFilter(QObject* watched, QEvent* event) override {
        if (event->type() == QEvent::PaletteChange) {
            changed_();
        }
        return QObject::eventFilter(watched, event);
    }

private:
    std::function<void()> changed_;
};

}

void onPaletteChange(QWidget* widget, std::function<void()> changed) {
    new PaletteWatch(widget, std::move(changed));
}

QToolButton* iconButton(Glyph glyph, const QString& tip, QWidget* parent) {
    auto* tool = new QToolButton(parent);
    tool->setIcon(glyphIcon(glyph, tool->palette().color(QPalette::ButtonText)));
    onPaletteChange(tool, [tool, glyph] { tool->setIcon(glyphIcon(glyph, tool->palette().color(QPalette::ButtonText))); });
    tool->setIconSize(QSize(20, 20));
    tool->setToolTip(L::t(tip));
    tool->setAccessibleName(L::t(tip));
    tool->setCursor(Qt::PointingHandCursor);
    tool->setMinimumSize(36, 32);
    return tool;
}

QFrame* card(const QString& title, const QString& caption, const std::vector<QPushButton*>& buttons, const QString& platform, QWidget* parent) {
    auto* frame = new QFrame(parent);
    frame->setObjectName("card");
    auto* row = new QHBoxLayout(frame);
    row->setContentsMargins(16, 14, 16, 14);
    row->setSpacing(14);
    if (!platform.isEmpty()) {
        auto* mark = new QLabel(frame);
        mark->setPixmap(platformIcon(platform, accentColor(frame), 28).pixmap(28, 28));
        onPaletteChange(mark, [mark, frame, platform] { mark->setPixmap(platformIcon(platform, accentColor(frame), 28).pixmap(28, 28)); });
        mark->setFixedSize(28, 28);
        row->addWidget(mark);
    }
    auto* text = new QVBoxLayout;
    text->setSpacing(2);
    auto* name = new QLabel(L::t(title), frame);
    QFont font = name->font();
    font.setWeight(QFont::DemiBold);
    name->setFont(font);
    name->setWordWrap(true);
    text->addWidget(name);
    if (!caption.isEmpty()) {
        text->addWidget(noteLabel(caption, frame));
    }
    row->addLayout(text, 1);
    for (auto* each : buttons) {
        each->setParent(frame);
        row->addWidget(each);
    }
    return frame;
}

QFrame* settingRow(const QString& title, const QString& note, QWidget* control, QWidget* parent, QLabel** noteOut) {
    auto* frame = new QFrame(parent);
    frame->setObjectName("card");
    auto* row = new QHBoxLayout(frame);
    row->setContentsMargins(16, 12, 16, 12);
    row->setSpacing(16);
    auto* text = new QVBoxLayout;
    text->setSpacing(2);
    auto* name = new QLabel(L::t(title), frame);
    name->setWordWrap(true);
    text->addWidget(name);
    if (!note.isEmpty() || noteOut != nullptr) {
        auto* noteText = noteLabel(note, frame);
        noteText->setVisible(!note.isEmpty());
        text->addWidget(noteText);
        if (noteOut != nullptr) {
            *noteOut = noteText;
        }
    }
    row->addLayout(text, 1);
    if (control != nullptr) {
        control->setParent(frame);
        row->addWidget(control, 0, Qt::AlignVCenter);
    }
    return frame;
}

QVBoxLayout* cardColumn(QFrame*& frame, QWidget* parent) {
    frame = new QFrame(parent);
    frame->setObjectName("card");
    auto* column = new QVBoxLayout(frame);
    column->setContentsMargins(16, 14, 16, 14);
    column->setSpacing(10);
    return column;
}

QWidget* emptyState(const QString& title, const QString& hint, QWidget* parent, QLabel** titleOut, QLabel** hintOut) {
    auto* empty = new QWidget(parent);
    auto* column = new QVBoxLayout(empty);
    column->addStretch();
    auto* titleLabel = pageTitle(title, empty);
    titleLabel->setAlignment(Qt::AlignCenter);
    auto* hintLabel = noteLabel(hint, empty);
    hintLabel->setAlignment(Qt::AlignCenter);
    column->addWidget(titleLabel);
    column->addWidget(hintLabel);
    column->addStretch();
    if (titleOut != nullptr) *titleOut = titleLabel;
    if (hintOut != nullptr) *hintOut = hintLabel;
    return empty;
}

QVBoxLayout* scrollColumn(QScrollArea*& scroll, QWidget* parent, int maxWidth) {
    scroll = new QScrollArea(parent);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    scroll->viewport()->setAutoFillBackground(false);
    auto* holder = new QWidget(scroll);
    holder->setAutoFillBackground(false);
    auto* align = new QHBoxLayout(holder);
    align->setContentsMargins(0, 0, 8, 0);
    auto* host = new QWidget(holder);
    host->setMaximumWidth(maxWidth);
    auto* column = new QVBoxLayout(host);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    align->addWidget(host, 1);
    align->addStretch(0);
    scroll->setWidget(holder);
    return column;
}

ActionRow actionRow(const QString& title, QWidget* parent) {
    ActionRow row;
    QVBoxLayout* column = cardColumn(row.frame, parent);
    auto* line = new QHBoxLayout;
    line->setSpacing(12);
    auto* text = new QVBoxLayout;
    text->setSpacing(2);
    row.title = label(title, row.frame);
    row.state = noteLabel("", row.frame);
    text->addWidget(row.title);
    text->addWidget(row.state);
    line->addLayout(text, 1);
    row.controls = new QHBoxLayout;
    row.controls->setSpacing(8);
    line->addLayout(row.controls);
    column->addLayout(line);
    row.error = errorLabel(row.frame);
    column->addWidget(row.error);
    row.below = new QVBoxLayout;
    row.below->setContentsMargins(0, 0, 0, 0);
    column->addLayout(row.below);
    return row;
}

ActionRow listRow(const QString& title, Glyph glyph, const QColor& tint, QWidget* parent) {
    ActionRow row;
    row.frame = new QFrame(parent);
    row.frame->setObjectName("listRow");
    auto* column = new QVBoxLayout(row.frame);
    column->setContentsMargins(14, 9, 14, 9);
    column->setSpacing(6);
    auto* line = new QHBoxLayout;
    line->setSpacing(12);
    if (tint.isValid()) {
        // A line glyph in the text colour, as the sidebar's icons: the window's own style, not coloured tiles.
        auto* icon = new QLabel(row.frame);
        row.icon = icon;
        icon->setFixedSize(22, 22);
        const auto paint = [icon, glyph] { icon->setPixmap(glyphIcon(glyph, icon->palette().color(QPalette::WindowText), 22).pixmap(22, 22)); };
        paint();
        onPaletteChange(icon, paint);
        line->addWidget(icon, 0, Qt::AlignVCenter);
    }
    auto* text = new QVBoxLayout;
    text->setSpacing(0);
    row.title = label(title, row.frame);
    row.title->setWordWrap(false);
    row.state = noteLabel("", row.frame);
    QFont small = row.state->font();
    small.setPointSizeF(small.pointSizeF() * 0.92);
    row.state->setFont(small);
    text->addWidget(row.title);
    text->addWidget(row.state);
    line->addLayout(text, 1);
    row.controls = new QHBoxLayout;
    row.controls->setSpacing(8);
    line->addLayout(row.controls);
    column->addLayout(line);
    row.error = errorLabel(row.frame);
    column->addWidget(row.error);
    row.below = new QVBoxLayout;
    row.below->setContentsMargins(tint.isValid() ? 34 : 0, 0, 0, 0);
    row.below->setSpacing(6);
    column->addLayout(row.below);
    return row;
}

QFrame* boxedList(QVBoxLayout*& rows, QWidget* parent) {
    auto* frame = new QFrame(parent);
    frame->setObjectName("card");
    rows = new QVBoxLayout(frame);
    rows->setContentsMargins(0, 2, 0, 2);
    rows->setSpacing(0);
    return frame;
}

void separate(QWidget* row) {
    row->setProperty("separated", true);
    row->style()->unpolish(row);
    row->style()->polish(row);
}

QFrame* listSetting(const QString& title, QWidget* control, QWidget* parent) {
    ActionRow row = listRow(title, Glyph::Info, QColor(), parent);
    row.state->hide();
    row.controls->addWidget(control);
    return row.frame;
}

void setRowError(const ActionRow& row, const QString& text) {
    row.error->setText(text);
    row.error->setVisible(!text.isEmpty());
}

void fitToCurrent(QStackedWidget* stack) {
    const auto fit = [stack](int current) {
        // QStackedLayout takes the minimum height of every page, hidden ones too, unless their maximum is lower.
        for (int index = 0; index < stack->count(); ++index) {
            QWidget* page = stack->widget(index);
            page->setSizePolicy(QSizePolicy::Preferred, index == current ? QSizePolicy::Preferred : QSizePolicy::Ignored);
            page->setMaximumHeight(index == current ? QWIDGETSIZE_MAX : 0);
        }
        stack->setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Maximum);
        stack->updateGeometry();
    };
    QObject::connect(stack, &QStackedWidget::currentChanged, stack, fit);
    fit(stack->currentIndex());
}

Switch::Switch(QWidget* parent) : QAbstractButton(parent) {
    setCheckable(true);
    setCursor(Qt::PointingHandCursor);
    setSizePolicy(QSizePolicy::Fixed, QSizePolicy::Fixed);
}

QSize Switch::sizeHint() const {
    return {44, 24};
}

void Switch::slide() {
    auto* animation = new QVariantAnimation(this);
    animation->setDuration(120);
    animation->setStartValue(position_);
    animation->setEndValue(isChecked() ? 1.0 : 0.0);
    connect(animation, &QVariantAnimation::valueChanged, this, [this](const QVariant& value) {
        position_ = value.toReal();
        update();
    });
    animation->start(QAbstractAnimation::DeleteWhenStopped);
}

void Switch::checkStateSet() {
    QAbstractButton::checkStateSet();
    // Set from code: no slide, the switch just shows the value.
    position_ = isChecked() ? 1.0 : 0.0;
    update();
}

void Switch::nextCheckState() {
    QAbstractButton::nextCheckState();
    slide();
}

void Switch::paintEvent(QPaintEvent*) {
    QPainter painter(this);
    painter.setRenderHint(QPainter::Antialiasing);
    const QRectF track(1, 1, width() - 2, height() - 2);
    QColor off = palette().color(QPalette::WindowText);
    off.setAlphaF(0.28);
    const QColor on = palette().color(QPalette::Highlight);
    QColor fill(
        static_cast<int>(off.red() + (on.red() - off.red()) * position_),
        static_cast<int>(off.green() + (on.green() - off.green()) * position_),
        static_cast<int>(off.blue() + (on.blue() - off.blue()) * position_));
    fill.setAlphaF(off.alphaF() + (1.0 - off.alphaF()) * position_);
    if (!isEnabled()) {
        fill.setAlphaF(fill.alphaF() * 0.5);
    }
    painter.setPen(Qt::NoPen);
    painter.setBrush(fill);
    painter.drawRoundedRect(track, track.height() / 2, track.height() / 2);
    const qreal knob = track.height() - 6;
    const qreal x = track.left() + 3 + (track.width() - knob - 6) * position_;
    painter.setBrush(Qt::white);
    painter.drawEllipse(QRectF(x, track.top() + 3, knob, knob));
}

void clearLayout(QLayout* layout) {
    if (layout == nullptr) {
        return;
    }
    while (QLayoutItem* item = layout->takeAt(0)) {
        if (QWidget* widget = item->widget()) {
            // Hidden at once: until it is deleted it would still draw over what replaces it.
            widget->hide();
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

void DeviceListWidget::paintEvent(QPaintEvent* event) {
    QListWidget::paintEvent(event);
    if (count() != 0) {
        return;
    }
    // An empty list says so instead of leaving a blank column.
    QPainter painter(viewport());
    painter.setPen(secondaryColor(this));
    painter.drawText(viewport()->rect().adjusted(12, 16, -12, -16), Qt::AlignHCenter | Qt::AlignTop | Qt::TextWordWrap, L::t("No devices nearby."));
}

QString DeviceListWidget::selectedId() const {
    auto* current = currentItem();
    return current == nullptr ? QString() : current->data(DeviceRowDelegate::IdRole).toString();
}

void DeviceRowDelegate::paint(QPainter* painter, const QStyleOptionViewItem& option, const QModelIndex& index) const {
    painter->save();
    painter->setRenderHint(QPainter::Antialiasing);
    const QRect area = option.rect.adjusted(2, 2, -2, -2);
    const QPalette& palette = option.palette;
    const bool selected = option.state & QStyle::State_Selected;
    const bool hovered = option.state & QStyle::State_MouseOver;
    if (selected || hovered) {
        QColor fill = palette.color(QPalette::Highlight);
        fill.setAlphaF(selected ? 0.16 : 0.07);
        QPainterPath path;
        path.addRoundedRect(area, 10, 10);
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
    secondary.setAlphaF(0.62);
    painter->setFont(option.font);
    painter->setPen(secondary);
    const QFontMetrics metrics(option.font);
    const QString summary = metrics.elidedText(L::t(index.data(SummaryRole).toString()), Qt::ElideRight, text.width());
    painter->drawText(QRect(text.left(), text.top() + nameMetrics.height() + 2, text.width(), metrics.height()), Qt::AlignLeft | Qt::AlignVCenter, summary);

    painter->restore();
}

QSize DeviceRowDelegate::sizeHint(const QStyleOptionViewItem& option, const QModelIndex&) const {
    const QFontMetrics metrics(option.font);
    return {option.rect.width(), metrics.height() * 2 + 26};
}

}
