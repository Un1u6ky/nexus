#include "L.hpp"
#include "PrimaryScreen.hpp"
#include "PointerEngine.hpp"
#include "XBridge.hpp"

#include "DesktopPortal.hpp"
#include "InputCapture.hpp"
#include "Mdns.hpp"
#include "PointerDrag.hpp"
#include "Session.hpp"
#include "Uuid.hpp"

#include <algorithm>
#include <QDateTime>
#include <QGuiApplication>
#include <QMetaObject>
#include <QScreen>
#include <QTimer>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QUuid>
#include <QUrl>
#include <QDBusConnection>
#include <QDBusMessage>

#include <arpa/inet.h>
#include <cmath>
#include <cstdio>
#include <poll.h>
#include <sys/socket.h>
#include <memory>
#include <thread>
#include <unistd.h>

namespace nexus {
namespace {

enum Kind { Hello = 1, Enter = 2, Move = 3, Button = 4, Scroll = 5, Leave = 6, Key = 7 };

qint64 now() {
    return QDateTime::currentMSecsSinceEpoch();
}

QString idText(const std::uint8_t* bytes) {
    return QString::fromStdString(formatUuid(bytes));
}

}

PointerEngine::PointerEngine(Session* session, Mdns* mdns, QObject* parent)
    : QObject(parent), session_(session), mdns_(mdns), injector_([this](int code, bool down) { inject_->key(code, down); }) {
    inject_ = new DesktopPortal(session_->dataDir() + "/pointer-portal-token.txt", this);
    capture_ = new InputCapture(this);
    // A removed or blocked computer keeps no pointer key: its sealed packets no longer open here.
    connect(session_, &Session::changed, this, [this] {
        std::lock_guard<std::mutex> guard(lock_);
        for (auto it = neighbors_.begin(); it != neighbors_.end();) {
            const TrustedRecord* record = session_->trustedRecord(it->first);
            it = (record == nullptr || record->trust != 1) ? neighbors_.erase(it) : std::next(it);
        }
    });
    capture_->onActivated = [this](double x, double y, int side) { activated(x, y, side); };
    capture_->onMotion = [this](double dx, double dy) { motion(dx, dy); };
    capture_->onButton = [this](int code, bool down) {
        if (!away_ || (code != 0x110 && code != 0x111)) return;
        const int button = code == 0x111 ? 1 : 0;
        if (down) sentButtons_.insert(button); else sentButtons_.erase(button);
        send(Button, spotX_, spotY_, button, down, 0);
        if (!down) send(Button, spotX_, spotY_, button, false, 0);
    };
    capture_->onWheel = [this](int value) {
        if (away_ && value != 0) send(Scroll, spotX_, spotY_, 0, false, wheelToWire(value, targetIsMac()));
    };
    capture_->onScroll = [this](double dy) {
        if (!away_) return;
        // A touchpad scrolls in pixels: about 10 pixels make one wheel notch of 120.
        scrollCarry_ += dy * 12;
        const int whole = static_cast<int>(scrollCarry_);
        if (whole != 0) {
            scrollCarry_ -= whole;
            send(Scroll, spotX_, spotY_, 0, false, wheelToWire(whole, targetIsMac()));
        }
    };
    capture_->onKey = [this](int code, bool down) {
        if (!away_ || !keyboard_) return;
        for (const auto& key : reader_.key(code, down)) {
            send(Key, key.mac, 0, key.modifiers, key.down, 0);
        }
    };
    capture_->onDeactivated = [this] {
        if (away_) {
            send(Leave, 0, 0, 0, false, 0);
            releaseRemote();
            away_ = false;
            emit changed();
        }
    };
    connect(mdns_, &Mdns::found, this, [this](const QString& type, const MdnsService& service) {
        if (type != "_nexusptr._udp" || !service.txt.count("id")) return;
        const QString id = session_->resolvePresence(service.txt.at("id")).toLower();
        if (id == session_->localId()) return;
        std::lock_guard<std::mutex> guard(lock_);
        announced_.insert(id);
        mdnsHosts_[id] = service.host;
    });
    connect(mdns_, &Mdns::lost, this, [this](const QString& type, const QString&) {
        if (type == "_nexusptr._udp") emit changed();
    });
    mdns_->browse("_nexusptr._udp");
    if (XBridge* bridge = XBridge::instance()) {
        // The window is on Wayland, where a window cannot sit at the screen's edge: XBridge keeps X windows there.
        connect(bridge, &XBridge::edgeDragged, this, [](const QStringList& paths) { EdgeCatcher::dragOver(paths); });
        connect(bridge, &XBridge::edgeLeft, this, [] { EdgeCatcher::dragGone(); });
        connect(bridge, &XBridge::edgeEntered, this, [] { EdgeCatcher::dragEntered(); });
    } else {
        catchers_[0] = new EdgeCatcher(true);
        catchers_[1] = new EdgeCatcher(false);
    }
    connect(session_, &Session::dragFiles, this, [this](const QString& peer, const QString&, const QStringList& paths) {
        std::vector<std::string> list;
        for (const auto& path : paths) list.push_back(path.toStdString());
        act(plan_.ready(peer.toStdString(), list, now()));
    });
    auto* timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, &PointerEngine::tick);
    timer->start(400);
}

