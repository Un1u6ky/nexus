#pragma once

#include "Icons.hpp"

#include <QAbstractButton>
#include <QFrame>
#include <QListWidget>
#include <QString>
#include <QStyledItemDelegate>

#include <functional>
#include <vector>

class QApplication;
class QBoxLayout;
class QHBoxLayout;
class QLabel;
class QLayout;
class QPushButton;
class QScrollArea;
class QStackedWidget;
class QToolButton;
class QVBoxLayout;

namespace nexus {

// The colors and the style sheet of the whole window, light or dark.
void applyTheme(QApplication& app, bool dark);
// The colours of the theme now on, for what paints itself.
struct ThemeColors {
    QColor window;
    QColor sidebar;
    QColor stroke;
};
const ThemeColors& themeColors();

// Shared look for every page: titles, notes, cards, buttons. Every text given to these
// helpers goes through L::t, so a page passes the English text.
QColor accentColor(const QWidget* widget);
QColor secondaryColor(const QWidget* widget);
QLabel* pageTitle(const QString& text, QWidget* parent = nullptr);
QLabel* sectionTitle(const QString& text, QWidget* parent = nullptr);
QLabel* noteLabel(const QString& text, QWidget* parent = nullptr);
QLabel* label(const QString& text, QWidget* parent = nullptr);
QLabel* errorLabel(QWidget* parent = nullptr);
QPushButton* button(const QString& text, QWidget* parent = nullptr);
QPushButton* accentButton(const QString& text, QWidget* parent = nullptr);
QToolButton* iconButton(Glyph glyph, const QString& tip, QWidget* parent = nullptr);
QFrame* card(const QString& title, const QString& caption, const std::vector<QPushButton*>& buttons, const QString& platform = {}, QWidget* parent = nullptr);
// A card with a title and a note on the left and one control on the right, as in Settings.
// `noteOut`, when given, gets the note's label, so the row can say something else later.
QFrame* settingRow(const QString& title, const QString& note, QWidget* control, QWidget* parent = nullptr, QLabel** noteOut = nullptr);
// A row of a group, as on Windows' Camera and sound: a title and a state line on the left, its buttons on the
// right, a red line for its own error under it, and room for more (a level meter, a picture) at the bottom.
struct ActionRow {
    QFrame* frame = nullptr;
    QLabel* title = nullptr;
    QLabel* state = nullptr;
    QHBoxLayout* controls = nullptr;
    QLabel* error = nullptr;
    QVBoxLayout* below = nullptr;
    // The glyph on the left of a listRow, when it has one.
    QLabel* icon = nullptr;
};
ActionRow actionRow(const QString& title, QWidget* parent = nullptr);
// The same row without a card of its own, for a boxed list as on the Mac: a line glyph in the text colour on
// the left (when `tint` is valid; its colour is not used), the title and its state line, the buttons on the right. Rows are
// put into a boxedList; every row but the first gets a line above it with separate().
ActionRow listRow(const QString& title, Glyph glyph = Glyph::Info, const QColor& tint = QColor(), QWidget* parent = nullptr);
// A card that holds rows one under the other, with no gaps: the answer is its column.
QFrame* boxedList(QVBoxLayout*& rows, QWidget* parent = nullptr);
// Draws a thin line above a row of a boxed list.
void separate(QWidget* row);
// A row of a boxed list with a title on the left and one control on the right, as settingRow but listed.
QFrame* listSetting(const QString& title, QWidget* control, QWidget* parent = nullptr);
// Shows an error under a row, or hides the line when the text is empty. The text is already translated.
void setRowError(const ActionRow& row, const QString& text);
// An empty card to fill: the answer is its column.
QVBoxLayout* cardColumn(QFrame*& frame, QWidget* parent = nullptr);
// The centered title and hint a page shows when it has nothing to list.
QWidget* emptyState(const QString& title, const QString& hint, QWidget* parent = nullptr, QLabel** titleOut = nullptr, QLabel** hintOut = nullptr);
// A page that scrolls: the answer is the column to fill, `scroll` the widget to show.
// The column fills the width of the window; maxWidth narrows it only when a page asks.
QVBoxLayout* scrollColumn(QScrollArea*& scroll, QWidget* parent = nullptr, int maxWidth = QWIDGETSIZE_MAX);
void clearLayout(QLayout* layout);
// Calls `changed` whenever the widget's palette changes, as when the system goes light or dark.
void onPaletteChange(QWidget* widget, std::function<void()> changed);
// A QStackedWidget is as tall as its tallest page. This makes it as tall as the page it shows,
// so a short "waiting" line does not leave the room of the hidden panel under it.
void fitToCurrent(QStackedWidget* stack);

// An on/off switch, as on the phone and Windows apps.
class Switch : public QAbstractButton {
    Q_OBJECT

public:
    explicit Switch(QWidget* parent = nullptr);
    QSize sizeHint() const override;

protected:
    void paintEvent(QPaintEvent* event) override;
    void checkStateSet() override;
    void nextCheckState() override;

private:
    void slide();
    qreal position_ = 0;
};

struct ListRow {
    QString id;
    QString name;
    QString summary;
    QString platform;
};

// A side list of devices: platform mark, name, and summary.
class DeviceListWidget : public QListWidget {
    Q_OBJECT

public:
    explicit DeviceListWidget(QWidget* parent = nullptr);
    void setRows(const std::vector<ListRow>& rows, const QString& selectedId);
    QString selectedId() const;

signals:
    void picked(QString id);

protected:
    void paintEvent(QPaintEvent* event) override;

private:
    bool filling_ = false;
};

class DeviceRowDelegate : public QStyledItemDelegate {
public:
    using QStyledItemDelegate::QStyledItemDelegate;
    void paint(QPainter* painter, const QStyleOptionViewItem& option, const QModelIndex& index) const override;
    QSize sizeHint(const QStyleOptionViewItem& option, const QModelIndex& index) const override;

    static constexpr int SummaryRole = Qt::UserRole + 1;
    static constexpr int PlatformRole = Qt::UserRole + 2;
    static constexpr int IdRole = Qt::UserRole;
};

}
