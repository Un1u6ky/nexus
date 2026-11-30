#pragma once

#include "CalendarDays.hpp"
#include "Page.hpp"

#include <QDateTime>
#include <QString>

#include <vector>

class QLabel;
class QVBoxLayout;

namespace nexus {

class Session;

// The phone's calendar for the next two weeks, read while Nexus is open on the phone.
class CalendarPage : public Page {
    Q_OBJECT

public:
    static constexpr int kDays = 14;

    CalendarPage(Session* session, QWidget* parent);

    QString title() const override { return "Calendar"; }
    QString section() const override { return "phone"; }
    QString tab() const override { return "data"; }
    QString dataTab() const override { return "calendar"; }
    Pick pick() const override { return Pick::Phones; }
    void select(const QString& id) override;
    Glyph glyph() const override { return Glyph::Calendar; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

private:
    void load();
    void receive(const QString& peerId, const QString& json);
    void fill();

    Session* session_;
    QWidget* detail_ = nullptr;
    QLabel* status_ = nullptr;
    QVBoxLayout* days_ = nullptr;
    QString selected_;
    QString phone_;
    QString request_;
    QString statusText_;
    bool loading_ = false;
    QDateTime updated_;
    std::vector<CalendarEvent> events_;
    std::vector<CalendarEvent> incoming_;
};

}