PointerEngine::~PointerEngine() {
    setEnabled(false);
    delete catchers_[0];
    delete catchers_[1];
}

void PointerEngine::setEnabled(bool on) {
    if (on == enabled_) {
        return;
    }
    enabled_ = on;
    error_.clear();
    if (!on) {
        if (away_) {
            send(Leave, 0, 0, 0, false, 0);
            releaseRemote();
            away_ = false;
        }
        stopReceiving();
        for (auto* catcher : catchers_) {
            if (catcher != nullptr) catcher->hide();
        }
        if (XBridge* bridge = XBridge::instance()) bridge->watchEdges(false);
        capture_->stop();
        inject_->stop();
        mdns_->unpublish("_nexusptr._udp");
        running_ = false;
        if (receiver_.joinable()) receiver_.join();
        if (socket_ >= 0) {
            ::close(socket_);
            socket_ = -1;
        }
        emit changed();
        return;
    }
    if (!session_->onNetwork()) {
        // A snapshot run: the switch shows on, nothing is captured or sent.
        emit changed();
        return;
    }
    socket_ = ::socket(AF_INET, SOCK_DGRAM, 0);
    const int yes = 1;
    setsockopt(socket_, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes);
    setsockopt(socket_, SOL_SOCKET, SO_BROADCAST, &yes, sizeof yes);
    sockaddr_in local{};
    local.sin_family = AF_INET;
    local.sin_port = htons(kPointerPort);
    local.sin_addr.s_addr = htonl(INADDR_ANY);
    if (::bind(socket_, reinterpret_cast<sockaddr*>(&local), sizeof local) < 0) {
        ::close(socket_);
        socket_ = -1;
        enabled_ = false;
        error_ = "Another program uses port 47621.";
        emit changed();
        return;
    }
    running_ = true;
    receiver_ = std::thread([this] { receiveLoop(); });
    placeEdges();
    announcedId_ = session_->presenceId();
    mdns_->publish("_nexusptr._udp", session_->deviceName(), kPointerPort, {{"id", announcedId_}, {"name", session_->deviceName()}});
    // Input arrives through Mutter; the primary monitor's stream gives the absolute coordinates.
    const QString primary = nexus::primaryScreen() != nullptr ? nexus::primaryScreen()->name() : QString();
    inject_->start(true, [this](bool ok, const QString& error) {
        if (!ok) {
            error_ = error;
            emit changed();
        }
    }, primary);
    capture_->start([this](bool ok, const QString& error) {
        if (!ok) {
            error_ = error;
            emit changed();
        }
    });
    emit changed();
}

bool PointerEngine::heard(const QString& id) const {
    std::lock_guard<std::mutex> guard(lock_);
    return neighbors_.count(id) != 0;
}

