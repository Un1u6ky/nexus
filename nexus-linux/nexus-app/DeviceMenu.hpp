#pragma once

#include <QString>
#include <QToolButton>

#include <vector>

class QMenu;

namespace nexus {

struct MenuEntry {
    QString id;
    QString name;
    QString platform;
    bool online = false;
};

// The one device menu of a section, at the right of its title, as a GtkMenuButton with a popover:
// the chosen device's platform mark and name, and the section's devices online in the menu below it.
class DeviceMenu : public QToolButton {
    Q_OBJECT

public:
    explicit DeviceMenu(QWidget* parent = nullptr);

    void setEntries(const std::vector<MenuEntry>& entries, const QString& chosen);
    QString chosen() const { return chosen_; }

signals:
    void picked(QString id);

protected:
    void changeEvent(QEvent* event) override;

private:
    void dress();

    QMenu* menu_ = nullptr;
    std::vector<MenuEntry> entries_;
    QString chosen_;
    QString shown_ = "\x01";
};

}
