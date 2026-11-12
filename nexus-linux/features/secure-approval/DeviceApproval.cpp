#include "DeviceApproval.hpp"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusVariant>
#include <QFile>
#include <QVariantMap>

#include <unistd.h>

namespace nexus {
namespace {

constexpr const char* kAction = "local.nexus.pair";

// polkit identifies a process by pid and its start time from /proc.
quint64 processStartTime() {
    QFile stat("/proc/self/stat");
    if (!stat.open(QIODevice::ReadOnly)) {
        return 0;
    }
    const QByteArray text = stat.readAll();
    const int close = text.lastIndexOf(')');
    const QList<QByteArray> fields = text.mid(close + 2).split(' ');
    // Field 22 overall, 20 after the name and state.
    return fields.size() > 19 ? fields.at(19).toULongLong() : 0;
}

struct Subject {
    QString kind;
    QVariantMap details;
};

QDBusArgument& operator<<(QDBusArgument& argument, const Subject& subject) {
    argument.beginStructure();
    argument << subject.kind << subject.details;
    argument.endStructure();
    return argument;
}

const QDBusArgument& operator>>(const QDBusArgument& argument, Subject& subject) {
    argument.beginStructure();
    argument >> subject.kind >> subject.details;
    argument.endStructure();
    return argument;
}

}
}

Q_DECLARE_METATYPE(nexus::Subject)

namespace nexus {

void DeviceApproval::confirm(const QString&, std::function<void(ApprovalOutcome)> done) {
    qDBusRegisterMetaType<Subject>();
    // Qt marshals a{ss} only once the type is registered; without it the call never left this process.
    qDBusRegisterMetaType<QMap<QString, QString>>();
    Subject subject;
    subject.kind = "unix-process";
    subject.details.insert("pid", QVariant::fromValue(static_cast<quint32>(getpid())));
    subject.details.insert("start-time", QVariant::fromValue(processStartTime()));
    // polkit lets only root or the action's owner pass details such as its own message, so the
    // password dialog shows the message of the local.nexus.pair action.
    const QMap<QString, QString> details;

    QDBusMessage call = QDBusMessage::createMethodCall(
        "org.freedesktop.PolicyKit1",
        "/org/freedesktop/PolicyKit1/Authority",
        "org.freedesktop.PolicyKit1.Authority",
        "CheckAuthorization");
    call << QVariant::fromValue(subject) << QString(kAction) << QVariant::fromValue(details) << quint32(1) << QString();
    // The password dialog waits for the person, so the call must not time out.
    auto pending = QDBusConnection::systemBus().asyncCall(call, 10 * 60 * 1000);
    auto* watcher = new QDBusPendingCallWatcher(pending, this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [done = std::move(done)](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() == QDBusMessage::ErrorMessage) {
            qWarning("Pairing approval: polkit answered %s: %s", qPrintable(reply.errorName()), qPrintable(reply.errorMessage()));
            done(approvalOutcome(false, false, (reply.errorName() + " " + reply.errorMessage()).toStdString()));
            return;
        }
        bool authorized = false;
        bool challenge = false;
        if (!reply.arguments().isEmpty()) {
            const QDBusArgument result = reply.arguments().first().value<QDBusArgument>();
            result.beginStructure();
            result >> authorized >> challenge;
            QMap<QString, QString> extra;
            result >> extra;
            result.endStructure();
            const bool dismissed = extra.value("polkit.dismissed") == "true";
            done(approvalOutcome(authorized, dismissed, {}));
            return;
        }
        done(ApprovalOutcome::Failed);
    });
}

}
