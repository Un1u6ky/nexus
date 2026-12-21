#include "Direct.hpp"
#include "DirectNetwork.hpp"
#include "BluetoothNearby.hpp"
#include "LeAtt.hpp"
#include "Session.hpp"
#include "Uuid.hpp"
#include "L.hpp"
#include <QApplication>
#include <QDateTime>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusReply>
#include <QPointer>
#include <QMessageBox>
#include <QPushButton>
#include <QTimer>
#include <algorithm>
#include <thread>

namespace nexus {
namespace {
constexpr auto exchange = "e7584e58-5553-426c-4500-4e6578757306";
using direct::Address;

bool same(const NexusUuid& a, const NexusUuid& b) {
    return std::equal(std::begin(a.bytes), std::end(a.bytes), b.bytes);
}

// Prefer the existing BlueZ link for paired phones. Otherwise use the same LE
// transport as presence discovery, negotiating the MTU once per connection.
class Channel {
public:
    bool open(const QString& path, const std::string& address, const std::string& type) {
        path_ = path;
        return !path_.isEmpty() || link_.open(address, type);
    }
    std::optional<AttBytes> read() {
        if (path_.isEmpty()) {
            if (!mtu_) return attRead(link_, uuid_, 5000, &mtu_);
            return attReadValue(link_, uuid_, 5000, mtu_);
        }
        auto message = call("ReadValue");
        message << QVariantMap();
        QDBusReply<QByteArray> result = QDBusConnection::systemBus().call(message, QDBus::Block, 5000);
        if (!result.isValid()) return {};
        const auto value = result.value();
        return AttBytes(value.begin(), value.end());
    }
    bool write(const AttBytes& value) {
        if (path_.isEmpty()) return attWrite(link_, uuid_, value, 5000, mtu_);
        auto message = call("WriteValue");
        message << QByteArray(reinterpret_cast<const char*>(value.data()), value.size()) << QVariantMap{{"type", "request"}};
        return QDBusConnection::systemBus().call(message, QDBus::Block, 5000).type() == QDBusMessage::ReplyMessage;
    }
private:
    QDBusMessage call(const QString& method) const {
        return QDBusMessage::createMethodCall("org.bluez", path_, "org.bluez.GattCharacteristic1", method);
    }
    LeLink link_;
    QString path_;
    std::uint16_t mtu_ = 0;
    Uuid128 uuid_ = *att::uuid(exchange);
};

bool negotiate(Core& core, Channel& link, NexusUuid target, NexusUuid& key, AttBytes& ready,
               const std::atomic_bool& stop) {
    auto presence = link.read();
    if (!presence || presence->size() != 16) return false;
    NexusUuid seen{}, resolved{}, local{};
    std::copy(presence->begin(), presence->end(), seen.bytes);
    if (!core.check(nexus_resolve_presence(core.raw(), &seen, &resolved)) || !same(target, resolved) ||
        same(seen, resolved) || !core.check(nexus_presence_id(core.raw(), &local))) return false;
    AttBytes probe{0x15};
    probe.insert(probe.end(), std::begin(local.bytes), std::end(local.bytes));
    if (!link.write(probe) ||
        link.read() != AttBytes{1}) return false;
    ready.resize(17);
    if (!core.check(nexus_direct_begin(core.raw(), &target, 1, &key, ready.data()))) return false;
    for (int round = 0; round < 2; ++round) {
        if (stop || !link.write(ready)) return false;
        auto input = link.read();
        for (int i = 0; !stop && input == AttBytes{0x12} && i < 72; ++i) {
            std::this_thread::sleep_for(std::chrono::milliseconds(300));
            input = link.read();
        }
        if (!input || input->size() != 17 ||
            !core.check(nexus_direct_step(core.raw(), &key, input->data(), input->size(), ready.data()))) return false;
    }
    return true;
}

bool establish(Core& core, NexusUuid& key, NexusUuid target, const std::string& address, const std::string& type,
               const QString& characteristic, const QByteArray& host, direct::DirectNetwork& network, const std::atomic_bool& stop, std::atomic_bool& opening) {
    Channel link;
    AttBytes ready;
    std::optional<Address> owner;
    if (host.isEmpty()) {
        if (!link.open(characteristic, address, type) || !negotiate(core, link, target, key, ready, stop)) return false;
    } else {
        owner.emplace();
        std::copy(host.begin(), host.end(), owner->begin());
    }
    std::uint8_t name[33]{}, password[33]{};
    if (stop || !core.check(nexus_direct_credentials(core.raw(), &key, name, password))) return false;
    const auto local = network.start(QString::fromLatin1(reinterpret_cast<char*>(name)),
                                     QString::fromLatin1(reinterpret_cast<char*>(password)), owner, stop);
    std::fill(std::begin(password), std::end(password), 0);
    if (stop || !local) return false;
    if (!owner) {
        ready.insert(ready.end(), local->begin(), local->end());
        if (!link.write(ready)) return false;
    }
    opening = true;
    NexusUuid peer{};
    return !stop && core.check(nexus_direct_open(core.raw(), &key, local->data(), owner ? owner->data() : local->data(), &peer))
        && same(peer, target);
}
}

Direct::Direct(Session* session, BluetoothNearby* radio, QObject* parent)
    : QObject(parent), session_(session), radio_(radio) {
    radio->directRead = [this](const QString& from) { return read(from); };
    radio->directWrite = [this](const QString& from, const QByteArray& data) { return write(from, data); };
    auto* timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, &Direct::poll);
    timer->start(500);
}

