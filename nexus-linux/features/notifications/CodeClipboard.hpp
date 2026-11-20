#pragma once

#include <QHash>
#include <QObject>
#include <QString>
#include <QByteArray>

class QTimer;

namespace nexus {

// Puts a one-time code on the clipboard as private content, marked the way KDE's and GNOME's clipboard
// managers and password managers agree on (x-kde-passwordManagerHint: secret): clipboard history and
// Nexus clipboard sync leave it out. A code copied on its own arrival is taken away after two minutes,
// and what was on the clipboard before comes back, unless something else was copied since.
class CodeClipboard : public QObject {
    Q_OBJECT

public:
    static constexpr int kKeepMs = 120000;

    explicit CodeClipboard(QObject* parent = nullptr, int keepMs = kKeepMs);

    // `putBackLater` is true for a code copied on its own, false for one the person copied.
    void copy(const QString& code, bool putBackLater);

private:
    void putBack();
    bool stillOurs() const;

    QTimer* timer_ = nullptr;
    QString code_;
    bool putBack_ = false;
    // What was on the clipboard before the code, format by format.
    QHash<QString, QByteArray> saved_;
};

}
