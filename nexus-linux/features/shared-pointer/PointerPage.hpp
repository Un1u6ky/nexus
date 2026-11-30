#pragma once

#include "Page.hpp"
#include "PointerSide.hpp"

class QComboBox;
class QLabel;

namespace nexus {

class Mdns;
class ScreensPicture;
class Switch;
class PointerEngine;
class Session;

class PointerPage : public Page {
    Q_OBJECT

public:
    PointerPage(Session* session, Mdns* mdns, QWidget* parent);

    QString title() const override { return "Shared pointer"; }
    Glyph glyph() const override { return Glyph::Pointer; }
    QString section() const override { return "screen"; }
    QString tab() const override { return "pointer"; }
    Pick pick() const override { return Pick::Computers; }
    // The pointer goes to the computer the Screen section's menu chose.
    void select(const QString& id) override;
    QWidget* detail() override { return detail_; }
    void render() override;

    // Arrangement: where the other computer stands, and when it was chosen.
    PointerPlace place() const { return place_; }
    // Shown and kept; a place heard from the other computer is not sent back as new.
    void setPlace(const PointerPlace& place);
    // The computers that hear where this one keeps them: the one the pointer goes to, or every computer of
    // the pointer while none is chosen. As on Windows.
    bool placeReceiver(const QString& id) const;
    // A state message of another computer with its pointerSide and pointerStamp: taken, mirrored, when it
    // comes from the computer the pointer goes to (or from any while none is chosen) and is newer than ours.
    void placeHeard(const QString& peerId, const QString& side, std::uint32_t stamp);

signals:
    // The person chose a side here: the presence message goes out again at once.
    void placeChosen();

private:
    void save();
    void savePlace() const;

    Session* session_;
    PointerEngine* engine_ = nullptr;
    QWidget* detail_ = nullptr;
    Switch* enabled_ = nullptr;
    Switch* keyboard_ = nullptr;
    QWidget* keyboardRow_ = nullptr;
    QComboBox* sideBox_ = nullptr;
    ScreensPicture* picture_ = nullptr;
    QLabel* sideNote_ = nullptr;
    PointerPlace place_;
    QLabel* offNote_ = nullptr;
    QLabel* hint_ = nullptr;
    QLabel* awayNote_ = nullptr;
    QLabel* error_ = nullptr;
    QString selected_;
    bool loaded_ = false;
};

}