bool PointerEngine::targetIsMac() const {
    const TrustedRecord* record = session_->trustedRecord(target_);
    return record != nullptr && record->platform == "macos";
}

void PointerEngine::tick() {
    if (!enabled_) {
        return;
    }
    announce();
    const qint64 time = now();
    bool dropped = false;
    {
        std::lock_guard<std::mutex> guard(lock_);
        for (auto it = neighbors_.begin(); it != neighbors_.end();) {
            if (time - it->second.heard > 3000) {
                it = neighbors_.erase(it);
                dropped = true;
            } else {
                ++it;
            }
        }
        const auto found = neighbors_.find(target_);
        if (found != neighbors_.end()) lastTargetHeard_ = found->second.heard;
    }
    // The other computer went quiet, or its page turned the pointer off: bring the pointer home.
    if (away_ && (time - lastTargetHeard_ > 1000 || !session_->allows(DevicePermissions::Kind::Pointer, target_))) {
        comeHome(exitedLeft_ ? 0 : std::max(capture_->desktop().width() - 1, 0), capture_->desktop().height() / 2);
    }
    if (receiving_ && time - lastRemote_ > 1000) {
        stopReceiving();
    }
    if (dropped) emit changed();
}

void PointerEngine::announce() {
    if (socket_ < 0 || session_->core() == nullptr) {
        return;
    }
    // A rotating id and this run's nonce, no key: a trusted computer reads the id back through its core.
    const QString next = session_->presenceId();
    if (!next.isEmpty() && next != announcedId_) {
        announcedId_ = next;
        mdns_->publish("_nexusptr._udp", session_->deviceName(), kPointerPort, {{"id", announcedId_}, {"name", session_->deviceName()}});
    }
    DeviceId id{};
    parseUuid(announcedId_.toStdString(), id.data());
    const QRect area = inject_->streamRect().isValid() && inject_->streamRect().width() > 0 ? inject_->streamRect() : QRect(QPoint(), nexus::primaryScreen()->size());
    const Bytes bytes = encodeAnnouncement(id, area.width(), area.height(), ownNonce_);
    std::set<QString> hosts = {"255.255.255.255"};
    {
        std::lock_guard<std::mutex> guard(lock_);
        for (const auto& [peer, neighbor] : neighbors_) hosts.insert(neighbor.host);
        for (const auto& [peer, host] : mdnsHosts_) hosts.insert(host);
    }
    for (const auto& device : session_->devices()) {
        if (device.trust == 1 && device.lan && !device.host.empty() && device.platform != "ios" && device.platform != "android") {
            hosts.insert(QString::fromStdString(device.host));
        }
    }
    for (const auto& host : hosts) {
        sockaddr_in to{};
        to.sin_family = AF_INET;
        to.sin_port = htons(kPointerPort);
        if (inet_pton(AF_INET, host.toLatin1().constData(), &to.sin_addr) == 1) {
            ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<sockaddr*>(&to), sizeof to);
        }
    }
}