Direct::~Direct() { if (run_) run_->cancel(); }

void Direct::start(const QString& id) {
    if (run_ || !owner_.isEmpty()) return;
    const auto* device = session_->device(id);
    if (!device || !device->online || !direct::canHost(device->platform, device->trust, device->bluetooth, device->lan)) return;
    if (device->platform == "windows" || device->platform == "android") {
        requestHost(id);
        return;
    }
    NexusUuid target{};
    if (!parseUuid(id.toStdString(), target.bytes)) return;
    radio_->directChannel(id, [self = QPointer<Direct>(this), target, id](QString path, std::string address, std::string type) {
        if (!self || self->run_ || !self->owner_.isEmpty()) return;
        self->peer_ = id;
        self->launch({}, target, address, type, {}, path);
    });
}

void Direct::requestHost(const QString& id) {
    NexusUuid target{};
    if (!parseUuid(id.toStdString(), target.bytes)) return;
    waiting_ = peer_ = id;
    waitingUntil_ = QDateTime::currentMSecsSinceEpoch() + 55000;
    if (changed) changed();
    radio_->directChannel(id, [self = QPointer<Direct>(this), target](QString path, std::string address, std::string type) {
        if (!self || self->waiting_.isEmpty()) return;
        auto core = self->session_->sharedCore();
        // Keep the GUI and BlueZ peripheral responsive during the outgoing request.
        std::thread([self, core, target, path, address, type] {
            Channel link;
            NexusUuid seen{}, resolved{}, local{};
            bool accepted = link.open(path, address, type);
            auto value = accepted ? link.read() : std::nullopt;
            accepted = value && value->size() == 16;
            if (accepted) {
                std::copy(value->begin(), value->end(), seen.bytes);
                accepted = core->check(nexus_resolve_presence(core->raw(), &seen, &resolved)) && same(target, resolved) &&
                           core->check(nexus_presence_id(core->raw(), &local));
            }
            if (accepted) {
                AttBytes request{0x14};
                request.insert(request.end(), std::begin(local.bytes), std::end(local.bytes));
                accepted = link.write(request);
            }
            if (!accepted) QMetaObject::invokeMethod(QApplication::instance(), [self, target] {
                if (self && self->waiting_ == QString::fromStdString(formatUuid(target.bytes))) self->reset();
            }, Qt::QueuedConnection);
        }).detach();
    });
}

void Direct::ask(const QString& id, std::function<void(bool)> decision) {
    const auto* record = session_->trustedRecord(id);
    if (!record) { decision(false); return; }
    auto* box = new QMessageBox(QMessageBox::Question, L::t("Nexus Direct"),
        L::f("Allow %@ to connect through Nexus Direct?", QString::fromStdString(record->name)),
        QMessageBox::NoButton, QApplication::activeWindow());
    box->setAttribute(Qt::WA_DeleteOnClose);
    auto* allow = box->addButton(L::t("Connect"), QMessageBox::AcceptRole);
    box->addButton(L::t("Cancel"), QMessageBox::RejectRole);
    connect(box, &QMessageBox::finished, this, [box, allow, decision](int) { decision(box->clickedButton() == allow); });
    QTimer::singleShot(20000, box, &QMessageBox::reject);
    box->open();
}

void Direct::launch(NexusUuid key, NexusUuid target, std::string address, std::string type, QByteArray host, QString characteristic) {
    run_ = std::make_shared<Run>();
    auto state = run_;
    state->core = session_->sharedCore();
    state->key = key;
    std::thread([state, target, address, type, host, characteristic] {
        auto& core = state->core;
        {
            direct::DirectNetwork network;
            if (establish(*core, state->key, target, address, type, characteristic, host, network, state->stop, state->opening)) {
                state->connected = true;
                while (!state->stop && nexus_direct_active(core->raw(), &target))
                    std::this_thread::sleep_for(std::chrono::milliseconds(500));
                nexus_direct_close(core->raw(), &target);
            }
            nexus_direct_cancel(core->raw(), &state->key);
        }
        state->done = true;
    }).detach();
    if (changed) changed();
}

