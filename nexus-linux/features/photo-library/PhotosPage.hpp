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

class Session;

// Browses the photo library of a trusted phone while Nexus is open there. Thumbnails come as feature
// messages; Download asks the phone to send the originals as an ordinary file transfer.
class PhotosPage : public Page {
    Q_OBJECT

public:
    PhotosPage(Session* session, QWidget* parent);

    QString title() const override { return "Photos"; }
    QString section() const override { return "phone"; }
    QString tab() const override { return "data"; }
    QString dataTab() const override { return "photos"; }
    Pick pick() const override { return Pick::Phones; }
    void select(const QString& id) override;
    Glyph glyph() const override { return Glyph::Photo; }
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
    QWidget* detail_ = nullptr;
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
