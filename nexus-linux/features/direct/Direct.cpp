#include "Direct.hpp"
#include "DirectPolicy.hpp"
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
#include <QDBusVariant>
#include <QPointer>
#include <QMessageBox>
#include <QPushButton>
#include <QTimer>
#include <algorithm>
#include <thread>
#include <utility>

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
    int pairLimit() const {
        if (path_.isEmpty()) return direct::pairPayload(mtu_);
        // Older BlueZ releases omit MTU. Keep the default ATT size in that case.
        auto get = QDBusMessage::createMethodCall("org.bluez", path_, "org.freedesktop.DBus.Properties", "Get");
        get << QString("org.bluez.GattCharacteristic1") << QString("MTU");
        QDBusReply<QDBusVariant> result = QDBusConnection::systemBus().call(get, QDBus::Block, 1000);
        return direct::pairPayload(result.isValid() ? result.value().variant().toInt() : 0);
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
    if (!link.write(probe) || link.read() != AttBytes{1}) return false;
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
               const QString& characteristic, const QByteArray& host, direct::DirectNetwork& network, const std::atomic_bool& stop, std::atomic_bool& opening, QString& error) {
    error = "Could not negotiate Nexus Direct over Bluetooth.";
    Channel link;
    AttBytes ready;
    std::optional<Address> owner;
    if (host.isEmpty()) {
        bool opened = link.open(characteristic, address, type);
        // The phone closes the wake-only link right after writing 0x14. Its
        // ATT channel can stay busy for a moment before a raw link is free.
        for (int attempt = 0; !opened && characteristic.isEmpty() && !stop && attempt < 40; ++attempt) {
            std::this_thread::sleep_for(std::chrono::milliseconds(250));
            opened = link.open(characteristic, address, type);
        }
        if (!opened) return false;
        if (!negotiate(core, link, target, key, ready, stop)) return false;
    } else {
        owner.emplace();
        std::copy(host.begin(), host.end(), owner->begin());
    }
    std::uint8_t name[33]{}, password[33]{};
    if (stop || !core.check(nexus_direct_credentials(core.raw(), &key, name, password))) return false;
    const auto local = network.start(QString::fromLatin1(reinterpret_cast<char*>(name)),
                                     QString::fromLatin1(reinterpret_cast<char*>(password)), owner, stop);
    std::fill(std::begin(password), std::end(password), 0);
    if (stop || !local) {
        switch (network.failure) {
        case direct::DirectNetwork::Failure::Adapter: error = "No compatible Wi-Fi adapter is available in NetworkManager."; break;
        case direct::DirectNetwork::Failure::Activation: error = "NetworkManager could not activate the temporary Wi-Fi network."; break;
        case direct::DirectNetwork::Failure::Address: error = "The temporary network did not assign an IP address."; break;
        case direct::DirectNetwork::Failure::Cancelled: error.clear(); break;
        }
        return false;
    }
    if (!owner) {
        ready.insert(ready.end(), local->begin(), local->end());
        if (!link.write(ready)) return false;
    }
    opening = true;
    error = "Wi-Fi connected, but the secure session could not be established.";
    NexusUuid peer{};
    return !stop && core.check(nexus_direct_open(core.raw(), &key, local->data(), owner ? owner->data() : local->data(), &peer))
        && same(peer, target);
}
}

Direct::Direct(Session* session, BluetoothNearby* radio, QObject* parent)
    : QObject(parent), session_(session), radio_(radio) {
    radio->directRead = [this](const QString& from) { return read(from); };
    radio->directWrite = [this](const QString& from, const QByteArray& data) { return write(from, data); };
    radio->directBusy = [self = QPointer<Direct>(this)](const QString& path) {
        return self && (self->owner_ == path || (self->pairRun_ && self->pairRun_->path == path));
    };
    radio->directDisconnected = [self = QPointer<Direct>(this)](const QString& path) {
        if (self && self->owner_ == path && (!same(self->pairKey_, {}) || self->reply_ == QByteArray(1, 0x21)))
            self->reset();
    };
    auto* timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, &Direct::poll);
    timer->start(500);
}

