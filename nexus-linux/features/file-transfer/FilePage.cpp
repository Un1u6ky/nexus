#include "FilePage.hpp"

#include <QButtonGroup>
#include <QHBoxLayout>
#include <QLabel>
#include <QListWidget>
#include <QListWidgetItem>
#include <QPushButton>
#include <QStackedWidget>
#include <QVBoxLayout>

namespace nexus {
namespace {

QString bytes(std::uint64_t value) {
    const char* units[] = {"B", "KB", "MB", "GB"};
    double size = static_cast<double>(value);
    int unit = 0;
    while (size >= 1024.0 && unit < 3) {
        size /= 1024.0;
        ++unit;
    }
    return QString::number(size, 'f', unit == 0 ? 0 : 1) + " " + units[unit];
}

}

FilePage::FilePage(QWidget* parent) : QWidget(parent) {
    auto* nearby = new QPushButton("Nearby", this);
    auto* trustedButton = new QPushButton("Trusted", this);
    auto* logButton = new QPushButton("Log", this);
    nearby->setCheckable(true);
    trustedButton->setCheckable(true);
    logButton->setCheckable(true);
    nearby->setChecked(true);
    auto* group = new QButtonGroup(this);
    group->setExclusive(true);
    group->addButton(nearby, 0);
    group->addButton(trustedButton, 1);
    group->addButton(logButton, 2);
    connect(group, &QButtonGroup::idClicked, this, &FilePage::showSection);

    auto* sections = new QHBoxLayout;
    sections->addWidget(nearby);
    sections->addWidget(trustedButton);
    sections->addWidget(logButton);
    sections->addStretch();

    devices_ = new QListWidget(this);
    trusted_ = new QListWidget(this);
    log_ = new QListWidget(this);
    stack_ = new QStackedWidget(this);
    stack_->addWidget(devices_);
    stack_->addWidget(trusted_);
    stack_->addWidget(log_);
    connect(devices_, &QListWidget::currentItemChanged, this, [this](QListWidgetItem* current, QListWidgetItem*) {
        if (filling_ || current == nullptr) {
            return;
        }
        emit deviceSelected(current->data(Qt::UserRole).toString());
    });

    detail_ = new QLabel("Computers on this network will show up here.", this);
    detail_->setWordWrap(true);
    sendFiles_ = new QPushButton("Send files", this);
    sendFolder_ = new QPushButton("Send folder", this);
    sendFiles_->setEnabled(false);
    sendFolder_->setEnabled(false);
    connect(sendFiles_, &QPushButton::clicked, this, &FilePage::sendFilesRequested);
    connect(sendFolder_, &QPushButton::clicked, this, &FilePage::sendFolderRequested);

    auto* actions = new QHBoxLayout;
    actions->addWidget(sendFiles_);
    actions->addWidget(sendFolder_);
    actions->addStretch();

    auto* progressHost = new QWidget(this);
    progress_ = new QVBoxLayout(progressHost);
    progress_->setContentsMargins(0, 0, 0, 0);

    auto* layout = new QVBoxLayout(this);
    layout->addLayout(sections);
    layout->addWidget(stack_, 1);
    layout->addWidget(detail_);
    layout->addLayout(actions);
    layout->addWidget(progressHost);
}

void FilePage::showSection(int section) {
    stack_->setCurrentIndex(section);
}

void FilePage::setDevices(const std::vector<Device>& devices, const QString& selectedId) {
    filling_ = true;
    bool same = devices_->count() == static_cast<int>(devices.size());
    for (int index = 0; same && index < devices_->count(); ++index) {
        same = devices_->item(index)->data(Qt::UserRole).toString().toStdString() == devices[static_cast<size_t>(index)].id;
    }
    if (!same) {
        devices_->clear();
        for (const auto& device : devices) {
            auto* item = new QListWidgetItem(QString::fromStdString(device.name) + "\n" + QString::fromStdString(deviceSummary(device)));
            item->setData(Qt::UserRole, QString::fromStdString(device.id));
            devices_->addItem(item);
        }
    } else {
        for (int index = 0; index < devices_->count(); ++index) {
            const auto& device = devices[static_cast<size_t>(index)];
            devices_->item(index)->setText(QString::fromStdString(device.name) + "\n" + QString::fromStdString(deviceSummary(device)));
        }
    }
    for (int index = 0; index < devices_->count(); ++index) {
        if (devices_->item(index)->data(Qt::UserRole).toString() == selectedId) {
            devices_->setCurrentRow(index);
            break;
        }
    }
    filling_ = false;
}

void FilePage::setTrusted(const std::vector<TrustedRecord>& records) {
    bool same = trusted_->count() == static_cast<int>(records.size());
    for (int index = 0; same && index < trusted_->count(); ++index) {
        const auto& record = records[static_cast<size_t>(index)];
        const QString state = record.trust == 1 ? "Trusted" : record.trust == 2 ? "Blocked" : "Unknown";
        const QString text = QString::fromStdString(record.name) + "\n" + QString::fromStdString(record.platform) + " · " + state;
        same = trusted_->item(index)->data(Qt::UserRole).toString().toStdString() == record.id && trusted_->item(index)->text() == text;
    }
    if (same) {
        return;
    }
    trusted_->clear();
    for (const auto& record : records) {
        const QString state = record.trust == 1 ? "Trusted" : record.trust == 2 ? "Blocked" : "Unknown";
        auto* item = new QListWidgetItem(QString::fromStdString(record.name) + "\n" + QString::fromStdString(record.platform) + " · " + state);
        item->setData(Qt::UserRole, QString::fromStdString(record.id));
        trusted_->addItem(item);
    }
}

void FilePage::setLog(const QStringList& lines) {
    bool same = log_->count() == lines.size();
    for (int index = 0; same && index < lines.size(); ++index) {
        same = log_->item(index)->text() == lines.at(index);
    }
    if (same) {
        return;
    }
    log_->clear();
    log_->addItems(lines);
    log_->scrollToBottom();
}

void FilePage::setTransfers(const std::vector<Transfer>& transfers) {
    while (QLayoutItem* child = progress_->takeAt(0)) {
        delete child->widget();
        delete child;
    }
    for (const auto& transfer : transfers) {
        auto* row = new QWidget(this);
        auto* line = new QHBoxLayout(row);
        const QString name = QString::fromStdString(transfer.name);
        const QString progress = transfer.total == 0 ? QString::fromStdString(transfer.status) : bytes(transfer.done) + " / " + bytes(transfer.total) + " · " + QString::fromStdString(transfer.status);
        auto* label = new QLabel(name + "\n" + progress, row);
        label->setWordWrap(true);
        line->addWidget(label, 1);
        if (!transfer.finished) {
            auto* cancel = new QPushButton("Cancel", row);
            const QString id = QString::fromStdString(transfer.id);
            connect(cancel, &QPushButton::clicked, this, [this, id] { emit cancelRequested(id); });
            line->addWidget(cancel);
        }
        progress_->addWidget(row);
    }
}

void FilePage::setDetail(const QString& text) {
    detail_->setText(text);
}

void FilePage::setSendEnabled(bool enabled) {
    sendFiles_->setEnabled(enabled);
    sendFolder_->setEnabled(enabled);
}

}
