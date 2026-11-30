#pragma once

#include <QDBusVariant>
#include <QObject>
#include <QString>

class QApplication;

namespace nexus {

// Light or dark as GNOME says (Settings › Appearance), read at start and followed while Nexus runs:
// the desktop portal's color-scheme, else GNOME's own color-scheme or a dark GTK theme.
class SystemTheme : public QObject {
    Q_OBJECT

public:
    explicit SystemTheme(QApplication& app);
    bool dark() const { return dark_; }

private slots:
    void settingChanged(const QString& group, const QString& key, const QDBusVariant& value);

private:
    void apply(bool dark);

    QApplication& app_;
    bool dark_ = false;
};

// What the portal's color-scheme or GNOME's settings mean: true for dark. Kept apart for the test.
bool darkFrom(int portalScheme, const QString& gnomeScheme, const QString& gtkTheme);

}