Direct::~Direct() {
    if (pairRun_) {
        pairRun_->stop = true;
        NexusUuid key{};
        {
            std::lock_guard<std::mutex> lock(pairRun_->keyMutex);
            key = pairRun_->key;
        }
        if (!same(key, NexusUuid{})) nexus_direct_cancel(pairRun_->core->raw(), &key);
    }
    if (!same(pairKey_, {})) nexus_direct_cancel(session_->core()->raw(), &pairKey_);
    if (run_) run_->cancel();
}

void Direct::send(const QString& id, const QStringList& paths) {
    if (!pendingFiles_.isEmpty() || run_ || !peer_.isEmpty()) {
        session_->setStatus("Finish the active session before changing Wi-Fi.");
        return;
    }
    sendPeer_ = id;
    pendingFiles_ = paths;
    start(id);
    if (pendingFiles_.isEmpty()) return;
    if (peer_ != id) {
        pendingFiles_.clear();
        sendPeer_.clear();
        session_->setStatus("The device is no longer available for Nexus Direct.");
    } else session_->setStatus("Waiting for the other device to allow this connection.");
}

void Direct::connectRoute(const QString& id, std::function<void(bool)> done) {
    if (!done) return;
    const auto* device = session_->device(id);
    if (device && device->direct) {
        done(true);
        return;
    }
    const bool hasRoute = device && !device->host.empty() && device->port > 0;
    if (!device || !device->online || hasRoute || !direct::canHost(device->platform, device->trust, device->bluetooth, device->lan)) {
        done(false);
        return;
    }
    if (connectDone_ || run_ || pairRun_ || !owner_.isEmpty() || !peer_.isEmpty()) {
        done(false);
        return;
    }
    connectPeer_ = id;
    connectDone_ = std::move(done);
    start(id);
    if (peer_ != id && connectDone_) {
        auto callback = std::move(connectDone_);
        connectDone_ = {};
        connectPeer_.clear();
        callback(false);
    }
}

void Direct::cancelConnect(const QString& id) {
    if (!connectDone_ || connectPeer_ != id) return;
    connectDone_ = {};
    connectPeer_.clear();
    stop();
}

