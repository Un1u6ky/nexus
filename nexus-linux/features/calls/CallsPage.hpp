#pragma once

#include "Page.hpp"

#include <QDateTime>
#include <QString>

#include <vector>

class QLabel;
class QLineEdit;
class QPlainTextEdit;
class QPushButton;
class QVBoxLayout;

namespace nexus {

class Session;

// Calls & Messages: this computer asks a trusted phone to dial a number or to open a message ready
// to send. The phone shows its own prompt, so nothing is dialled or sent without a tap there.
class CallsPage : public Page {
    Q_OBJECT

public:
    CallsPage(Session* session, QWidget* parent);

    QString title() const override { return "Calls & Messages"; }
    QString section() const override { return "phone"; }
    QString tab() const override { return "calls"; }
    Glyph glyph() const override { return Glyph::Phone; }
    Pick pick() const override { return Pick::Phones; }
    void select(const QString& id) override { selected_ = id; }
    QWidget* detail() override { return detail_; }
    void render() override;

    // Asks the chosen phone to call. False when no phone is there or the number has no digit.
    bool dial(const QString& number, const QString& name);
    // A tel: or sms: link opened with Nexus. True when it was one.
    bool openLink(const QString& link);

private:
    struct Dialed {
        QString number;
        QString name;
        QString phone;
        QDateTime date;
    };

    void compose();
    void receive(const QString& peerId, const QString& feature, const QString& json);
    void fillRecent();
    void say(const QString& text);

    Session* session_;
    QWidget* detail_ = nullptr;
    QLineEdit* number_ = nullptr;
    QLineEdit* to_ = nullptr;
    QPlainTextEdit* body_ = nullptr;
    QPushButton* call_ = nullptr;
    QPushButton* send_ = nullptr;
    QLabel* status_ = nullptr;
    QVBoxLayout* recent_ = nullptr;
    QString selected_;
    std::vector<Dialed> dialed_;
};

}
