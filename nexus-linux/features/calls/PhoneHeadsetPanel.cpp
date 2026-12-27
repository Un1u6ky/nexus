#include "PhoneHeadsetPanel.hpp"

#include "L.hpp"
#include "PhoneHeadset.hpp"
#include "ui/Ui.hpp"

#include <QColor>
#include <QComboBox>
#include <QFrame>
#include <QHBoxLayout>
#include <QLabel>
#include <QPushButton>
#include <QSignalBlocker>
#include <QVBoxLayout>

namespace nexus {

PhoneHeadsetPanel::PhoneHeadsetPanel(PhoneHeadset* model, bool showCallWindow, QWidget* parent) : QWidget(parent), model_(model) {
    auto* outer = new QVBoxLayout(this);
    outer->setContentsMargins(0, 0, 0, 0);
    outer->setSpacing(0);
    QFrame* frame = nullptr;
    auto* column = cardColumn(frame, this);
    outer->addWidget(frame);

    column->addWidget(sectionTitle("Phone headset", frame));
    auto* toggleLine = new QHBoxLayout;
    toggleLine->setContentsMargins(0, 0, 0, 0);
    toggleLine->setSpacing(16);
    auto* toggleText = new QVBoxLayout;
    toggleText->setSpacing(2);
    toggleText->addWidget(label("Use this computer as phone headset", frame));
    toggleText->addWidget(noteLabel("When on, Nexus connects to the chosen paired phone as a Bluetooth hands-free headset through PipeWire. When off, the connection is closed and calls stay on the phone.", frame));
    toggleLine->addLayout(toggleText, 1);
    enabled_ = new Switch(frame);
    toggleLine->addWidget(enabled_, 0, Qt::AlignVCenter);
    column->addLayout(toggleLine);

    statusHost_ = new QWidget(frame);
    auto* statusLine = new QHBoxLayout(statusHost_);
    statusLine->setContentsMargins(0, 0, 0, 0);
    statusLine->setSpacing(10);
    statusDot_ = new QLabel(statusHost_);
    statusDot_->setFixedSize(10, 10);
    statusLine->addWidget(statusDot_, 0, Qt::AlignVCenter);
    status_ = label("", statusHost_);
    QFont statusFont = status_->font();
    statusFont.setWeight(QFont::DemiBold);
    status_->setFont(statusFont);
    refresh_ = button("Refresh", statusHost_);
    statusLine->addWidget(status_, 1);
    statusLine->addWidget(refresh_);
    column->addWidget(statusHost_);

    pickerHost_ = new QWidget(frame);
    auto* pickerLine = new QHBoxLayout(pickerHost_);
    pickerLine->setContentsMargins(0, 0, 0, 0);
    pickerLine->setSpacing(12);
    pickerLine->addWidget(label("Phone", pickerHost_));
    pickerLine->addStretch(1);
    picker_ = new QComboBox(pickerHost_);
    picker_->setMinimumWidth(220);
    pickerLine->addWidget(picker_, 0);
    column->addWidget(pickerHost_);

    pairingNote_ = noteLabel("Pair your phone with this PC in Bluetooth settings first.", frame);
    column->addWidget(pairingNote_);

    callHost_ = new QWidget(frame);
    auto* callColumn = new QVBoxLayout(callHost_);
    callColumn->setContentsMargins(0, 6, 0, 0);
    callColumn->setSpacing(6);
    callTitle_ = label("", callHost_);
    QFont titleFont = callTitle_->font();
    titleFont.setWeight(QFont::DemiBold);
    callTitle_->setFont(titleFont);
    callColumn->addWidget(callTitle_);
    callState_ = noteLabel("", callHost_);
    callColumn->addWidget(callState_);
    callAudio_ = noteLabel("", callHost_);
    callColumn->addWidget(callAudio_);
    callNote_ = noteLabel("Call sound stays on the phone: Nexus could not route it to this computer.", callHost_);
    callColumn->addWidget(callNote_);
    auto* actions = new QHBoxLayout;
    actions->setContentsMargins(0, 0, 0, 0);
    actions->setSpacing(8);
    accept_ = accentButton("Accept", callHost_);
    decline_ = button("Decline", callHost_);
    end_ = button("End", callHost_);
    end_->setObjectName("destructive");
    actions->addWidget(accept_);
    actions->addWidget(decline_);
    actions->addWidget(end_);
    actions->addStretch();
    callColumn->addLayout(actions);
    column->addWidget(callHost_);

    error_ = errorLabel(frame);
    column->addWidget(error_);

    auto* windowLine = new QHBoxLayout;
    windowLine->setContentsMargins(0, 0, 0, 0);
    windowLine->setSpacing(12);
    windowLine->addWidget(label("Show call window when a call arrives", frame));
    windowLine->addStretch(1);
    windowSwitch_ = new Switch(frame);
    windowSwitch_->setChecked(showCallWindow);
    windowLine->addWidget(windowSwitch_, 0, Qt::AlignVCenter);
    column->addLayout(windowLine);

    column->addWidget(noteLabel("Sound stays on the phone unless call audio is routed to this computer. Closing Nexus returns an active call to the phone.", frame));

    connect(enabled_, &Switch::toggled, this, [this](bool on) {
        if (!syncing_) model_->setEnabled(on);
    });
    connect(refresh_, &QPushButton::clicked, this, [this] { model_->refresh(); });
    connect(picker_, &QComboBox::activated, this, [this](int index) {
        if (syncing_) return;
        model_->selectPhone(picker_->itemData(index).toString());
    });
    connect(accept_, &QPushButton::clicked, this, [this] { model_->answer(); });
    connect(decline_, &QPushButton::clicked, this, [this] { model_->decline(); });
    connect(end_, &QPushButton::clicked, this, [this] { model_->end(); });
    connect(windowSwitch_, &Switch::toggled, this, [this](bool on) {
        if (!syncing_ && onShowWindowChanged) onShowWindowChanged(on);
    });
    connect(model_, &PhoneHeadset::changed, this, [this] { render(); });
    render();
}

void PhoneHeadsetPanel::render() {
    const bool enabled = model_->enabled();
    syncing_ = true;
    if (enabled_->isChecked() != enabled) enabled_->setChecked(enabled);
    syncing_ = false;

    statusHost_->setVisible(enabled);
    const bool hasPhones = !model_->phones().empty();
    pickerHost_->setVisible(enabled && hasPhones);
    QString status;
    QString tone;
    if (model_->link() == "connecting") { status = L::t("Connecting…"); tone = "#ff9f0a"; }
    else if (model_->link() == "connected") { status = L::t("Connected"); tone = "#34c759"; }
    else if (model_->link() == "failed") { status = L::t("Connection failed"); tone = "#e24c4c"; }
    else { status = L::t("Not connected"); tone = secondaryColor(statusHost_).name(); }
    status_->setText(status);
    statusDot_->setStyleSheet(QString("background: %1; border-radius: 5px;").arg(tone));
    refresh_->setVisible(enabled);

    if (enabled) {
        QString signature;
        for (const auto& phone : model_->phones()) signature += phone.id + "\n" + phone.name + "\n";
        if (signature != phoneSignature_) {
            phoneSignature_ = signature;
            const QSignalBlocker blocker(picker_);
            picker_->clear();
            picker_->addItem(L::t("Choose a phone"), QString());
            for (const auto& phone : model_->phones()) picker_->addItem(phone.name, phone.id);
        }
        const int selected = picker_->findData(model_->phoneId());
        if (selected >= 0 && picker_->currentIndex() != selected) {
            const QSignalBlocker blocker(picker_);
            picker_->setCurrentIndex(selected);
        }
    }
    picker_->setEnabled(enabled && model_->call() == "idle");
    pairingNote_->setVisible(enabled && !hasPhones);

    const QString error = model_->error();
    error_->setText(error.isEmpty() ? QString() : L::t(error));
    error_->setVisible(enabled && !error.isEmpty());

    const QString call = model_->call();
    const bool showCall = enabled && (call != "idle" || model_->audio() || model_->audioFailed());
    callHost_->setVisible(showCall);
    if (showCall) {
        QString caller = model_->caller();
        if (callerLabel) caller = callerLabel(model_->caller(), model_->callerNumber());
        callTitle_->setText(caller.isEmpty() ? L::t("Unknown caller") : caller);
        QString state;
        if (call == "incoming") state = L::t("Incoming call");
        else if (call == "outgoing") state = L::t("Calling…");
        else if (call == "active") state = L::t("Call active");
        else if (call == "held") state = L::t("Call on hold");
        else state = L::t("No call");
        callState_->setText(state);
        callAudio_->setText(L::t(model_->audio() ? "Sound on this computer" : "Sound on the phone"));
        callNote_->setVisible(model_->audioFailed());
        accept_->setVisible(call == "incoming");
        decline_->setVisible(call == "incoming");
        end_->setVisible(call != "idle" && call != "incoming");
    }
}

}