void Direct::pair(const QString& id, std::function<void(bool)> done, bool refresh) {
    if (!done) return;
    if (pairRun_ || run_ || !owner_.isEmpty() || !waiting_.isEmpty() || !same(pairKey_, NexusUuid{})) {
        done(false);
        return;
    }
    NexusUuid target{};
    if (!parseUuid(id.toStdString(), target.bytes)) {
        done(false);
        return;
    }
    auto state = std::make_shared<PairRun>();
    state->path = radio_->devicePath(id);
    state->core = session_->sharedCore();
    state->seen = target;
    if (!state->core) {
        done(false);
        return;
    }
    pairRun_ = state;
    QPointer<Direct> self(this);
    radio_->directChannel(id, [self, state, target, done, refresh](QString path, std::string address, std::string type) {
        if (!self || self->pairRun_ != state) {
            done(false);
            return;
        }
        if ((path.isEmpty() && address.empty()) || state->stop) {
            self->pairRun_.reset();
            done(false);
            return;
        }
        const auto core = state->core;
        std::thread([self, state, core, target, path, address, type, done, refresh] {
            Channel link;
            NexusUuid seen{}, local{};
            bool ok = link.open(path, address, type);
            auto presence = ok ? link.read() : std::nullopt;
            ok = ok && presence && presence->size() == 16;
            if (ok) {
                std::copy(presence->begin(), presence->end(), seen.bytes);
                NexusUuid resolved{};
                ok = core->check(nexus_resolve_presence(core->raw(), &seen, &resolved)) && same(seen, resolved) &&
                     same(seen, target) && core->check(nexus_presence_id(core->raw(), &local)) && !same(local, seen);
            }
            if (ok && !state->stop) {
                AttBytes probe{static_cast<std::uint8_t>(refresh ? 0x18 : 0x17)};
                probe.insert(probe.end(), std::begin(local.bytes), std::end(local.bytes));
                ok = link.write(probe);
                auto answer = ok ? link.read() : std::nullopt;
                ok = answer && *answer == AttBytes{0x02};
            } else {
                ok = false;
            }
            NexusUuid key{}, peer{};
            if (ok && !state->stop) {
                {
                    std::lock_guard<std::mutex> lock(state->keyMutex);
                    state->key = {};
                }
                ok = core->check(nexus_direct_pair_begin(core->raw(), &seen, refresh ? 3 : 1, &key));
                if (ok) {
                    std::lock_guard<std::mutex> lock(state->keyMutex);
                    state->key = key;
                }
            } else {
                ok = false;
            }
            bool remoteDone = false;
            const int limit = ok ? link.pairLimit() : 19;
            AttBytes input;
            while (ok && !state->stop) {
                if (remoteDone && !same(peer, NexusUuid{})) break;
                AttBytes output;
                if (same(peer, NexusUuid{})) {
                    std::uint8_t out[128]{};
                    size_t count = 0;
                    if (!core->check(nexus_direct_pair_io_limited(core->raw(), &key, input.empty() ? nullptr : input.data(),
                            input.size(), out, limit, &count, &peer))) {
                        ok = false;
                        break;
                    }
                    output.assign(out, out + std::min<size_t>(count, sizeof(out)));
                }
                if (remoteDone && !same(peer, NexusUuid{})) break;
                AttBytes packet{0x20};
                packet.insert(packet.end(), output.begin(), output.end());
                if (!link.write(packet)) {
                    ok = false;
                    break;
                }
                auto got = link.read();
                if (!got) {
                    ok = false;
                    break;
                }
                if (*got == AttBytes{0x21}) {
                    remoteDone = true;
                    input.clear();
                } else if (!got->empty() && (*got)[0] == 0x20) {
                    remoteDone = false;
                    input.assign(got->begin() + 1, got->end());
                } else {
                    ok = false;
                    break;
                }
                if (!same(peer, NexusUuid{}) && !input.empty()) {
                    ok = false;
                    break;
                }
                if (output.empty() && input.empty() && !state->stop) {
                    std::this_thread::sleep_for(std::chrono::milliseconds(100));
                }
            }
            if (!ok || state->stop || same(peer, NexusUuid{})) {
                if (!same(key, NexusUuid{})) nexus_direct_cancel(core->raw(), &key);
                QMetaObject::invokeMethod(QApplication::instance(), [self, state, done] {
                    if (self && self->pairRun_ == state) self->pairRun_.reset();
                    done(false);
                }, Qt::QueuedConnection);
                return;
            }
            QMetaObject::invokeMethod(QApplication::instance(), [self, state, done] {
                if (!self || state->stop || self->pairRun_ != state) {
                    done(false);
                    return;
                }
                self->pairRun_.reset();
                if (self->session_) self->session_->refresh();
                if (self->changed) self->changed();
                done(true);
            }, Qt::QueuedConnection);
        }).detach();
    });
}

void Direct::completeConnect(bool ok) {
    auto callback = std::move(connectDone_);
    connectDone_ = {};
    connectPeer_.clear();
    if (callback) callback(ok);
}

