#pragma once

#include "ContactSearch.hpp"
#include "Page.hpp"

#include <QDateTime>
#include <QString>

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
    QString group() const override { return "Phone"; }
    Glyph glyph() const override { return Glyph::Person; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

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
    QWidget* side_ = nullptr;
    QWidget* detail_ = nullptr;
    DeviceListWidget* phones_ = nullptr;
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
