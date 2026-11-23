#include "SystemClipboard.hpp"

#include "XBridge.hpp"

#include <QBuffer>
#include <QClipboard>
#include <QGuiApplication>
#include <QImage>

namespace nexus {

SystemClipboard* SystemClipboard::instance() {
    static SystemClipboard* clipboard = new SystemClipboard;
    return clipboard;
}

SystemClipboard::SystemClipboard() : QObject(QCoreApplication::instance()), bridge_(XBridge::instance()) {
    if (bridge_ != nullptr) {
        connect(bridge_, &XBridge::clipboardChanged, this, [this] {
            snapshot_.reset();
            emit dataChanged();
        });
    } else {
        connect(QGuiApplication::clipboard(), &QClipboard::dataChanged, this, &SystemClipboard::dataChanged);
    }
}

const QMimeData* SystemClipboard::mimeData() {
    if (bridge_ == nullptr) {
        return QGuiApplication::clipboard()->mimeData();
    }
    if (!snapshot_) {
        snapshot_ = std::make_unique<QMimeData>();
        const XBridge::Formats formats = bridge_->clipboard();
        for (auto it = formats.constBegin(); it != formats.constEnd(); ++it) {
            if (it.key() == "text/plain") {
                snapshot_->setText(QString::fromUtf8(it.value()));
            } else {
                snapshot_->setData(it.key(), it.value());
            }
            if (it.key() == "image/png") {
                QImage image;
                if (image.loadFromData(it.value(), "PNG")) {
                    snapshot_->setImageData(image);
                }
            }
        }
    }
    return snapshot_.get();
}

QString SystemClipboard::text() {
    const QMimeData* data = mimeData();
    return data != nullptr ? data->text() : QString();
}

bool SystemClipboard::ownsClipboard() const {
    return bridge_ != nullptr ? bridge_->owns() : QGuiApplication::clipboard()->ownsClipboard();
}

void SystemClipboard::setText(const QString& text) {
    auto* data = new QMimeData;
    data->setText(text);
    setMimeData(data);
}

void SystemClipboard::setImage(const QImage& image) {
    auto* data = new QMimeData;
    data->setImageData(image);
    setMimeData(data);
}

void SystemClipboard::setMimeData(QMimeData* data) {
    if (bridge_ == nullptr) {
        QGuiApplication::clipboard()->setMimeData(data);
        return;
    }
    std::unique_ptr<QMimeData> owned(data);
    XBridge::Formats formats;
    if (owned->hasText()) {
        formats.insert("text/plain", owned->text().toUtf8());
    }
    for (const QString& format : owned->formats()) {
        if (format == "text/plain" || format.startsWith("text/plain;") || format == "application/x-qt-image") {
            continue;
        }
        formats.insert(format, owned->data(format));
    }
    if (owned->hasImage() && !formats.contains("image/png")) {
        QByteArray png;
        QBuffer buffer(&png);
        buffer.open(QIODevice::WriteOnly);
        qvariant_cast<QImage>(owned->imageData()).save(&buffer, "PNG");
        formats.insert("image/png", png);
    }
    snapshot_.reset();
    bridge_->setClipboard(formats);
}

void SystemClipboard::clear() {
    if (bridge_ == nullptr) {
        QGuiApplication::clipboard()->clear();
        return;
    }
    snapshot_.reset();
    bridge_->setClipboard({});
}

}
