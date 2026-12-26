#include "PhoneSync.hpp"

#include "CallRules.hpp"
#include "SmsRules.hpp"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QSaveFile>
#include <QSet>

#include <algorithm>

namespace nexus {
namespace {

// Keeps the newest copy when pages overlap or a push races a page.
void merge(QJsonArray& rows, const QJsonArray& additions, const QString& key, int limit) {
    QSet<QString> seen;
    QList<QJsonObject> sorted;
    for (const auto& source : {additions, rows}) {
        for (const auto& value : source) {
            const auto row = value.toObject();
            const auto id = row[key].toString();
            if (id.isEmpty() || seen.contains(id)) continue;
            seen.insert(id);
            sorted.append(row);
        }
    }
    std::stable_sort(sorted.begin(), sorted.end(), [](const auto& a, const auto& b) {
        return a["time"].toDouble() > b["time"].toDouble();
    });
    rows = {};
    for (const auto& row : sorted) {
        if (rows.size() >= limit) break;
        rows.append(row);
    }
}

int outboxIndex(const QJsonArray& outbox, const QString& messageId) {
    for (int i = 0; i < outbox.size(); ++i) {
        if (outbox[i].toObject()["messageId"].toString() == messageId) return i;
    }
    return -1;
}

// Moves one outgoing SMS to a newer state. Keeps error text only for a failed message.
bool delivery(QJsonArray& outbox, const QString& messageId, const QString& state, const QString& error) {
    const int index = outboxIndex(outbox, messageId);
    if (index < 0) return false;
    auto item = outbox[index].toObject();
    std::string next;
    if (!smsStateTransition(item["state"].toString().toStdString(), state.toStdString(), next)) {
        return false;
    }
    item["state"] = QString::fromStdString(next);
    if (next == "failed") {
        item["error"] = error;
    } else {
        item.remove("error");
    }
    outbox[index] = item;
    return true;
}

}

QJsonObject PhoneSync::page(const QString& kind, bool more) const {
    const bool calls = kind == "history";
    QJsonObject request{{"feature", calls ? "calls" : "messages"}, {"kind", kind + "-request"}, {"limit", calls ? 200 : 50}};
    if (kind == "thread") request["threadId"] = thread;
    if (more) {
        if (kind == "thread") request["before"] = before;
        else request["cursor"] = calls ? historyCursor : threadsCursor;
    }
    return request;
}

void PhoneSync::track(const QJsonObject& request, qint64 now) {
    const auto kind = request["kind"].toString();
    const auto id = request["requestId"].toString();
    if (id.isEmpty()) return;
    // A refresh supersedes a load-more reply from an older snapshot.
    if (kind.endsWith("-request")) {
        for (auto it = pending.begin(); it != pending.end();) {
            if (it->kind == kind) it = pending.erase(it);
            else ++it;
        }
    }
    pending.insert(id, {request["feature"].toString(), kind, request["threadId"].toString(),
        request[kind == "thread-request" ? "before" : "cursor"].toString(), now + 15000});
}

QStringList PhoneSync::expired(qint64 now) const {
    QStringList ids;
    for (auto it = pending.begin(); it != pending.end(); ++it) {
        if (it->deadline <= now) ids.append(it.key());
    }
    return ids;
}

bool PhoneSync::accept(const QJsonObject& reply) {
    const auto kind = reply["kind"].toString();
    const auto feature = reply["feature"].toString();
    const auto id = reply["requestId"].toString();
    const auto messageId = reply["messageId"].toString();

    // Delivery reports and the result of a send request carry the SMS id chosen here.
    if (feature == "messages" && (kind == "status" || (kind == "result" && reply.contains("messageId") && reply.contains("state")))) {
        const auto state = reply["state"].toString();
        if (messageId.isEmpty() || (state != "sent" && state != "delivered" && state != "failed")) return false;
        const QString error = state == "failed" ? reply["error"].toString() : QString();
        bool changed = delivery(outbox, messageId, state, error);
        if (!id.isEmpty()) {
            const auto found = pending.find(id);
            if (found != pending.end() && found->feature == "messages" && found->kind == "send") {
                pending.erase(found);
                changed = true;
            }
        }
        return changed;
    }

    if (kind == "error") {
        if (id.isEmpty()) return false;
        bool changed = false;
        const QString reason = reply["reason"].toString();
        const auto found = pending.find(id);
        if (found != pending.end()) {
            const PhoneRequest request = *found;
            pending.erase(found);
            changed = true;
            if (request.feature == "messages" && request.kind == "send") {
                delivery(outbox, id, "failed", reason);
            }
        } else if (feature == "messages" && outboxIndex(outbox, id) >= 0) {
            // The request timed out earlier; a late refusal still tells us the SMS failed.
            changed = delivery(outbox, id, "failed", reason);
        }
        return changed;
    }

    if (kind == "result") {
        if (id.isEmpty() || !reply["ok"].isBool()) return false;
        const bool ok = reply["ok"].toBool();
        const auto found = pending.find(id);
        if (found != pending.end() && found->feature == feature
            && (found->kind == "dial" || found->kind == "compose" || found->kind == "command" || found->kind == "send")) {
            const PhoneRequest request = *found;
            pending.erase(found);
            if (request.feature == "messages" && request.kind == "send") {
                if (ok) {
                    delivery(outbox, id, "sent", QString());
                } else {
                    const QString error = reply["error"].toString().isEmpty() ? reply["reason"].toString() : reply["error"].toString();
                    delivery(outbox, id, "failed", error);
                }
            }
            return true;
        }
        if (feature == "messages" && outboxIndex(outbox, id) >= 0) {
            if (ok) return delivery(outbox, id, "sent", QString());
            const QString error = reply["error"].toString().isEmpty() ? reply["reason"].toString() : reply["error"].toString();
            return delivery(outbox, id, "failed", error);
        }
        return false;
    }

    if (kind != "history" && kind != "threads" && kind != "thread") return false;
    if (id.isEmpty()) return false;
    const auto found = pending.find(id);
    if (found == pending.end() || found->feature != feature || found->kind != kind + "-request") return false;
    if (!reply["items"].isArray()) return false;
    const PhoneRequest request = *found;
    const QJsonArray items = reply["items"].toArray();
    if (items.size() > 200) return false;
    const QString cursor = reply["cursor"].toString();
    const QString next = cursor == request.cursor ? QString() : cursor;

    if (kind == "history") {
        if (request.cursor.isEmpty() || reply["reset"].toBool()) history = {};
        merge(history, items, "id", 500);
        historyCursor = history.size() < 500 ? next : QString();
    } else if (kind == "threads") {
        if (request.cursor.isEmpty() || reply["reset"].toBool()) threads = {};
        merge(threads, items, "threadId", 2000);
        threadsCursor = threads.size() < 2000 ? next : QString();
    } else {
        const QString threadId = reply["threadId"].toString();
        if (request.thread.isEmpty() || threadId != request.thread) return false;
        if (request.cursor.isEmpty()) {
            for (int i = messages.size() - 1; i >= 0; --i) {
                if (messages[i].toObject()["threadId"].toString() == request.thread) messages.removeAt(i);
            }
        }
        QJsonArray tagged;
        for (const auto& value : items) {
            auto row = value.toObject();
            row["threadId"] = request.thread;
            tagged.append(row);
        }
        merge(messages, tagged, "messageId", 4000);
        before = messages.size() < 4000 ? next : QString();
    }
    pending.erase(found);
    return true;
}

bool PhoneSync::updateCall(const QJsonObject& event) {
    const auto state = event["state"].toString().toStdString();
    const auto id = event["callId"].toString();
    if (!callStateValid(state)) return false;
    if (state == "idle" || state == "ended") {
        // An ended event for an older call must not clear the call that replaced it.
        if (!call.isEmpty() && !id.isEmpty() && call["callId"].toString() != id) return false;
        if (call.isEmpty()) return false;
        call = {};
        return true;
    }
    if (id.isEmpty() || !event["actions"].isArray()) return false;
    if (state != "ringing" && state != "active" && state != "held" && state != "dialing") return false;
    if (call == event) return false;
    call = event;
    return true;
}

bool PhoneSync::incoming(const QJsonObject& event) {
    const auto threadId = event["threadId"].toString();
    const auto message = event["message"].toObject();
    if (threadId.isEmpty() || message["messageId"].toString().isEmpty()) return false;
    if (message["direction"].toString() != "incoming") return false;
    auto item = message;
    item["threadId"] = threadId;
    const QJsonArray beforeMessages = messages;
    merge(messages, QJsonArray{item}, "messageId", 4000);
    if (messages == beforeMessages) return false;

    bool found = false;
    QJsonArray updated;
    for (const auto& value : threads) {
        auto row = value.toObject();
        if (row["threadId"].toString() == threadId) {
            row["address"] = item["address"].toString();
            row["body"] = item["body"].toString();
            row["time"] = item["time"].toDouble();
            row["unread"] = row["unread"].toInt(0) + 1;
            found = true;
        }
        updated.append(row);
    }
    if (!found) {
        QJsonObject row{{"threadId", threadId}, {"address", item["address"].toString()},
            {"body", item["body"].toString()}, {"time", item["time"].toDouble()}, {"unread", 1}};
        updated.append(row);
    }
    threads = updated;
    return true;
}

void PhoneSync::addRecent(const QJsonObject& item) {
    if (item["requestId"].toString().isEmpty()) return;
    merge(recent, QJsonArray{item}, "requestId", 30);
}

void PhoneSync::record(const QJsonObject& request, qint64 now) {
    auto item = request;
    item["time"] = static_cast<double>(now);
    const auto kind = request["kind"].toString();
    if (kind == "dial") {
        if (request["requestId"].toString().isEmpty()) return;
        merge(recent, QJsonArray{item}, "requestId", 30);
    } else if (kind == "send") {
        auto recipients = request["recipients"].toArray();
        if (!recipients.isEmpty()) item["address"] = recipients.at(0).toString();
        item["messageId"] = request["requestId"].toString();
        item["direction"] = "outgoing";
        item["state"] = "sending";
        item.remove("error");
        merge(outbox, QJsonArray{item}, "messageId", 500);
    } else if (kind == "compose") {
        if (request["requestId"].toString().isEmpty()) return;
        if (!item.contains("requestId")) return;
        merge(drafts, QJsonArray{item}, "requestId", 30);
    }
}

bool PhoneSync::timeoutMessage(const QString& messageId) {
    const int index = outboxIndex(outbox, messageId);
    if (index < 0) return false;
    auto item = outbox[index].toObject();
    std::string next;
    if (!smsStateTransition(item["state"].toString().toStdString(), "timeout", next)) return false;
    item["state"] = "timeout";
    item.remove("error");
    outbox[index] = item;
    return true;
}

bool PhoneSync::clear(const QString& feature, bool keepCall) {
    bool changed = false;
    for (auto it = pending.begin(); it != pending.end();) {
        if (it->feature == feature) {
            it = pending.erase(it);
            changed = true;
        } else {
            ++it;
        }
    }
    if (feature == "calls") {
        if (!history.isEmpty() || !recent.isEmpty() || !historyCursor.isEmpty() || (!keepCall && !call.isEmpty())) changed = true;
        history = {};
        recent = {};
        historyCursor.clear();
        if (!keepCall) call = {};
    } else if (feature == "messages") {
        if (!threads.isEmpty() || !messages.isEmpty() || !outbox.isEmpty() || !drafts.isEmpty()
            || !threadsCursor.isEmpty() || !thread.isEmpty() || !before.isEmpty()) changed = true;
        threads = {};
        messages = {};
        outbox = {};
        drafts = {};
        threadsCursor.clear();
        before.clear();
        thread.clear();
    }
    return changed;
}

bool PhoneSync::clearCallsCopy() {
    bool changed = false;
    for (auto it = pending.begin(); it != pending.end();) {
        if (it->feature == "calls" && it->kind == "history-request") {
            it = pending.erase(it);
            changed = true;
        } else {
            ++it;
        }
    }
    if (!history.isEmpty() || !recent.isEmpty() || !historyCursor.isEmpty()) changed = true;
    history = {};
    recent = {};
    historyCursor.clear();
    return changed;
}

void PhoneSync::load(const QString& path) {
    pending.clear();
    call = {};
    historyCursor.clear();
    threadsCursor.clear();
    before.clear();
    thread.clear();
    history = {};
    recent = {};
    messages = {};
    threads = {};
    outbox = {};
    drafts = {};
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) return;
    const auto data = QJsonDocument::fromJson(file.readAll()).object();
    history = data["history"].toArray();
    recent = data["recent"].toArray();
    messages = data["messages"].toArray();
    threads = data["threads"].toArray();
    outbox = data["outbox"].toArray();
    drafts = data["drafts"].toArray();
    for (int i = 0; i < outbox.size(); ++i) {
        auto row = outbox[i].toObject();
        if (row["state"].toString() == "sending") {
            row["state"] = "timeout";
            row.remove("error");
            outbox[i] = row;
        }
    }
}

bool PhoneSync::save(const QString& path) const {
    if (!QDir().mkpath(QFileInfo(path).absolutePath())) return false;
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly)) return false;
    if (!file.setPermissions(QFile::ReadOwner | QFile::WriteOwner)) {
        file.cancelWriting();
        return false;
    }
    const QJsonObject data{{"history", history}, {"recent", recent}, {"messages", messages},
        {"threads", threads}, {"outbox", outbox}, {"drafts", drafts}};
    const auto bytes = QJsonDocument(data).toJson(QJsonDocument::Compact);
    return file.write(bytes) == bytes.size() && file.commit();
}

}
