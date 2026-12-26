#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QList>
#include <QMap>
#include <QString>
#include <QStringList>

namespace nexus {

// One request sent to a trusted phone. Requests, call state and cursors belong to the live
// session; only the local copies (history, conversations, drafts) are saved to disk.
struct PhoneRequest {
    QString feature, kind, thread, cursor;
    qint64 deadline = 0;
};

// One instance per trusted phone. A reply is matched by this phone and its requestId, never
// across devices.
struct PhoneSync {
    QMap<QString, PhoneRequest> pending;
    // The live call event from the phone: callId, state, direction, number, name?, app?, since, actions.
    QJsonObject call;
    // Phone call log (up to 500) and numbers dialled from this PC / missed on an iPhone (30).
    QJsonArray history, recent;
    // SMS threads, messages (tagged with threadId), local outgoing SMS and old compose drafts.
    QJsonArray threads, messages, outbox, drafts;
    QString historyCursor, threadsCursor, before, thread;

    // A request for a page of call history, SMS threads, or one SMS thread.
    QJsonObject page(const QString& kind, bool more) const;
    // Remembers a sent request until its reply or 15 s timeout. A fresh page supersedes the
    // earlier request of the same kind for this phone.
    void track(const QJsonObject& request, qint64 now);
    QStringList expired(qint64 now) const;
    // Applies a history, threads, thread, status or result reply. False when it does not match.
    bool accept(const QJsonObject& reply);
    // Applies a calls state/ringing/ended event. True when the visible call changed.
    bool updateCall(const QJsonObject& event);
    // Applies a messages incoming event, updating the thread preview and unread count.
    bool incoming(const QJsonObject& event);
    // Remembers a dial request, a sent SMS, or a compose draft in its local copy.
    void record(const QJsonObject& request, qint64 now);
    // Remembers a missed call shown by an iPhone notification.
    void addRecent(const QJsonObject& item);
    // A sent SMS whose request timed out: unknown whether the phone sent it, never "Delivered".
    bool timeoutMessage(const QString& messageId);
    // Clears one feature's local copy, pending requests and, unless `keepCall`, the live call.
    // True when anything was removed.
    bool clear(const QString& feature, bool keepCall = false);
    // Clears the local call log and dialled numbers, cancelling only a pending history page.
    bool clearCallsCopy();
    void load(const QString& path);
    bool save(const QString& path) const;
};

}