void PointerEngine::receiveLoop() {
    std::vector<std::uint8_t> buffer(2048);
    while (running_) {
        pollfd waiting{socket_, POLLIN, 0};
        if (::poll(&waiting, 1, 200) <= 0) {
            continue;
        }
        sockaddr_in from{};
        socklen_t length = sizeof from;
        const ssize_t size = ::recvfrom(socket_, buffer.data(), buffer.size(), 0, reinterpret_cast<sockaddr*>(&from), &length);
        if (size <= 0) {
            continue;
        }
        char text[INET_ADDRSTRLEN] = {};
        inet_ntop(AF_INET, &from.sin_addr, text, sizeof text);
        const QString host = QString::fromLatin1(text);
        if (const auto value = readAnnouncement(buffer.data(), static_cast<std::size_t>(size))) {
            QMetaObject::invokeMethod(this, [this, announcement = *value, host] { this->announcement(announcement, host); }, Qt::QueuedConnection);
            continue;
        }
        std::vector<std::pair<QString, DesktopKey>> keys;
        {
            std::lock_guard<std::mutex> guard(lock_);
            for (const auto& [id, neighbor] : neighbors_) keys.emplace_back(id, neighbor.openKey);
        }
        if (keys.empty() || static_cast<std::size_t>(size) != kSealedPointer) {
            continue;
        }
        for (const auto& [id, key] : keys) {
            const auto opened = openPointer(key, buffer.data(), static_cast<std::size_t>(size));
            if (!opened) {
                continue;
            }
            int kind = 0, x = 0, y = 0, width = 0, height = 0, down = 0, scroll = 0;
            std::uint8_t sender[16] = {};
            std::uint8_t button = 0;
            if (nexus_pointer_decode(opened->packet.data(), opened->packet.size(), &kind, sender, &x, &y, &width, &height, &button, &down, &scroll) != 0) {
                continue;
            }
            // Only the owner of the key that opened it may speak for that id, and only with a new counter.
            if (idText(sender) != id) {
                continue;
            }
            {
                std::lock_guard<std::mutex> guard(lock_);
                if (!replay_.fresh(id.toStdString(), opened->counter)) {
                    break;
                }
            }
            QMetaObject::invokeMethod(this, [=] { handle(kind, id, x, y, button, down != 0, scroll); }, Qt::QueuedConnection);
            break;
        }
    }
}

void PointerEngine::announcement(const Announcement& value, const QString& host) {
    const QString id = session_->resolvePresence(idText(value.id.data())).toLower();
    if (id == session_->localId() || session_->core() == nullptr) {
        return;
    }
    const TrustedRecord* record = session_->trustedRecord(id);
    if (record == nullptr || record->trust != 1 || record->platform == "ios" || record->platform == "android") {
        // A computer that is no longer trusted keeps no pointer key here.
        std::lock_guard<std::mutex> guard(lock_);
        neighbors_.erase(id);
        return;
    }
    // The core gives the keys only for a trusted computer: one for what goes to it (its nonce), one for what
    // comes from it (this run's nonce). A computer whose nonce has not changed keeps the keys it has.
    DesktopKey sendKey{};
    DesktopKey openKey{};
    bool known = false;
    {
        std::lock_guard<std::mutex> guard(lock_);
        if (const auto found = neighbors_.find(id); found != neighbors_.end() && found->second.nonce == value.nonce) {
            sendKey = found->second.sendKey;
            openKey = found->second.openKey;
            known = true;
        }
    }
    if (!known) {
        NexusUuid device{};
        const Bytes to = pointerContext(value.nonce);
        const Bytes from = pointerContext(ownNonce_);
        Core* core = session_->core();
        if (!parseUuid(id.toStdString(), device.bytes)
            || !core->check(nexus_udp_key(core->raw(), &device, to.data(), to.size(), sendKey.data()))
            || !core->check(nexus_udp_key(core->raw(), &device, from.data(), from.size(), openKey.data()))) {
            std::lock_guard<std::mutex> guard(lock_);
            neighbors_.erase(id);
            return;
        }
    }
    bool fresh = false;
    {
        std::lock_guard<std::mutex> guard(lock_);
        fresh = neighbors_.count(id) == 0 || neighbors_[id].width != value.width || neighbors_[id].height != value.height;
        neighbors_[id] = {value.width, value.height, host, sendKey, openKey, value.nonce, now()};
        if (id == target_) lastTargetHeard_ = now();
    }
    // A drag held still sends no moves; the announcement shows the other computer is still there.
    if (plan_.peer() == id.toStdString()) {
        lastRemote_ = now();
    }
    if (fresh) emit changed();
}

