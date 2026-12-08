#pragma once

#include "ContactSearch.hpp"
#include "Page.hpp"

#include <QDateTime>
#include <QString>

#include <functional>
#include <vector>

class QFrame;
class QLabel;
class QLineEdit;
class QVBoxLayout;

namespace nexus {

class DeviceListWidget;
class Session;

// Reads the contacts of a trusted phone, page by page, and keeps a copy on disk for when the phone is away.
class ContactsPage : public Page {
    Q_OBJECT

public:
    ContactsPage(Session* session, QWidget* parent);

    QString title() const override { return "Contacts"; }
    QString section() const override { return "phone"; }
    QString tab() const override { return "data"; }
    QString dataTab() const override { return "contacts"; }
    Pick pick() const override { return Pick::Phones; }
    void select(const QString& id) override;
    Glyph glyph() const override { return Glyph::Person; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;
    std::function<bool()> canOpenCalls;

signals:
    // Call on a number of a contact: the Calls & Messages page asks the phone to dial.
    void callRequested(QString number, QString name);

private:
    void load();
    void ask(int offset);
    void receive(const QString& peerId, const QString& json);
    void fill();
    void showContact(const QString& id);
    void readCache();
    void writeCache() const;

    Session* session_;
    QWidget* detail_ = nullptr;
    DeviceListWidget* list_ = nullptr;
    QLineEdit* search_ = nullptr;
    QLabel* status_ = nullptr;
    QFrame* card_ = nullptr;
    QVBoxLayout* cardColumn_ = nullptr;
    QString selected_;
    QString phone_;
    QString request_;
    QString picked_;
    QString statusText_;
    bool loading_ = false;
    QDateTime updated_;
    std::vector<Contact> items_;
    std::vector<Contact> incoming_;
};

}
