#pragma once

#include <QMap>
#include <QObject>
#include <QString>

class QTimer;

namespace nexus {

// Keeps the real monitors' modes while a virtual display is added. GNOME stores monitor layouts per set of
// monitors; for a set that includes a new virtual monitor it has none and falls back to each monitor's
// preferred mode, so a 240 Hz monitor dropped to 60 Hz. The modes are remembered before the virtual monitor
// is added and put back through Mutter's DisplayConfig, temporarily: nothing is written to monitors.xml.
class MonitorModes : public QObject {
    Q_OBJECT

public:
    explicit MonitorModes(QObject* parent = nullptr);
    // Before the virtual monitor is added: the mode each real monitor has now, by connector.
    void remember();
    // While the virtual monitor comes and goes, a change of the layout puts the remembered modes back.
    void watch(bool on);

private slots:
    void monitorsChanged();

private:
    void restore();

    QMap<QString, QString> modes_;
    QTimer* settle_ = nullptr;
    bool watching_ = false;
};

}
