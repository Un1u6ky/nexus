#pragma once

#include "Page.hpp"

#include <QDateTime>
#include <QString>

#include <vector>

class QVBoxLayout;

namespace nexus {

class Session;
class Switch;

// Remote control: a trusted phone locks this computer, puts it or its display to sleep, sets the
// volume, and presses the media keys. This page says whether that is allowed and what was done.
class RemotePage : public Page {
    Q_OBJECT

public:
    RemotePage(Session* session, QWidget* parent);

    QString title() const override { return "Remote control"; }
    QString group() const override { return "Devices"; }
    Glyph glyph() const override { return Glyph::Remote; }
    QWidget* side() override { return nullptr; }
    QWidget* detail() override { return detail_; }

private:
    struct Record {
        QString peer;
        QString action;
        QString failure;
        QDateTime date;
    };

    void receive(const QString& peerId, const QString& feature, const QString& json);
    void sendState(const QString& peerId);
    void fill();

    Session* session_;
    QWidget* detail_ = nullptr;
    Switch* allowed_ = nullptr;
    QVBoxLayout* recent_ = nullptr;
    QString file_;
    std::vector<Record> records_;
};

}
