#pragma once

#include "Icons.hpp"

#include <QFrame>
#include <QListWidget>
#include <QString>
#include <QStyledItemDelegate>

#include <vector>

class QLabel;
class QLayout;
class QPushButton;
class QToolButton;

namespace nexus {

// Shared look for every page, after the Windows app: titles, notes, cards, buttons.
QColor accentColor(const QWidget* widget);
QColor secondaryColor(const QWidget* widget);
QLabel* pageTitle(const QString& text, QWidget* parent = nullptr);
QLabel* sectionTitle(const QString& text, QWidget* parent = nullptr);
QLabel* noteLabel(const QString& text, QWidget* parent = nullptr);
QLabel* errorLabel(QWidget* parent = nullptr);
QPushButton* accentButton(const QString& text, QWidget* parent = nullptr);
QToolButton* iconButton(Glyph glyph, const QString& tip, QWidget* parent = nullptr);
QFrame* card(const QString& title, const QString& caption, const std::vector<QPushButton*>& buttons, const QString& platform = {}, QWidget* parent = nullptr);
void clearLayout(QLayout* layout);

struct ListRow {
    QString id;
    QString name;
    QString summary;
    QString platform;
};

// A side list of devices: platform mark, name, summary, and a line between rows.
class DeviceListWidget : public QListWidget {
    Q_OBJECT

public:
    explicit DeviceListWidget(QWidget* parent = nullptr);
    void setRows(const std::vector<ListRow>& rows, const QString& selectedId);
    QString selectedId() const;

signals:
    void picked(QString id);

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
