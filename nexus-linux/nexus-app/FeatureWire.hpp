#pragma once

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QString>
#include <QUuid>

namespace nexus::wire {

// Feature messages (NXS1 FEATURE_MESSAGE): JSON { "feature", "kind", ... }. The Rust core checks every
// message against the schema in nexus-protocol/src/feature.rs before it sends or delivers it. The
// fields and limits here match FeatureWire.cs on Windows and FeatureWire.kt on Android.

inline QJsonObject parse(const QString& json) {
    return QJsonDocument::fromJson(json.toUtf8()).object();
}

inline QString encode(const QJsonObject& body) {
    return QString::fromUtf8(QJsonDocument(body).toJson(QJsonDocument::Compact));
}

inline QJsonObject body(const QString& feature, const QString& kind) {
    return QJsonObject{{"feature", feature}, {"kind", kind}};
}

// A short random id that ties a reply to its request.
inline QString requestId() {
    return QUuid::createUuid().toString(QUuid::Id128).left(12);
}

// The core counts limits in UTF-8 bytes. Cuts at a whole character, so Russian text fits too.
inline QString cut(const QString& text, int maxBytes) {
    if (text.toUtf8().size() <= maxBytes) {
        return text;
    }
    QString out;
    int bytes = 0;
    for (int index = 0; index < text.size(); ++index) {
        QString piece(text.at(index));
        if (text.at(index).isHighSurrogate() && index + 1 < text.size()) {
            piece.append(text.at(++index));
        }
        const int size = piece.toUtf8().size();
        if (bytes + size > maxBytes) {
            break;
        }
        out.append(piece);
        bytes += size;
    }
    return out;
}

inline QString error(const QString& feature, const QString& requestId, const QString& reason) {
    QJsonObject message = body(feature, "error");
    if (!requestId.isEmpty()) {
        message.insert("requestId", requestId);
    }
    message.insert("reason", cut(reason, 512));
    return encode(message);
}

}
