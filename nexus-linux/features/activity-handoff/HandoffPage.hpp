#pragma once

#include "Page.hpp"

#include <QDateTime>
#include <QString>

#include <vector>

class QLabel;
class QPlainTextEdit;
class QPushButton;
class QVBoxLayout;

namespace nexus {

class DeviceListWidget;
class Session;
class Switch;

// Activity handoff: a link opens on the other device, any other text lands on its clipboard.
class HandoffPage : public Page {
    Q_OBJECT

public:
    HandoffPage(Session* session, QWidget* parent);

    QString title() const override { return "Activity handoff"; }
    Glyph glyph() const override { return Glyph::Link; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void render() override;

private:
    struct Item {
        QString peer;
        bool incoming = false;
        QString shown;
        bool link = false;
        QDateTime date;
    };

    void send();
    void receive(const QString& peerId, const QString& json);
    void remember(Item item);
    void load();
    void save() const;
    void fillHistory();

    Session* session_;
    QWidget* side_ = nullptr;
    QWidget* detail_ = nullptr;
    DeviceListWidget* peers_ = nullptr;
    QPlainTextEdit* draft_ = nullptr;
    QPushButton* sendButton_ = nullptr;
    QLabel* status_ = nullptr;
    QLabel* target_ = nullptr;
    Switch* openLinks_ = nullptr;
    QVBoxLayout* history_ = nullptr;
    QString selected_;
    QString file_;
    bool opens_ = true;
    std::vector<Item> items_;
};

}
