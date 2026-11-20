#pragma once

#include "Icons.hpp"

#include <QAbstractButton>
#include <QFrame>
#include <QListWidget>
#include <QString>
#include <QStyledItemDelegate>

#include <vector>

class QApplication;
class QBoxLayout;
class QLabel;
class QLayout;
class QPushButton;
class QScrollArea;
class QToolButton;
class QVBoxLayout;

namespace nexus {

// The colors and the style sheet of the whole window, light or dark.
void applyTheme(QApplication& app, bool dark);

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
QFrame* settingRow(const QString& title, const QString& note, QWidget* control, QWidget* parent = nullptr);
// An empty card to fill: the answer is its column.
QVBoxLayout* cardColumn(QFrame*& frame, QWidget* parent = nullptr);
// The centered title and hint a page shows when it has nothing to list.
QWidget* emptyState(const QString& title, const QString& hint, QWidget* parent = nullptr, QLabel** titleOut = nullptr, QLabel** hintOut = nullptr);
// A page that scrolls: the answer is the column to fill, `scroll` the widget to show.
// The column fills the width of the window; maxWidth narrows it only when a page asks.
QVBoxLayout* scrollColumn(QScrollArea*& scroll, QWidget* parent = nullptr, int maxWidth = QWIDGETSIZE_MAX);
void clearLayout(QLayout* layout);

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
