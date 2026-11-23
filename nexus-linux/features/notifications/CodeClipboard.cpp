#include "CodeClipboard.hpp"
#include "SystemClipboard.hpp"

#include "ClipboardBoard.hpp"

#include <QClipboard>
#include <QGuiApplication>
#include <QMimeData>
#include <QTimer>

namespace nexus {

CodeClipboard::CodeClipboard(QObject* parent, int keepMs) : QObject(parent) {
    timer_ = new QTimer(this);
    timer_->setSingleShot(true);
    timer_->setInterval(keepMs);
    connect(timer_, &QTimer::timeout, this, &CodeClipboard::putBack);
}

bool CodeClipboard::stillOurs() const {
    const QMimeData* data = SystemClipboard::instance()->mimeData();
    return data != nullptr && data->hasFormat(QString::fromLatin1(kPrivateClipboardFormat)) && data->text() == code_;
}

void CodeClipboard::copy(const QString& code, bool putBackLater) {
    timer_->stop();
    // A code that follows one of ours still on the clipboard keeps what was there before the first.
    if (!(putBack_ && stillOurs())) {
        saved_.clear();
        if (const QMimeData* data = SystemClipboard::instance()->mimeData()) {
            for (const QString& format : data->formats()) {
                saved_.insert(format, data->data(format));
            }
        }
    }
    auto* mime = new QMimeData;
    mime->setText(code);
    mime->setData(QString::fromLatin1(kPrivateClipboardFormat), "secret");
    SystemClipboard::instance()->setMimeData(mime);
    code_ = code;
    putBack_ = putBackLater;
    if (putBackLater) {
        timer_->start();
    } else {
        saved_.clear();
    }
}

void CodeClipboard::putBack() {
    const bool still = putBack_ && stillOurs();
    putBack_ = false;
    const QHash<QString, QByteArray> saved = saved_;
    saved_.clear();
    if (!still) {
        return;
    }
    if (saved.isEmpty()) {
        SystemClipboard::instance()->clear();
        return;
    }
    auto* mime = new QMimeData;
    for (auto it = saved.constBegin(); it != saved.constEnd(); ++it) {
        mime->setData(it.key(), it.value());
    }
    // What comes back was there already: it is not sent again and not added to the history.
    mime->setData(QString::fromLatin1(kPrivateClipboardFormat), "secret");
    SystemClipboard::instance()->setMimeData(mime);
}

}