void Direct::stop() {
    if (run_) run_->cancel();
    else reset();
}

void Direct::poll() {
    if (!owner_.isEmpty() && QDateTime::currentMSecsSinceEpoch() >= deadline_) reset();
    if (!waiting_.isEmpty() && QDateTime::currentMSecsSinceEpoch() >= waitingUntil_) reset();
    if (!run_ || !run_->done) return;
    const bool failed = !run_->connected && !run_->stop;
    run_.reset();
    reset();
    if (failed) QMessageBox::information(QApplication::activeWindow(), L::t("Nexus Direct"),
        L::t("Check Bluetooth and make sure NetworkManager has a free Wi-Fi adapter."));
}

void Direct::reset() {
    if (!same(attempt_, {})) nexus_direct_cancel(session_->core()->raw(), &attempt_);
    attempt_ = {};
    peer_.clear();
    waiting_.clear();
    owner_.clear();
    reply_.clear();
    if (changed) changed();
}

QByteArray Direct::read(const QString& from) {
    if (run_ || from.isEmpty()) return {};
    if (!owner_.isEmpty()) return owner_ == from ? reply_ : QByteArray{};
    NexusUuid local{};
    auto& core = *session_->core();
    if (!core.check(nexus_presence_id(core.raw(), &local))) return {};
    return QByteArray(reinterpret_cast<char*>(local.bytes), 16);
}

bool Direct::write(const QString& from, const QByteArray& input) {
    if (run_ || from.isEmpty() || input.isEmpty()) return false;
    auto& core = *session_->core();
    const auto kind = std::uint8_t(input[0]);
    if (owner_.isEmpty()) {
        if (input.size() < 17 || input.size() > 65) return false;
        NexusUuid seen{};
        std::copy_n(input.constData() + 1, 16, seen.bytes);
        if (!core.check(nexus_resolve_presence(core.raw(), &seen, &target_)) || same(seen, target_)) return false;
        const auto id = QString::fromStdString(formatUuid(target_.bytes));
        const auto* record = session_->trustedRecord(id);
        const auto* live = session_->device(id);
        if (kind == 0x14 && record && record->trust == 1 && record->platform != "android" &&
            (record->platform == "ios" || record->platform == "macos") && (!live || !live->lan)) {
            if (!waiting_.isEmpty() || QDateTime::currentMSecsSinceEpoch() < nextWake_) return false;
            nextWake_ = QDateTime::currentMSecsSinceEpoch() + 10000;
            QTimer::singleShot(500, this, [this, id] {
                ask(id, [this, id](bool allowed) { if (allowed) start(id); });
            });
            return true;
        }
        if (!waiting_.isEmpty() && waiting_ != id) return false;
        if (kind == 0x14 && waiting_ != id) return false;
        if (!record || !direct::accepts(record->platform, kind, record->trust, live && live->lan)) return false;
        peer_ = id;
        owner_ = from;
        deadline_ = QDateTime::currentMSecsSinceEpoch() + 28000;
        reply_ = QByteArray(1, 1);
        return true;
    }
    if (from != owner_ || input.size() != (kind == 5 ? 21 : 17)) return false;
    std::uint8_t output[17]{};
    if ((kind == 1 && !core.check(nexus_direct_begin(core.raw(), &target_, 0, &attempt_, output))) ||
        !core.check(nexus_direct_step(core.raw(), &attempt_, reinterpret_cast<const std::uint8_t*>(input.constData()), 17, output))) {
        reset();
        return false;
    }
    const QByteArray next(reinterpret_cast<char*>(output), 17);
    if (kind == 3) {
        reply_ = QByteArray(1, 0x12);
        if (waiting_ == peer_) reply_ = next;
        else ask(peer_, [this, key = attempt_, next](bool allowed) {
            if (!same(key, attempt_)) return;
            if (allowed) reply_ = next;
            else reset();
        });
    } else if (kind == 5) {
        if (reply_.size() != 17 || reply_[0] != 4) { reset(); return false; }
        const auto* live = session_->device(peer_);
        if (live && live->lan) { reset(); return false; }
        const auto key = attempt_;
        attempt_ = {};
        owner_.clear();
        waiting_.clear();
        launch(key, target_, {}, {}, input.right(4));
    } else reply_ = next;
    return true;
}
}