void Direct::start(const QString& id, bool requested, bool raw) {
    if (run_ || pairRun_ || !owner_.isEmpty() || !peer_.isEmpty()) return;
    const auto* device = session_->device(id);
    if (!device || !device->online || !direct::canHost(device->platform, device->trust, device->bluetooth, device->lan)) return;
    NexusUuid target{};
    if (!parseUuid(id.toStdString(), target.bytes)) return;
    const bool checkAdapters = device->platform == "linux" && !requested;
    const auto token = ++generation_;
    waiting_ = peer_ = id;
    waitingUntil_ = QDateTime::currentMSecsSinceEpoch() + 55000;
    if (changed) changed();
    if (checkAdapters) {
        // D-Bus may block. Recheck the route after inspecting the adapters.
        std::thread([self = QPointer<Direct>(this), core = session_->sharedCore(), target, id, token] {
            const auto options = direct::DirectNetwork::options();
            const int plan = nexus_direct_plan_wifi(core->raw(), &target, options.canHost, options.preferJoin(), false);
            QMetaObject::invokeMethod(QApplication::instance(), [self, id, target, token, plan, options] {
                if (!self || self->generation_ != token || self->waiting_ != id || !self->owner_.isEmpty()) return;
                if (plan == 4 && !options.canJoin) {
                    self->reset();
                    self->session_->setStatus("No compatible Wi-Fi adapter is available in NetworkManager.");
                    return;
                }
                self->applyPlan(id, target, plan);
            }, Qt::QueuedConnection);
        }).detach();
        return;
    }
    const auto plan = nexus_direct_plan_wifi(session_->core()->raw(), &target, true, false, requested);
    if (requested && plan != 3) { reset(); return; }
    applyPlan(id, target, plan, raw);
}

void Direct::applyPlan(const QString& id, NexusUuid target, int plan, bool raw) {
    if (plan == 1 || plan == 6) {
        // LAN may have arrived during the adapter query. Finish the original
        // send once, without asking the other computer to create a network.
        const auto paths = pendingFiles_;
        pendingFiles_.clear();
        sendPeer_.clear();
        auto media = std::move(connectDone_);
        connectDone_ = {};
        connectPeer_.clear();
        reset();
        session_->refresh();
        const auto* device = session_->device(id);
        if (media) {
            const bool ready = device && device->trust == 1 && device->online && device->port > 0 &&
                !device->host.empty() && (device->direct || device->lan);
            media(ready);
        }
        if (paths.isEmpty()) return;
        session_->setStatus({});
        if (!device || device->trust != 1 || !device->online || (!device->lan && !device->direct)) {
            session_->setStatus("The device is no longer available for Nexus Direct.");
        } else if (!session_->sendFilesTo(id, paths) && session_->status().isEmpty()) {
            session_->setStatus("This device cannot receive files.");
        }
        return;
    }
    if (plan == 4 || plan == 5) {
        requestHost(id);
        return;
    }
    if (plan != 3) { reset(); return; }
    radio_->directChannel(id, [self = QPointer<Direct>(this), target, id, token = generation_, raw](QString path, std::string address, std::string type) {
        if (!self || self->generation_ != token || self->run_ || !self->owner_.isEmpty() || self->waiting_ != id) return;
        self->waiting_.clear();
        self->launch({}, target, address, type, {}, path);
    }, raw);
}

