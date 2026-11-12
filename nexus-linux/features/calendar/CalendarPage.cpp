#include "CalendarPage.hpp"

#include "FeatureWire.hpp"
#include "L.hpp"
#include "PhoneRows.hpp"

#include <QHBoxLayout>
#include <QLabel>
#include <QScrollArea>
#include <QTimeZone>
#include <QTimer>
#include <QToolButton>
#include <QVBoxLayout>

namespace nexus {
namespace {

QString explain(const QString& reason) {
    if (reason == "disabled") return "The calendar is not shared on the phone. Turn on Calendar in Nexus on the phone, under Settings › Share from this phone.";
    if (reason == "denied") return "The phone has no access to Calendars. Allow it on an iPhone in Settings › Nexus › Calendars, on Android in Settings › Apps › Nexus › Permissions.";
    return reason;
}

// One event: the calendar's colour, the time, the title, and where it is.
QFrame* eventCard(const CalendarEvent& event, QWidget* parent) {
    auto* frame = new QFrame(parent);
    frame->setObjectName("card");
    auto* row = new QHBoxLayout(frame);
    row->setContentsMargins(14, 10, 14, 10);
    row->setSpacing(12);
    auto* dot = new QFrame(frame);
    dot->setFixedSize(6, 34);
    const auto color = calendarColor(event.color);
    const QColor fill = color ? QColor((*color)[0], (*color)[1], (*color)[2]) : accentColor(frame);
    dot->setStyleSheet(QString("background: %1; border-radius: 3px;").arg(fill.name()));
    row->addWidget(dot);
    const QLocale locale;
    const QDateTime start = QDateTime::fromSecsSinceEpoch(static_cast<qint64>(event.start));
    const QDateTime end = QDateTime::fromSecsSinceEpoch(static_cast<qint64>(event.end));
    const QString time = event.allDay ? L::t("All day") : locale.toString(start.time(), QLocale::ShortFormat) + " – " + locale.toString(end.time(), QLocale::ShortFormat);
    auto* when = noteLabel(time, frame);
    when->setWordWrap(false);
    when->setMinimumWidth(110);
    row->addWidget(when);
    auto* text = new QVBoxLayout;
    text->setSpacing(2);
    auto* title = new QLabel(event.title.empty() ? L::t("No title") : QString::fromStdString(event.title), frame);
    title->setWordWrap(true);
    QFont font = title->font();
    font.setWeight(QFont::DemiBold);
    title->setFont(font);
    text->addWidget(title);
    QStringList details;
    if (!event.location.empty()) details << QString::fromStdString(event.location);
    if (!event.calendar.empty()) details << QString::fromStdString(event.calendar);
    if (!details.isEmpty()) {
        text->addWidget(noteLabel(details.join(" · "), frame));
    }
    row->addLayout(text, 1);
    return frame;
}

}

CalendarPage::CalendarPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    phones_ = new DeviceListWidget(side_);
    sideColumn->addWidget(phones_, 1);

    QScrollArea* scroll = nullptr;
    auto* column = scrollColumn(scroll, parent);
    detail_ = scroll;
    auto* header = new QHBoxLayout;
    header->addWidget(pageTitle("Calendar"), 1);
    auto* refresh = iconButton(Glyph::Refresh, "Refresh");
    header->addWidget(refresh);
    column->addLayout(header);
    status_ = noteLabel("");
    column->addWidget(status_);
    auto* host = new QWidget;
    days_ = new QVBoxLayout(host);
    days_->setContentsMargins(0, 0, 0, 0);
    days_->setSpacing(8);
    column->addWidget(host);
    column->addStretch();

    connect(phones_, &DeviceListWidget::picked, this, [this](const QString& id) {
        selected_ = id;
        load();
    });
    connect(refresh, &QToolButton::clicked, this, &CalendarPage::load);
    connect(session_, &Session::featureArrived, this, [this](const QString& peerId, const QString& feature, const QString& json) {
        if (feature == "calendar") {
            receive(peerId, json);
        }
    });
    fill();
}

void CalendarPage::shown() {
    render();
    if (!selected_.isEmpty() && !loading_ && (phone_ != selected_ || !updated_.isValid())) {
        load();
    }
}

