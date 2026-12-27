#pragma once

#include <QString>
#include <QWidget>

#include <functional>

class QComboBox;
class QFrame;
class QLabel;
class QPushButton;
class QVBoxLayout;

namespace nexus {

class PhoneHeadset;
class Switch;

// The Phone headset block on Phone › Calls & Messages for Linux.
class PhoneHeadsetPanel : public QWidget {
public:
    explicit PhoneHeadsetPanel(PhoneHeadset* model, bool showCallWindow, QWidget* parent = nullptr);
    std::function<void(bool)> onShowWindowChanged;
    std::function<QString(const QString& caller, const QString& number)> callerLabel;

private:
    void render();

    PhoneHeadset* model_ = nullptr;
    Switch* enabled_ = nullptr;
    QWidget* statusHost_ = nullptr;
    QLabel* statusDot_ = nullptr;
    QLabel* status_ = nullptr;
    QPushButton* refresh_ = nullptr;
    QWidget* pickerHost_ = nullptr;
    QComboBox* picker_ = nullptr;
    QLabel* pairingNote_ = nullptr;
    QLabel* error_ = nullptr;
    QWidget* callHost_ = nullptr;
    QLabel* callTitle_ = nullptr;
    QLabel* callState_ = nullptr;
    QLabel* callAudio_ = nullptr;
    QLabel* callNote_ = nullptr;
    QPushButton* accept_ = nullptr;
    QPushButton* decline_ = nullptr;
    QPushButton* end_ = nullptr;
    Switch* windowSwitch_ = nullptr;
    QString phoneSignature_;
    bool syncing_ = false;
};

}