void PointerEngine::send(int kind, int x, int y, int button, bool down, int scroll) {
    Neighbor neighbor;
    {
        std::lock_guard<std::mutex> guard(lock_);
        const auto found = neighbors_.find(target_);
        if (found == neighbors_.end() || socket_ < 0) return;
        neighbor = found->second;
    }
    DeviceId id{};
    parseUuid(session_->localId().toStdString(), id.data());
    std::uint8_t packet[40] = {};
    if (nexus_pointer_encode(kind, id.data(), x, y, 0, 0, static_cast<std::uint8_t>(button), down ? 1 : 0, scroll, packet) != 0) {
        return;
    }
    std::uint64_t counter = 0;
    {
        std::lock_guard<std::mutex> guard(lock_);
        counter = counter_.next();
    }
    const Bytes sealed = sealPointer(neighbor.sendKey, counter, Bytes(packet, packet + 40));
    sockaddr_in to{};
    to.sin_family = AF_INET;
    to.sin_port = htons(kPointerPort);
    inet_pton(AF_INET, neighbor.host.toLatin1().constData(), &to.sin_addr);
    ::sendto(socket_, sealed.data(), sealed.size(), 0, reinterpret_cast<sockaddr*>(&to), sizeof to);
}

void PointerEngine::setSide(PointerSide side) {
    if (side == side_) {
        return;
    }
    side_ = side;
    if (enabled_ && socket_ >= 0) {
        placeEdges();
    }
    emit changed();
}

void PointerEngine::placeEdges() {
    const bool left = sideAllows(side_, true);
    const bool right = sideAllows(side_, false);
    for (int index = 0; index < 2; ++index) {
        EdgeCatcher* catcher = catchers_[index];
        if (catcher == nullptr) continue;
        if (index == 0 ? left : right) {
            catcher->place();
            catcher->show();
        } else {
            catcher->hide();
        }
    }
    if (XBridge* bridge = XBridge::instance()) {
        // The primary monitor's edges, the only ones the pointer leaves by. XBridge asks XWayland which one it is:
        // Qt on Wayland calls the first output primary.
        bridge->watchEdges(true, QRect(), left, right);
    }
    capture_->setEdges(left, right);
}

void PointerEngine::activated(double x, double y, int side) {
    // Arrangement › On the left or On the right: the other edge stays a plain screen edge.
    if (!sideAllows(side_, side < 0)) {
        const QRect desktop = capture_->desktop();
        capture_->release(side < 0 ? desktop.left() + 2 : desktop.right() - 2, y);
        return;
    }
    // A file dragged over the edge on Wayland: its paths come from XWayland a few milliseconds after the drag
    // reaches the edge, and the pointer often crosses first. Wait for them a little, or the file stays behind.
    if (EdgeCatcher::recentPaths(1500).isEmpty() && EdgeCatcher::dragArriving(300) && crossWaits_ < 8) {
        ++crossWaits_;
        QTimer::singleShot(25, this, [this, x, y, side] { activated(x, y, side); });
        return;
    }
    crossWaits_ = 0;
    const QRect desktop = capture_->desktop();
    Neighbor neighbor;
    bool known = false;
    {
        std::lock_guard<std::mutex> guard(lock_);
        const auto found = neighbors_.find(target_);
        known = found != neighbors_.end();
        if (known) neighbor = found->second;
    }
    // No computer on that side, one whose page turned the pointer off, or input from the other one is being applied: give it back.
    if (!enabled_ || !known || receiving_ || desktop.isEmpty() || !session_->allows(DevicePermissions::Kind::Pointer, target_)) {
        capture_->release(side < 0 ? desktop.left() + 2 : desktop.right() - 2, y);
        return;
    }
    const int localX = side < 0 ? 0 : desktop.width() - 1;
    const int localY = std::clamp(static_cast<int>(y) - desktop.top(), 0, desktop.height() - 1);
    int kind = 0, remote = 0, nextX = 0, nextY = 0;
    nexus_pointer_step(0, localX, localY, side, 0, desktop.width(), desktop.height(), neighbor.width, neighbor.height, exitedLeft_ ? 1 : 0, &kind, &remote, &nextX, &nextY);
    if (kind != 1) {
        capture_->release(side < 0 ? desktop.left() + 2 : desktop.right() - 2, y);
        return;
    }
    exitedLeft_ = side < 0;
    spotX_ = nextX;
    spotY_ = nextY;
    carryX_ = 0;
    carryY_ = 0;
    away_ = true;
    lastTargetHeard_ = now();
    // A file dragged from Files just passed the edge: carry it across with the button held.
    const QStringList dragged = EdgeCatcher::recentPaths(1500);
    const bool dragging = !dragged.isEmpty();
    send(Enter, spotX_, spotY_, 0, dragging, 0);
    if (dragging) {
        sentButtons_.insert(0);
        NexusUuid peer{};
        NexusUuid drag{};
        parseUuid(target_.toStdString(), peer.bytes);
        const QByteArray dragId = QUuid::createUuid().toRfc4122();
        std::copy(dragId.begin(), dragId.end(), drag.bytes);
        std::vector<std::string> paths;
        for (const auto& path : dragged) paths.push_back(path.toStdString());
        std::thread([core = session_->sharedCore(), peer, drag, paths] {
            std::vector<const char*> raw;
            for (const auto& path : paths) raw.push_back(path.c_str());
            NexusResult result = nexus_send_drag(core->raw(), &peer, &drag, raw.data(), raw.size());
            nexus_string_free(result.message);
        }).detach();
        // The drag that crossed is still running here, held by the real button that is now
        // captured. Escape ends it without a drop, so nothing moves on this computer.
        QTimer::singleShot(60, this, [this] {
            inject_->key(1, true);
            inject_->key(1, false);
        });
    }
    emit changed();
}