void CalendarPage::load() {
    if (selected_.isEmpty()) {
        return;
    }
    // Another phone's events must not stay on screen as if they were this one's.
    if (phone_ != selected_) {
        events_.clear();
        updated_ = {};
    }
    phone_ = selected_;
    const qint64 from = QDateTime(QDate::currentDate(), QTime(0, 0)).toSecsSinceEpoch();
    QJsonObject message = wire::body("calendar", "list");
    const QString id = wire::requestId();
    message.insert("requestId", id);
    message.insert("from", static_cast<double>(from));
    message.insert("to", static_cast<double>(from + static_cast<qint64>(kDays) * 86400));
    request_ = id;
    incoming_.clear();
    loading_ = true;
    statusText_.clear();
    session_->sendFeature(phone_, wire::encode(message));
    fill();
    QTimer::singleShot(8000, this, [this, id] {
        if (request_ != id || !loading_) {
            return;
        }
        loading_ = false;
        statusText_ = "The phone did not answer. Open Nexus on the phone and keep it on screen.";
        fill();
    });
}

void CalendarPage::receive(const QString& peerId, const QString& json) {
    const QJsonObject message = wire::parse(json);
    const QString kind = message.value("kind").toString();
    if (kind == "list") {
        session_->sendFeature(peerId, wire::error("calendar", message.value("requestId").toString(), L::t("This PC does not share its calendar.")));
        return;
    }
    if (peerId != phone_) {
        return;
    }
    if (kind == "error") {
        loading_ = false;
        statusText_ = explain(message.value("reason").toString());
        fill();
        return;
    }
    if (kind != "items" || message.value("requestId").toString() != request_) {
        return;
    }
    for (const auto& value : message.value("items").toArray()) {
        const QJsonObject entry = value.toObject();
        CalendarEvent event;
        event.id = entry.value("id").toString().toStdString();
        event.title = entry.value("title").toString().toStdString();
        event.start = static_cast<std::uint64_t>(entry.value("start").toDouble());
        event.end = static_cast<std::uint64_t>(entry.value("end").toDouble());
        event.allDay = entry.value("allDay").toBool();
        event.location = entry.value("location").toString().toStdString();
        event.calendar = entry.value("calendar").toString().toStdString();
        event.color = entry.value("color").toString().toStdString();
        incoming_.push_back(std::move(event));
    }
    // A long answer comes in several frames that carry the total.
    if (message.contains("total") && static_cast<int>(incoming_.size()) < message.value("total").toInt()) {
        return;
    }
    loading_ = false;
    events_ = incoming_;
    updated_ = QDateTime::currentDateTime();
    fill();
}

void CalendarPage::fill() {
    clearLayout(days_);
    QString text;
    if (loading_) {
        text = L::t("Loading…");
    } else if (!statusText_.isEmpty()) {
        text = L::t(statusText_);
    } else if (!updated_.isValid()) {
        text = L::t("Open Nexus on a trusted iPhone or Android phone, turn on Calendar in its Settings, then press Refresh.");
    } else if (events_.empty()) {
        text = L::f("No events in the next %lld days.", kDays);
    }
    status_->setText(text);
    status_->setVisible(!text.isEmpty());
    const qint64 offset = QDateTime::currentDateTime().offsetFromUtc();
    const QLocale locale;
    for (const auto& day : groupCalendarDays(events_, offset)) {
        const QDate date = QDate(1970, 1, 1).addDays(day.day);
        QString name = locale.toString(date, "dddd, d MMMM");
        if (!name.isEmpty()) {
            name[0] = name[0].toUpper();
        }
        if (date == QDate::currentDate()) {
            name = L::t("Today") + " · " + name;
        } else if (date == QDate::currentDate().addDays(1)) {
            name = L::t("Tomorrow") + " · " + name;
        }
        auto* heading = new QLabel(name);
        QFont font = heading->font();
        font.setWeight(QFont::DemiBold);
        heading->setFont(font);
        heading->setContentsMargins(0, 10, 0, 0);
        days_->addWidget(heading);
        for (const auto& event : day.events) {
            days_->addWidget(eventCard(event, nullptr));
        }
    }
}

void CalendarPage::render() {
    const auto rows = phoneRows(session_, {"calendar"});
    keepSelection(rows, selected_);
    phones_->setRows(rows, selected_);
}

}
