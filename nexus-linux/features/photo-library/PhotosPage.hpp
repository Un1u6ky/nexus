#pragma once

#include "Page.hpp"
#include "ThumbQueue.hpp"

#include <QHash>
#include <QString>

class QLabel;
class QListWidget;
class QListWidgetItem;
class QPushButton;
class QTimer;

namespace nexus {

class DeviceListWidget;
class Session;

// Browses the photo library of a trusted phone while Nexus is open there. Thumbnails come as feature
// messages; Download asks the phone to send the originals as an ordinary file transfer.
class PhotosPage : public Page {
    Q_OBJECT

public:
    PhotosPage(Session* session, QWidget* parent);

    QString title() const override { return "Photos"; }
    QString group() const override { return "Phone"; }
    Glyph glyph() const override { return Glyph::Photo; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

private:
    void open(bool again);
    void loadMore();
    void receive(const QString& peerId, const QString& json);
    void wantVisible();
    void flush();
    void download();
    void update();

    Session* session_;
    QWidget* side_ = nullptr;
    QWidget* detail_ = nullptr;
    DeviceListWidget* phones_ = nullptr;
    QListWidget* grid_ = nullptr;
    QLabel* status_ = nullptr;
    QPushButton* download_ = nullptr;
    QTimer* flushTimer_ = nullptr;
    QTimer* viewTimer_ = nullptr;
    QString selected_;
    QString phone_;
    QString listRequest_;
    QString statusText_;
    QString statusValue_;
    bool loading_ = false;
    int total_ = 0;
    ThumbQueue queue_;
    QHash<QString, QListWidgetItem*> cells_;
};

}