void PointerEngine::motion(double dx, double dy) {
    if (!away_) {
        return;
    }
    carryX_ += dx;
    carryY_ += dy;
    const int stepX = static_cast<int>(std::trunc(carryX_));
    const int stepY = static_cast<int>(std::trunc(carryY_));
    if (stepX == 0 && stepY == 0) {
        return;
    }
    carryX_ -= stepX;
    carryY_ -= stepY;
    const QRect desktop = capture_->desktop();
    Neighbor neighbor;
    {
        std::lock_guard<std::mutex> guard(lock_);
        const auto found = neighbors_.find(target_);
        if (found == neighbors_.end()) return;
        neighbor = found->second;
    }
    int kind = 0, remote = 0, nextX = 0, nextY = 0;
    if (nexus_pointer_step(1, spotX_, spotY_, stepX, stepY, desktop.width(), desktop.height(), neighbor.width, neighbor.height, exitedLeft_ ? 1 : 0, &kind, &remote, &nextX, &nextY) != 0) {
        return;
    }
    if (kind == 3) {
        comeHome(nextX, nextY);
        return;
    }
    spotX_ = nextX;
    spotY_ = nextY;
    send(Move, spotX_, spotY_, 0, false, 0);
}

void PointerEngine::releaseRemote() {
    for (int button : std::set<int>(sentButtons_)) {
        send(Button, spotX_, spotY_, button, false, 0);
        send(Button, spotX_, spotY_, button, false, 0);
    }
    sentButtons_.clear();
    for (const auto& key : reader_.releaseAll()) {
        send(Key, key.mac, 0, 0, false, 0);
    }
}

void PointerEngine::comeHome(int x, int y) {
    if (!away_) {
        return;
    }
    releaseRemote();
    send(Leave, 0, 0, 0, false, 0);
    away_ = false;
    const QRect desktop = capture_->desktop();
    capture_->release(desktop.left() + x, desktop.top() + y);
    emit changed();
}

void PointerEngine::stopReceiving() {
    if (!receiving_) {
        return;
    }
    if (const auto peer = plan_.peer()) {
        act(plan_.left(*peer));
    }
    receiving_ = false;
    for (int button : injectedButtons_) {
        inject_->button(button, false);
    }
    injectedButtons_.clear();
    injector_.releaseAll();
}

void PointerEngine::act(const std::optional<DropPlan::Action>& action) {
    if (!action) {
        return;
    }
    switch (action->kind) {
    case DropPlan::Kind::Start:
        // GNOME on Wayland takes no drag that another computer's pointer starts through
        // Xwayland (the drop is accepted, the file is never read), so files dragged over
        // from another computer are kept and shown when the button comes up.
        held_ = action->paths;
        break;
    case DropPlan::Kind::Drop:
        keepDropped(held_);
        held_.clear();
        break;
    case DropPlan::Kind::Cancel:
        // The pointer went back with the files: nothing lands here.
        for (const auto& path : held_) QFile::remove(QString::fromStdString(path));
        held_.clear();
        break;
    case DropPlan::Kind::Save:
        keepDropped(action->paths);
        break;
    }
}

