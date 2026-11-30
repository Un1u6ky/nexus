#include "MonitorModes.hpp"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QList>
#include <QTimer>
#include <QVariantMap>

namespace nexus {

namespace {

const char* kService = "org.gnome.Mutter.DisplayConfig";
const char* kPath = "/org/gnome/Mutter/DisplayConfig";

// One monitor in a logical monitor of ApplyMonitorsConfig: (ssa{sv}).
struct Assignment {
    QString connector;
    QString mode;
    QVariantMap properties;
};

// One logical monitor of ApplyMonitorsConfig: (iiduba(ssa{sv})).
struct Logical {
    int x = 0;
    int y = 0;
    double scale = 1;
    uint transform = 0;
    bool primary = false;
    QList<Assignment> monitors;
};

}

}

Q_DECLARE_METATYPE(nexus::Assignment)
Q_DECLARE_METATYPE(nexus::Logical)

namespace nexus {

namespace {

QDBusArgument& operator<<(QDBusArgument& out, const Assignment& value) {
    out.beginStructure();
    out << value.connector << value.mode << value.properties;
    out.endStructure();
    return out;
}

const QDBusArgument& operator>>(const QDBusArgument& in, Assignment& value) {
    in.beginStructure();
    in >> value.connector >> value.mode >> value.properties;
    in.endStructure();
    return in;
}

QDBusArgument& operator<<(QDBusArgument& out, const Logical& value) {
    out.beginStructure();
    out << value.x << value.y << value.scale << value.transform << value.primary;
    out.beginArray(qMetaTypeId<Assignment>());
    for (const auto& monitor : value.monitors) {
        out << monitor;
    }
    out.endArray();
    out.endStructure();
    return out;
}

const QDBusArgument& operator>>(const QDBusArgument& in, Logical& value) {
    in.beginStructure();
    in >> value.x >> value.y >> value.scale >> value.transform >> value.primary;
    in.beginArray();
    while (!in.atEnd()) {
        Assignment monitor;
        in >> monitor;
        value.monitors << monitor;
    }
    in.endArray();
    in.endStructure();
    return in;
}

struct Monitor {
    QString connector;
    QString current;
    QStringList modes;
    bool builtin = false;
    bool virtualMonitor = false;
};

struct State {
    uint serial = 0;
    QList<Monitor> monitors;
    // The logical monitors as they are now: position, scale, transform, primary, and their connectors.
    QList<Logical> logical;
    bool ok = false;
};

State readState() {
    State state;
    const QDBusMessage reply = QDBusConnection::sessionBus().call(QDBusMessage::createMethodCall(kService, kPath, kService, "GetCurrentState"), QDBus::Block, 2000);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().size() < 3) {
        return state;
    }
    state.serial = reply.arguments().at(0).toUInt();
    // a((ssss)a(siiddada{sv})a{sv})
    const QDBusArgument monitors = reply.arguments().at(1).value<QDBusArgument>();
    monitors.beginArray();
    while (!monitors.atEnd()) {
        Monitor monitor;
        monitors.beginStructure();
        monitors.beginStructure();
        QString vendor, product, serial;
        monitors >> monitor.connector >> vendor >> product >> serial;
        monitors.endStructure();
        monitor.virtualMonitor = vendor == "MetaVendor" || monitor.connector.startsWith("Meta-");
        monitors.beginArray();
        while (!monitors.atEnd()) {
            QString id;
            int width = 0, height = 0;
            double rate = 0, preferredScale = 0;
            QList<double> scales;
            QVariantMap properties;
            monitors.beginStructure();
            monitors >> id >> width >> height >> rate >> preferredScale >> scales >> properties;
            monitors.endStructure();
            monitor.modes << id;
            if (properties.value("is-current").toBool()) {
                monitor.current = id;
            }
        }
        monitors.endArray();
        QVariantMap properties;
        monitors >> properties;
        monitor.builtin = properties.value("is-builtin").toBool();
        monitors.endStructure();
        state.monitors << monitor;
    }
    monitors.endArray();
    // a(iiduba(ssss)a{sv})
    const QDBusArgument logical = reply.arguments().at(2).value<QDBusArgument>();
    logical.beginArray();
    while (!logical.atEnd()) {
        Logical entry;
        logical.beginStructure();
        logical >> entry.x >> entry.y >> entry.scale >> entry.transform >> entry.primary;
        logical.beginArray();
        while (!logical.atEnd()) {
            QString connector, vendor, product, serial;
            logical.beginStructure();
            logical >> connector >> vendor >> product >> serial;
            logical.endStructure();
            entry.monitors << Assignment{connector, {}, {}};
        }
        logical.endArray();
        QVariantMap properties;
        logical >> properties;
        logical.endStructure();
        state.logical << entry;
    }
    logical.endArray();
    state.ok = true;
    return state;
}

}

MonitorModes::MonitorModes(QObject* parent) : QObject(parent) {
    qDBusRegisterMetaType<Assignment>();
    qDBusRegisterMetaType<QList<Assignment>>();
    qDBusRegisterMetaType<Logical>();
    qDBusRegisterMetaType<QList<Logical>>();
    settle_ = new QTimer(this);
    settle_->setSingleShot(true);
    settle_->setInterval(700);
    connect(settle_, &QTimer::timeout, this, &MonitorModes::restore);
}

void MonitorModes::remember() {
    const State state = readState();
    if (!state.ok) {
        return;
    }
    modes_.clear();
    for (const auto& monitor : state.monitors) {
        if (!monitor.virtualMonitor && !monitor.current.isEmpty()) {
            modes_.insert(monitor.connector, monitor.current);
        }
    }
}

void MonitorModes::watch(bool on) {
    if (on == watching_) {
        return;
    }
    watching_ = on;
    auto bus = QDBusConnection::sessionBus();
    if (on) {
        bus.connect(kService, kPath, kService, "MonitorsChanged", this, SLOT(monitorsChanged()));
        settle_->start();
    } else {
        bus.disconnect(kService, kPath, kService, "MonitorsChanged", this, SLOT(monitorsChanged()));
    }
}

void MonitorModes::monitorsChanged() {
    // GNOME changes the layout in steps; the modes are looked at once it has settled.
    settle_->start();
}

void MonitorModes::restore() {
    if (modes_.isEmpty()) {
        return;
    }
    const State state = readState();
    if (!state.ok) {
        return;
    }
    bool changed = false;
    QMap<QString, QString> modes;
    for (const auto& monitor : state.monitors) {
        QString mode = monitor.current;
        const auto wanted = modes_.constFind(monitor.connector);
        if (wanted != modes_.constEnd() && wanted.value() != monitor.current && monitor.modes.contains(wanted.value())) {
            mode = wanted.value();
            changed = true;
        }
        modes.insert(monitor.connector, mode);
    }
    if (!changed) {
        return;
    }
    QList<Logical> logical = state.logical;
    for (auto& entry : logical) {
        for (auto& monitor : entry.monitors) {
            monitor.mode = modes.value(monitor.connector);
        }
    }
    QDBusMessage apply = QDBusMessage::createMethodCall(kService, kPath, kService, "ApplyMonitorsConfig");
    // Method 1: temporary. The person's saved layouts in monitors.xml stay as they are.
    apply << state.serial << 1u << QVariant::fromValue(logical) << QVariantMap();
    const QDBusMessage reply = QDBusConnection::sessionBus().call(apply, QDBus::Block, 3000);
    if (reply.type() == QDBusMessage::ErrorMessage) {
        qWarning("Monitor modes not put back: %s", qPrintable(reply.errorMessage()));
    }
}

}