void Direct::requestHost(const QString& id, int retries) {
    NexusUuid target{};
    if (!parseUuid(id.toStdString(), target.bytes)) return;
    radio_->directChannel(id, [self = QPointer<Direct>(this), target, retries, token = generation_](QString path, std::string address, std::string type) {
        if (!self || self->generation_ != token || self->waiting_.isEmpty()) return;
        auto core = self->session_->sharedCore();
        // Keep the GUI and BlueZ peripheral responsive during the outgoing request.
        std::thread([self, core, target, path, address, type, token, retries] {
            Channel link;
            NexusUuid seen{}, resolved{}, local{};
            bool accepted = link.open(path, address, type);
            auto value = accepted ? link.read() : std::nullopt;
            // A presence read may still own the LE link. Retry only before a wake was sent.
            if (!value && retries > 0) {
                QTimer::singleShot(1500, QApplication::instance(), [self, target, token, retries] {
                    if (!self || self->generation_ != token || !self->owner_.isEmpty()) return;
                    const auto id = QString::fromStdString(formatUuid(target.bytes));
                    if (self->waiting_ == id) self->requestHost(id, retries - 1);
                });
                return;
            }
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
            if (!accepted) QMetaObject::invokeMethod(QApplication::instance(), [self, target, token] {
                if (self && self->generation_ == token && self->waiting_ == QString::fromStdString(formatUuid(target.bytes))) self->reset();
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
    state->target = target;
    std::thread([state, target, address, type, host, characteristic] {
        auto& core = state->core;
        {
            direct::DirectNetwork network;
            network.confirmSwitch = [state] {
                state->consent = 1;
                for (int i = 0; i < 120 && !state->stop && state->consent > 0 && state->consent < 3; ++i)
                    std::this_thread::sleep_for(std::chrono::milliseconds(100));
                return !state->stop && state->consent == 3;
            };
            if (establish(*core, state->key, target, address, type, characteristic, host, network, state->stop, state->opening, state->error)) {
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
    if (run_ && run_->connected && !run_->done && !run_->stop && connectDone_ && connectPeer_ == peer_) {
        session_->refresh();
        const auto* device = session_->device(peer_);
        if (device && device->trust == 1 && device->online && !device->host.empty() && device->port > 0)
            completeConnect(true);
    }
    if (run_ && run_->connected && !run_->stop && !run_->done && !pendingFiles_.isEmpty() && sendPeer_ == peer_) {
        const auto* peer = session_->device(peer_);
        if (peer && peer->direct && peer->online && peer->trust == 1) {
            const auto paths = pendingFiles_;
            const auto id = sendPeer_;
            pendingFiles_.clear();
            sendPeer_.clear();
            session_->setStatus({});
            if (!session_->sendFilesTo(id, paths) && session_->status().isEmpty())
                session_->setStatus("This device cannot receive files.");
        }
    }
    if (run_ && run_->connected && !run_->done && !run_->stop)
        nexus_direct_poll(run_->core->raw(), &run_->target, busy && busy());
    if (run_ && run_->consent == 1 && !run_->stop) {
        auto state = run_;
        state->consent = 2;
        if (busy && busy()) {
            state->consent = -1;
            QMessageBox::information(QApplication::activeWindow(), L::t("Nexus Direct"), L::t("Finish the active session before changing Wi-Fi."));
            return;
        }
        auto* box = new QMessageBox(QMessageBox::Question, L::t("Change Wi-Fi for Nexus Direct?"),
            L::t("This PC will leave its current Wi-Fi network. Nexus will try to restore it afterwards."),
            QMessageBox::NoButton, QApplication::activeWindow());
        box->setAttribute(Qt::WA_DeleteOnClose);
        auto* cancel = box->addButton(L::t("Cancel"), QMessageBox::RejectRole);
        box->setDefaultButton(cancel);
        auto* allow = box->addButton(L::t("Change Wi-Fi"), QMessageBox::AcceptRole);
        connect(box, &QMessageBox::finished, this, [this, state, box, allow](int) {
            state->consent = run_ == state && box->clickedButton() == allow && !(busy && busy()) ? 3 : -1;
        });
        QTimer::singleShot(10000, box, &QMessageBox::reject);
        box->open();
    }
    if (!owner_.isEmpty() && QDateTime::currentMSecsSinceEpoch() >= deadline_) reset();
    if (!waiting_.isEmpty() && QDateTime::currentMSecsSinceEpoch() >= waitingUntil_) reset();
    if (!run_ || !run_->done) return;
    const auto error = !run_->connected && !run_->stop ? run_->error : QString{};
    const bool media = static_cast<bool>(connectDone_);
    run_.reset();
    reset();
    if (!error.isEmpty() && !media) QMessageBox::information(QApplication::activeWindow(), L::t("Nexus Direct"), L::t(error));
}

void Direct::reset() {
    ++generation_;
    if (!same(attempt_, {})) nexus_direct_cancel(session_->core()->raw(), &attempt_);
    if (!same(pairKey_, {})) nexus_direct_cancel(session_->core()->raw(), &pairKey_);
    attempt_ = {};
    pairKey_ = {};
    peer_.clear();
    waiting_.clear();
    owner_.clear();
    reply_.clear();
    if (!pendingFiles_.isEmpty()) {
        pendingFiles_.clear();
        sendPeer_.clear();
        session_->setStatus("The device is no longer available for Nexus Direct.");
    }
    if (connectDone_) completeConnect(false);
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
    if (run_ || pairRun_ || from.isEmpty() || input.isEmpty()) return false;
    auto& core = *session_->core();
    const auto kind = std::uint8_t(input[0]);
    if (kind == 0x17 || kind == 0x18) {
        if (!owner_.isEmpty() || !same(pairKey_, {}) || !same(attempt_, {}) || !waiting_.isEmpty() || input.size() != 17) {
            return false;
        }
        NexusUuid seen{}, local{}, key{};
        std::copy_n(input.constData() + 1, 16, seen.bytes);
        if (!core.check(nexus_presence_id(core.raw(), &local)) || same(seen, local)) return false;
        refreshingPresence_ = kind == 0x18;
        if (!core.check(nexus_direct_pair_begin(core.raw(), &seen, refreshingPresence_ ? 2 : 0, &key))) return false;
        pairKey_ = key;
        pairLimit_ = 19;
        owner_ = from;
        reply_ = QByteArray(1, 0x02);
        deadline_ = QDateTime::currentMSecsSinceEpoch() + (refreshingPresence_ ? 30000 : 150000);
        return true;
    }
    if (kind == 0x20 && same(pairKey_, {})) {
        return owner_ == from && input.size() == 1 && reply_ == QByteArray(1, 0x21);
    }
    if (kind == 0x20 && !same(pairKey_, {})) {
        if (owner_ != from || input.size() > 129) return false;
        pairLimit_ = std::max(pairLimit_, static_cast<int>(input.size()) - 1);
        std::uint8_t out[128]{};
        size_t count = 0;
        NexusUuid peer{};
        const NexusResult result = nexus_direct_pair_io_limited(
            core.raw(), &pairKey_, reinterpret_cast<const std::uint8_t*>(input.constData() + 1), input.size() - 1,
            out, pairLimit_, &count, &peer);
        if (!core.check(result)) {
            nexus_direct_cancel(core.raw(), &pairKey_);
            pairKey_ = {};
            owner_.clear();
            reply_.clear();
            deadline_ = 0;
            return false;
        }
        if (!refreshingPresence_) deadline_ = QDateTime::currentMSecsSinceEpoch() + 150000;
        if (!same(peer, {})) {
            pairKey_ = {};
            reply_ = QByteArray(1, 0x21);
            deadline_ = QDateTime::currentMSecsSinceEpoch() + 5000;
            session_->refresh();
            if (changed) changed();
        } else {
            reply_ = QByteArray(1, 0x20);
            reply_.append(reinterpret_cast<const char*>(out), static_cast<int>(std::min<size_t>(count, sizeof(out))));
        }
        return true;
    }
    if (owner_.isEmpty()) {
        if (input.size() < 17 || input.size() > 65) return false;
        NexusUuid seen{};
        std::copy_n(input.constData() + 1, 16, seen.bytes);
        if (!core.check(nexus_resolve_presence(core.raw(), &seen, &target_)) || same(seen, target_)) return false;
        const auto id = QString::fromStdString(formatUuid(target_.bytes));
        const auto* record = session_->trustedRecord(id);
        const auto* live = session_->device(id);
        // Android also uses 0x14 as the first host probe when we asked it to host.
        if (kind == 0x14 && waiting_.isEmpty() && input.size() == 17 && record && record->trust == 1 &&
            (record->platform == "ios" || record->platform == "macos" || record->platform == "linux" ||
             record->platform == "android") && (!live || !live->lan)) {
            if (QDateTime::currentMSecsSinceEpoch() < nextWake_) return false;
            nextWake_ = QDateTime::currentMSecsSinceEpoch() + 10000;
            const bool raw = record->platform == "ios";
            QTimer::singleShot(500, this, [this, id, raw] {
                ask(id, [this, id, raw](bool allowed) { if (allowed) start(id, true, raw); });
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
