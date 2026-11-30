#include "DeviceMenu.hpp"

#include "L.hpp"
#include "ui/Icons.hpp"
#include "ui/Ui.hpp"

#include <QEvent>
#include <QMenu>

#include <algorithm>

namespace nexus {

DeviceMenu::DeviceMenu(QWidget* parent) : QToolButton(parent) {
    setObjectName("deviceMenu");
    setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
    setPopupMode(QToolButton::InstantPopup);
    setIconSize(QSize(20, 20));
    setCursor(Qt::PointingHandCursor);
    menu_ = new QMenu(this);
    menu_->setObjectName("deviceMenuList");
    setMenu(menu_);
    dress();
}

void DeviceMenu::setEntries(const std::vector<MenuEntry>& entries, const QString& chosen) {
    QString key = chosen;
    for (const auto& entry : entries) {
        key += '\n' + entry.id + '\t' + entry.name + '\t' + entry.platform + (entry.online ? "\t1" : "\t0");
    }
    if (key == shown_) {
        return;
    }
    shown_ = key;
    entries_ = entries;
    chosen_ = chosen;
    menu_->clear();
    const QColor text = palette().color(QPalette::WindowText);
    for (const auto& entry : entries_) {
        const QString name = entry.online ? entry.name : entry.name + "  · " + L::t("not online");
        QAction* action = menu_->addAction(platformIcon(entry.platform, markColor(entry.platform, text), 20), name);
        action->setCheckable(true);
        action->setChecked(entry.id == chosen_);
        const QString id = entry.id;
        connect(action, &QAction::triggered, this, [this, id] {
            if (id != chosen_) {
                emit picked(id);
            }
        });
    }
    if (entries_.empty()) {
        menu_->addAction(L::t("No devices"))->setEnabled(false);
    }
    dress();
}

void DeviceMenu::dress() {
    const QColor text = palette().color(QPalette::WindowText);
    const auto found = std::find_if(entries_.begin(), entries_.end(), [this](const MenuEntry& entry) { return entry.id == chosen_; });
    if (found == entries_.end()) {
        setIcon(QIcon());
        setText(L::t("No devices") + "  ▾");
        setEnabled(!entries_.empty());
        return;
    }
    setEnabled(true);
    setIcon(platformIcon(found->platform, markColor(found->platform, text), 20));
    setText((found->online ? found->name : found->name + "  · " + L::t("not online")) + "  ▾");
}

void DeviceMenu::changeEvent(QEvent* event) {
    QToolButton::changeEvent(event);
    if (event->type() == QEvent::PaletteChange) {
        shown_ = "\x01";
        setEntries(std::vector<MenuEntry>(entries_), chosen_);
    }
}

}
