#include "DesktopHost.hpp"

#include "DesktopPortal.hpp"
#include "MacKeys.hpp"
#include "Mdns.hpp"
#include "Session.hpp"
#include "Uuid.hpp"

#include <QCryptographicHash>
#include <QDateTime>
#include <QFile>
#include <QMetaObject>
#include <QRandomGenerator>
#include <QTextStream>

#include <arpa/inet.h>
#include <chrono>
#include <cstdio>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

namespace nexus {
namespace {

std::int64_t nowMs() {
    return QDateTime::currentMSecsSinceEpoch();
}

std::int64_t nowNs() {
    return std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

QString addressText(const sockaddr_in& address) {
    char text[INET_ADDRSTRLEN] = {};
    inet_ntop(AF_INET, &address.sin_addr, text, sizeof text);
    return QString::fromLatin1(text);
}

bool sameAddress(const sockaddr_in& left, const sockaddr_in& right) {
    return left.sin_addr.s_addr == right.sin_addr.s_addr && left.sin_port == right.sin_port;
}

// At most 64 packets per window of 64 × 1200 × 8 bits at 500 Mbit/s, as Windows paces.
class Pacer {
public:
    std::int64_t next(std::int64_t now) {
        constexpr std::int64_t window = 64LL * 1200 * 8 * 1'000'000'000LL / 500'000'000LL;
        if (now >= end_) {
            end_ = now + window;
            sent_ = 0;
        }
        std::int64_t wait = 0;
        if (sent_ >= 64) {
            wait = end_ - now;
            end_ += window;
            sent_ = 0;
        }
        ++sent_;
        return wait;
    }

private:
    std::int64_t end_ = 0;
    int sent_ = 0;
};

}

DesktopHost::DesktopHost(Session* session, Mdns* mdns, const QString& dataDir, QObject* parent)
    : QObject(parent), session_(session), mdns_(mdns), allowFile_(dataDir + "/desktop-allow.txt") {
    portal_ = new DesktopPortal(dataDir + "/desktop-portal-token.txt", this);
    connect(portal_, &DesktopPortal::closed, this, [this] {
        if (sharing_) {
            stopSharing();
            setStatus("Screen sharing ended.");
        }
    });
    stream_.onFrame = [this](const std::uint8_t* pixels, int width, int height, int stride, int format) {
        std::lock_guard<std::mutex> guard(lock_);
        if (!viewer_) {
            return;
        }
        latest_.width = width;
        latest_.height = height;
        latest_.stride = stride;
        latest_.pixelFormat = format;
        latest_.pixels.assign(pixels, pixels + static_cast<std::size_t>(stride) * height);
        fresh_ = true;
        wake_.notify_one();
    };
}

DesktopHost::~DesktopHost() {
    stopSharing();
}

QString DesktopHost::encoder() const {
    std::lock_guard<std::mutex> guard(lock_);
    return QString::fromStdString(encoderName_);
}

void DesktopHost::setStatus(const QString& text) {
    status_ = text;
    emit changed();
}

void DesktopHost::share(int fps) {
    if (sharing_) {
        if (fps != fps_) {
            fps_ = fps;
            openStream();
        }
        return;
    }
    fps_ = fps;
    setStatus("Waiting for GNOME to share the screen.");
    portal_->start(true, [this](bool ok, const QString& error) {
        if (!ok) {
            setStatus(error);
            return;
        }
        socket_ = ::socket(AF_INET, SOCK_DGRAM, 0);
        const int on = 1;
        setsockopt(socket_, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
        const int buffer = 4 * 1024 * 1024;
        setsockopt(socket_, SOL_SOCKET, SO_SNDBUF, &buffer, sizeof buffer);
        sockaddr_in local{};
        local.sin_family = AF_INET;
        local.sin_port = htons(kPort);
        local.sin_addr.s_addr = htonl(INADDR_ANY);
        if (::bind(socket_, reinterpret_cast<sockaddr*>(&local), sizeof local) < 0) {
            ::close(socket_);
            socket_ = -1;
            setStatus("Another program uses port 47623.");
            portal_->stop();
            return;
        }
        sharing_ = true;
        running_.store(true);
        receiver_ = std::thread([this] { receiveLoop(); });
        encoder_ = std::thread([this] { encodeLoop(); });
        openStream();
        mdns_->publish("_nexusrd._udp", session_->deviceName(), kPort, {{"id", session_->localId()}, {"name", session_->deviceName()}});
        setStatus("Sharing this screen.");
    }, monitor_);
}

void DesktopHost::openStream() {
    stream_.close();
    const int fd = portal_->pipeWireFd();
    if (fd < 0 || !stream_.open(fd, portal_->node(), fps_)) {
        setStatus("The screen stream could not open.");
        return;
    }
    std::lock_guard<std::mutex> guard(lock_);
    keyframeWanted_ = true;
}

void DesktopHost::stopSharing() {
    if (!sharing_) {
        return;
    }
    {
        std::lock_guard<std::mutex> guard(lock_);
        if (viewer_) {
            sendReject(viewer_->address, viewer_->session);
        }
        viewer_.reset();
        pending_.reset();
    }
    running_.store(false);
    wake_.notify_all();
    if (receiver_.joinable()) receiver_.join();
    if (encoder_.joinable()) encoder_.join();
    stream_.close();
    if (socket_ >= 0) {
        ::close(socket_);
        socket_ = -1;
    }
    mdns_->unpublish("_nexusrd._udp");
    portal_->stop();
    for (int code : held_) {
        portal_->key(code, false);
    }
    held_.clear();
    sharing_ = false;
    setStatus("");
}

void DesktopHost::setMonitor(const QString& connector) {
    if (connector == monitor_) {
        return;
    }
    monitor_ = connector;
    if (!sharing_) {
        return;
    }
    // A new monitor is a new screen cast; the viewer stays connected and gets a keyframe.
    stream_.close();
    portal_->stop();
    portal_->start(true, [this](bool ok, const QString& error) {
        if (!ok) {
            setStatus(error);
            return;
        }
        openStream();
        setStatus("Sharing this screen.");
    }, monitor_);
}

void DesktopHost::send(const DesktopPacket& packet, const sockaddr_in& to, const std::optional<DesktopKey>& key) {
    const Bytes bytes = protect(packet, key).encode();
    ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<const sockaddr*>(&to), sizeof to);
}

void DesktopHost::sendReject(const sockaddr_in& to, std::uint32_t session) {
    DesktopPacket packet;
    packet.kind = DesktopKind::Reject;
    packet.session = session;
    send(packet, to, std::nullopt);
}

void DesktopHost::receiveLoop() {
    std::vector<std::uint8_t> buffer(65536);
    while (running_.load()) {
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
        auto packet = DesktopPacket::decode(buffer.data(), static_cast<std::size_t>(size));
        if (!packet) {
            continue;
        }
        if (packet->kind == DesktopKind::Hello) {
            QMetaObject::invokeMethod(this, [this, hello = *packet, from] { this->hello(hello, from); }, Qt::QueuedConnection);
            continue;
        }
        std::optional<DesktopKey> key;
        {
            std::lock_guard<std::mutex> guard(lock_);
            if (!viewer_ || !sameAddress(viewer_->address, from)) {
                continue;
            }
            key = viewer_->key;
        }
        auto open = reveal(*packet, key);
        if (!open) {
            continue;
        }
        if (open->kind == DesktopKind::RequestKeyframe) {
            std::lock_guard<std::mutex> guard(lock_);
            keyframeWanted_ = true;
            wake_.notify_one();
            continue;
        }
        QMetaObject::invokeMethod(this, [this, event = *open] { input(event); }, Qt::QueuedConnection);
    }
}

void DesktopHost::hello(const DesktopPacket& packet, sockaddr_in from) {
    if (packet.payload.size() < 36 + 65 || !sharing_) {
        return;
    }
    const QString id = QString::fromLatin1(reinterpret_cast<const char*>(packet.payload.data()), 36).toLower();
    const Bytes publicKey(packet.payload.begin() + 36, packet.payload.begin() + 36 + 65);
    // Only a trusted computer whose key matches the one it paired with gets a session key.
    const TrustedRecord* record = session_->trustedRecord(id);
    const QByteArray hash = QCryptographicHash::hash(QByteArray(reinterpret_cast<const char*>(publicKey.data()), 65), QCryptographicHash::Sha256).toHex();
    std::optional<DesktopKey> key;
    if (record != nullptr && record->trust == 1 && QString::fromStdString(record->fingerprint).compare(QString::fromLatin1(hash), Qt::CaseInsensitive) == 0 && session_->core() != nullptr) {
        DesktopKey derived{};
        if (session_->core()->check(nexus_agree(session_->core()->raw(), publicKey.data(), publicKey.size(), derived.data()))) {
            key = derived;
        }
    }
    std::lock_guard<std::mutex> guard(lock_);
    const std::uint32_t current = viewer_ ? viewer_->session : 0;
    if (!key) {
        sendReject(from, current);
        return;
    }
    if (viewer_ && sameAddress(viewer_->address, from)) {
        // A repeated Hello from the viewer already accepted: answer again, as the Mac host does.
        DesktopPacket accept;
        accept.kind = DesktopKind::Accept;
        accept.session = viewer_->session;
        std::array<std::uint8_t, 65> own{};
        nexus_device_public_key(session_->core()->raw(), own.data());
        accept.payload.assign(own.begin(), own.end());
        send(accept, from, std::nullopt);
        return;
    }
    // A trusted computer is let in without asking, as on Mac and Windows. Only one viewer at a time.
    if (viewer_ && viewer_->id != id) {
        sendReject(from, current);
        return;
    }
    Viewer next;
    next.address = from;
    next.key = *key;
    next.id = id;
    next.session = QRandomGenerator::global()->bounded(1u, 0x7fffffffu);
    pending_ = next;
    pendingName_ = record != nullptr ? QString::fromStdString(record->name) : QString("A computer");
    QMetaObject::invokeMethod(this, &DesktopHost::allow, Qt::QueuedConnection);
}

void DesktopHost::allow() {
    std::lock_guard<std::mutex> guard(lock_);
    if (!pending_ || session_->core() == nullptr) {
        return;
    }
    if (viewer_) {
        sendReject(viewer_->address, viewer_->session);
    }
    viewer_ = pending_;
    pending_.reset();
    remember(viewer_->id, addressText(viewer_->address));
    DesktopPacket accept;
    accept.kind = DesktopKind::Accept;
    accept.session = viewer_->session;
    std::array<std::uint8_t, 65> own{};
    nexus_device_public_key(session_->core()->raw(), own.data());
    accept.payload.assign(own.begin(), own.end());
    send(accept, viewer_->address, std::nullopt);
    keyframeWanted_ = true;
    lastMouse_ = 0;
    seen_.clear();
    status_ = pendingName_ + " is viewing this screen.";
    QMetaObject::invokeMethod(this, [this] { emit changed(); }, Qt::QueuedConnection);
}

void DesktopHost::reject() {
    std::lock_guard<std::mutex> guard(lock_);
    if (pending_) {
        sendReject(pending_->address, 0);
        pending_.reset();
    }
}

void DesktopHost::encodeLoop() {
    HevcEncoder encoder;
    Pacer pacer;
    ScreenFrame frame;
    bool haveFrame = false;
    while (running_.load()) {
        bool keyframe = false;
        std::optional<Viewer> viewer;
        {
            std::unique_lock<std::mutex> guard(lock_);
            wake_.wait_for(guard, std::chrono::milliseconds(500), [this] { return !running_.load() || fresh_ || (keyframeWanted_ && viewer_); });
            if (!running_.load()) {
                break;
            }
            viewer = viewer_;
            if (!viewer) {
                fresh_ = false;
                haveFrame = false;
                continue;
            }
            if (fresh_) {
                std::swap(frame, latest_);
                fresh_ = false;
                haveFrame = true;
            }
            // A keyframe at most once a second, unless it is the first one.
            if (keyframeWanted_ && (nowMs() - lastKeyframeMs_ >= 1000 || !encoder.isOpen())) {
                keyframe = true;
                keyframeWanted_ = false;
            } else if (!haveFrame || frame.pixels.empty()) {
                continue;
            }
        }
        if (!haveFrame) {
            continue;
        }
        int width = 0;
        int height = 0;
        encodedSize(frame.width, frame.height, width, height);
        if (!encoder.isOpen() || encoder.width() != width || encoder.height() != height) {
            if (!encoder.open(width, height, fps_)) {
                QMetaObject::invokeMethod(this, [this] { setStatus("No HEVC encoder could start."); }, Qt::QueuedConnection);
                std::this_thread::sleep_for(std::chrono::seconds(1));
                continue;
            }
            std::lock_guard<std::mutex> guard(lock_);
            encoderName_ = encoder.name();
            keyframe = true;
        }
        if (keyframe) {
            lastKeyframeMs_ = nowMs();
        }
        const auto units = encoder.encode(frame.pixels.data(), frame.width, frame.height, frame.stride, frame.pixelFormat, keyframe);
        for (const auto& unit : units) {
            const bool isKey = hevcHasKeyframe(unit);
            const auto timestamp = static_cast<std::uint32_t>(nowMs());
            const auto packets = DesktopPacket::protectedVideo(viewer->session, frameId_++, timestamp, static_cast<std::uint16_t>(width), static_cast<std::uint16_t>(height), isKey, unit);
            for (const auto& packet : packets) {
                const std::int64_t wait = pacer.next(nowNs());
                if (wait > 0) {
                    const std::int64_t until = nowNs() + wait;
                    while (nowNs() < until) {
                        std::this_thread::yield();
                    }
                }
                send(packet, viewer->address, viewer->key);
            }
        }
        frameWidth_ = width;
        frameHeight_ = height;
    }
}

void DesktopHost::input(DesktopPacket packet) {
    if (packet.kind == DesktopKind::MouseMove) {
        if (!FrameAssembler::newer(packet.frameId, lastMouse_) && lastMouse_ != 0) {
            return;
        }
        lastMouse_ = packet.frameId;
    } else {
        if (seen_.count(packet.frameId) != 0) {
            return;
        }
        seen_.insert(packet.frameId);
        if (seen_.size() > 128) {
            seen_.erase(seen_.begin());
        }
    }
    const QRect area = portal_->streamRect();
    const double frameWidth = std::max(1, frameWidth_);
    const double frameHeight = std::max(1, frameHeight_);
    const double areaWidth = area.width() > 0 ? area.width() : frameWidth;
    const double areaHeight = area.height() > 0 ? area.height() : frameHeight;
    switch (packet.kind) {
    case DesktopKind::MouseMove:
        portal_->moveTo(packet.width / frameWidth * areaWidth, packet.height / frameHeight * areaHeight);
        break;
    case DesktopKind::MouseButton:
        if (packet.payload.size() >= 2) {
            portal_->moveTo(packet.width / frameWidth * areaWidth, packet.height / frameHeight * areaHeight);
            portal_->button(packet.payload[0] == 1 ? 0x111 : 0x110, packet.payload[1] != 0);
        }
        break;
    case DesktopKind::Scroll:
        if (packet.payload.size() >= 2) {
            const auto delta = static_cast<std::int16_t>((packet.payload[0] << 8) | packet.payload[1]);
            if (delta != 0 && delta % 120 == 0) {
                portal_->scrollSteps(-delta / 120);
            } else {
                portal_->scroll(0, -delta);
            }
        }
        break;
    case DesktopKind::Key:
        if (packet.payload.size() >= 3) {
            const auto mac = static_cast<std::uint16_t>((packet.payload[0] << 8) | packet.payload[1]);
            const bool down = packet.payload[2] != 0;
            const std::uint8_t modifiers = packet.payload.size() >= 4 ? packet.payload[3] : 0;
            key(mac, down, modifiers);
        }
        break;
    default:
        break;
    }
}

void DesktopHost::syncModifiers(std::uint8_t modifiers) {
    const std::pair<std::uint8_t, int> pairs[] = {{mackeys::kShift, 42}, {mackeys::kControl, 29}, {mackeys::kOption, 56}, {mackeys::kCommand, 125}};
    for (const auto& [bit, code] : pairs) {
        const bool want = (modifiers & bit) != 0;
        const bool have = held_.count(code) != 0;
        if (want && !have) {
            portal_->key(code, true);
            held_.insert(code);
        } else if (!want && have) {
            portal_->key(code, false);
            held_.erase(code);
        }
    }
}

void DesktopHost::key(std::uint16_t mac, bool down, std::uint8_t modifiers) {
    // The wire carries Mac codes; Linux swaps Command and Control the way Windows does.
    if (mac == mackeys::kLanguage) {
        if (down) {
            syncModifiers(0);
            portal_->key(125, true);
            portal_->key(57, true);
            portal_->key(57, false);
            portal_->key(125, false);
        }
        return;
    }
    const std::uint16_t swapped = mackeys::swapCommandAndControl(mac);
    const std::uint8_t mask = mackeys::swapModifiers(modifiers);
    const auto evdev = mackeys::toEvdev(swapped);
    if (!evdev) {
        return;
    }
    if (mackeys::isModifier(*evdev)) {
        portal_->key(*evdev, down);
        if (down) held_.insert(*evdev); else held_.erase(*evdev);
        return;
    }
    if (down) {
        syncModifiers(mask);
    }
    portal_->key(*evdev, down);
}

bool DesktopHost::known(const QString& id, const QString& address) const {
    QFile file(allowFile_);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        return false;
    }
    while (!file.atEnd()) {
        const QString line = QString::fromUtf8(file.readLine()).trimmed();
        if (line.compare("id " + id, Qt::CaseInsensitive) == 0 || line == "ip " + address) {
            return true;
        }
    }
    return false;
}

void DesktopHost::remember(const QString& id, const QString& address) {
    if (known(id, address)) {
        return;
    }
    QFile file(allowFile_);
    if (file.open(QIODevice::Append | QIODevice::Text)) {
        QTextStream out(&file);
        out << "id " << id << "\n" << "ip " << address << "\n";
    }
}

}
