#pragma once

#include "ui/Icons.hpp"

#include <QAbstractButton>
#include <QString>
#include <QWidget>

#include <map>
#include <vector>

class QLabel;
class QPushButton;
class QToolButton;
class QVBoxLayout;

namespace nexus {

struct SidebarDevice {
    QString id;
    QString name;
    QString platform;
    bool online = false;
    // "82%", or empty when the device has no battery or has not said.
    QString battery;
};

// One confirmed device under My devices: its platform mark in the platform's colour with a green dot
// while it is online, its name, and its charge at the right.
class SidebarDeviceRow : public QAbstractButton {
    Q_OBJECT

public:
    explicit SidebarDeviceRow(QWidget* parent = nullptr);
    void setDevice(const SidebarDevice& device);
    const QString& id() const { return device_.id; }
    QSize sizeHint() const override;

protected:
    void paintEvent(QPaintEvent* event) override;
    void enterEvent(QEnterEvent* event) override;
    void leaveEvent(QEvent* event) override;

private:
    SidebarDevice device_;
    bool hovered_ = false;
};

// The pane on the left, as an AdwNavigationSplitView sidebar: the logo, the five sections (Devices,
// Share, Screen, Phone, and Settings at the bottom), and My devices under them.
class Sidebar : public QWidget {
    Q_OBJECT

public:
    explicit Sidebar(QWidget* parent = nullptr);

    // A section key: devices, share, screen, phone, or settings. A device id marks its row under My devices instead.
    void setCurrent(const QString& section, const QString& device = {});
    void setSectionVisible(const QString& section, bool visible);
    void setDeviceName(const QString& name);
    // A small count next to a section, such as devices waiting or new notifications. Zero hides it.
    void setBadge(const QString& section, int count);
    void setDevices(const std::vector<SidebarDevice>& devices);

signals:
    void sectionChosen(QString section);
    void deviceChosen(QString id);

protected:
    void changeEvent(QEvent* event) override;

private:
    QPushButton* addSection(const QString& key, const QString& title, Glyph glyph, QVBoxLayout* into);
    void tint();

    QLabel* device_ = nullptr;
    QToolButton* myDevices_ = nullptr;
    QVBoxLayout* deviceRows_ = nullptr;
    std::vector<SidebarDeviceRow*> rows_;
    struct Item {
        QPushButton* button = nullptr;
        QString title;
        Glyph glyph = Glyph::Gear;
        int badge = 0;
    };
    std::map<QString, Item> items_;
    QString current_ = "devices";
    QString currentDevice_;
};

}
