#include "SendDialog.hpp"

#include "L.hpp"
#include "Session.hpp"
#include "ui/Ui.hpp"

#include <QFileInfo>
#include <QLabel>
#include <QPushButton>
#include <QTimer>
#include <QVBoxLayout>

namespace nexus {

SendDialog::SendDialog(Session* session, QStringList paths, QWidget* parent) : QDialog(parent), session_(session), paths_(std::move(paths)) {
    setWindowTitle(L::t("Share with Nexus"));
    setWindowIcon(QIcon(":/nexus/logo.png"));
    resize(420, 460);
    auto* column = new QVBoxLayout(this);
    column->setContentsMargins(20, 20, 20, 20);
    column->setSpacing(10);
    const QString first = QFileInfo(paths_.first()).fileName();
    column->addWidget(sectionTitle(paths_.size() == 1 ? first : L::f("%@ and %lld more", first, static_cast<int>(paths_.size() - 1)), this));
    column->addWidget(noteLabel("Pick the device to send to.", this));
    devices_ = new DeviceListWidget(this);
    column->addWidget(devices_, 1);
    status_ = noteLabel("", this);
    column->addWidget(status_);
    auto* cancel = button("Cancel", this);
    column->addWidget(cancel, 0, Qt::AlignRight);
    connect(cancel, &QPushButton::clicked, this, &QDialog::reject);
    connect(devices_, &DeviceListWidget::picked, this, &SendDialog::send);
    connect(session_, &Session::changed, this, &SendDialog::fill);
    fill();
}

void SendDialog::fill() {
    std::vector<ListRow> rows;
    for (const auto& device : session_->devices()) {
        if (device.trust == 1 && device.online && device.lan && !device.host.empty() && device.port > 0) {
            rows.push_back({QString::fromStdString(device.id), QString::fromStdString(device.name), "Online", QString::fromStdString(presentationPlatform(device.platform, device.capabilities))});
        }
    }
    std::sort(rows.begin(), rows.end(), [](const ListRow& a, const ListRow& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });
    devices_->setRows(rows, {});
    if (rows.empty()) {
        status_->setText(L::t("Looking for devices…"));
    } else if (status_->text() == L::t("Looking for devices…")) {
        status_->clear();
    }
}

void SendDialog::send(const QString& id) {
    const Device* device = session_->device(id);
    if (device == nullptr) {
        return;
    }
    const QString name = QString::fromStdString(device->name);
    if (!session_->sendFilesTo(id, paths_)) {
        status_->setText(session_->status().isEmpty() ? L::t("This device cannot receive files.") : session_->status());
        return;
    }
    devices_->setEnabled(false);
    status_->setText(L::f("Sending to %@.", name));
    QTimer::singleShot(900, this, &QDialog::accept);
}

}