void PointerEngine::keepDropped(const std::vector<std::string>& paths) {
    // The button came up before the files arrived: keep them in the save folder.
    const QString folder = session_->saveDir();
    QStringList shown;
    for (const auto& path : paths) {
        const QFileInfo source(QString::fromStdString(path));
        QString target = folder + "/" + source.fileName();
        for (int copy = 2; QFileInfo::exists(target); ++copy) {
            target = folder + "/" + source.completeBaseName() + QString(" (%1)").arg(copy) + (source.suffix().isEmpty() ? QString() : "." + source.suffix());
        }
        if (QDir().rename(source.absoluteFilePath(), target) || QFile::copy(source.absoluteFilePath(), target)) {
            shown << QUrl::fromLocalFile(target).toString();
        }
    }
    if (shown.isEmpty()) {
        return;
    }
    // Open Files on what arrived, the way Show in folder does.
    QDBusMessage show = QDBusMessage::createMethodCall("org.freedesktop.FileManager1", "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1", "ShowItems");
    show << shown << QString();
    QDBusConnection::sessionBus().call(show, QDBus::NoBlock);
    session_->setStatus(shown.size() == 1 ? L::f("A dragged file was saved to %@.", folder) : L::f("%lld dragged files were saved to %@.", static_cast<int>(shown.size()), folder));
}

void PointerEngine::handle(int kind, const QString& from, int x, int y, int button, bool down, int scroll) {
    // The pointer of a computer whose page turned the pointer off does not come in.
    if (!enabled_ || !session_->allows(DevicePermissions::Kind::Pointer, from)) {
        return;
    }
    if (away_ && kind == Enter && from == target_) {
        // The other computer moved its own pointer over here while ours was visiting it:
        // it has the pointer now. Take ours back without telling it to leave.
        sentButtons_.clear();
        reader_.releaseAll();
        away_ = false;
        const QRect desktop = capture_->desktop();
        capture_->release(exitedLeft_ ? desktop.left() + 2 : desktop.right() - 2, desktop.top() + desktop.height() / 2);
        emit changed();
    }
    if (away_) {
        return;
    }
    {
        std::lock_guard<std::mutex> guard(lock_);
        if (neighbors_.count(from)) neighbors_[from].heard = now();
    }
    lastRemote_ = now();
    switch (kind) {
    case Enter:
    case Move:
        receiving_ = true;
        lastX_ = x;
        lastY_ = y;
        inject_->moveTo(x, y);
        if (kind == Enter && down && button == 0) {
            act(plan_.held(from.toStdString(), now()));
        }
        break;
    case Button: {
        receiving_ = true;
        if (button == 0 && plan_.peer() == from.toStdString()) {
            // The button of a drag in progress: letting go keeps the files here.
            if (!down) act(plan_.released(from.toStdString()));
            break;
        }
        const int code = button == 1 ? 0x111 : 0x110;
        // A button up comes twice; press and let go only when the state changes.
        if (down == (injectedButtons_.count(code) != 0)) break;
        inject_->moveTo(x, y);
        inject_->button(code, down);
        if (down) injectedButtons_.insert(code); else injectedButtons_.erase(code);
        break;
    }
    case Scroll:
        receiving_ = true;
        if (scroll != 0 && scroll % 120 == 0) {
            inject_->scrollSteps(-scroll / 120);
        } else if (scroll != 0) {
            inject_->scroll(0, -scroll);
        }
        break;
    case Key:
        receiving_ = true;
        injector_.key(static_cast<std::uint16_t>(x), down, static_cast<std::uint8_t>(button));
        break;
    case Leave:
        act(plan_.left(from.toStdString()));
        stopReceiving();
        break;
    default:
        break;
    }
}

}
