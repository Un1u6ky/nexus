#include "DesktopHost.hpp"

#include "DesktopPortal.hpp"
#include "L.hpp"
#include "MacKeys.hpp"
#include "Mdns.hpp"
#include "Session.hpp"
#include "Uuid.hpp"

extern "C" {
#include <libavutil/frame.h>
#include <libavutil/pixfmt.h>
}

#include <QCryptographicHash>
#include <algorithm>
#include <QDateTime>
#include <QFile>
#include <QMetaObject>
#include <QRandomGenerator>
#include <QTextStream>
#include <QTimer>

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

DesktopHost* DesktopHost::active_ = nullptr;

void DesktopHost::announce(const QString& mode) {
    if (!mdns_) {
        return;
    }
    announcedId_ = session_->presenceId();
    announcedMode_ = mode;
    announced_ = true;
    std::map<QString, QString> txt = {{"id", announcedId_}, {"name", session_->deviceName()}};
    if (!mode.isEmpty()) {
        txt["mode"] = mode;
    }
    mdns_->publish("_nexusrd._udp", session_->deviceName(), kPort, txt);
}

DesktopHost::DesktopHost(Session* session, Mdns* mdns, const QString& dataDir, QObject* parent, bool display)
    : QObject(parent), session_(session), mdns_(mdns), allowFile_(dataDir + "/desktop-allow.txt"), display_(display) {
    // The core draws a new id every 15 minutes and on another network. The service follows it.
    auto* rotation = new QTimer(this);
    connect(rotation, &QTimer::timeout, this, [this] {
        if (announced_ && sharing_ && session_->presenceId() != announcedId_) {
            announce(announcedMode_);
        }
    });
    rotation->start(30000);
    // Removing or blocking the viewer ends its screen at once: the core gives it no key from then on.
    connect(session_, &Session::changed, this, &DesktopHost::keepTrusted);
    portal_ = new DesktopPortal(dataDir + "/desktop-portal-token.txt", this);
    connect(portal_, &DesktopPortal::closed, this, [this] {
        if (sharing_ && display_) {
            viewerLeft();
        } else if (sharing_) {
            stopSharing();
            setStatus("Screen sharing ended.");
        }
    });
    stream_.onFrame = [this](const std::uint8_t* pixels, int width, int height, int stride, int format) {
        picture(pixels, width, height, stride, format);
    };
    stream_.onDmabuf = [this](const DmabufPicture& picture) { return cardPicture(picture); };
    stream_.onCursor = [this](int x, int y, bool visible) {
        {
            std::lock_guard<std::mutex> guard(lock_);
            cursorX_ = x;
            cursorY_ = y;
            cursorVisible_ = visible;
            cursorKnown_ = true;
        }
        sendCursor();
    };
    stream_.onCursorShape = [this](int width, int height, int hotX, int hotY, std::vector<std::uint8_t> pixels) {
        std::lock_guard<std::mutex> guard(lock_);
        cursorPixels_ = std::move(pixels);
        cursorWidth_ = width;
        cursorHeight_ = height;
        cursorHotX_ = hotX;
        cursorHotY_ = hotY;
        ++cursorShape_;
        cursorShapeSession_ = 0;
    };
}

void DesktopHost::picture(const std::uint8_t* pixels, int width, int height, int stride, int format) {
    std::lock_guard<std::mutex> guard(lock_);
    if (!viewer_) {
        return;
    }
    if (trace_) {
        const std::int64_t now = nowNs();
        if (lastCaptureNs_ != 0) {
            maxCaptureGapNs_ = std::max(maxCaptureGapNs_, now - lastCaptureNs_);
        }
        lastCaptureNs_ = now;
        ++captured_;
    }
    streamWidth_ = width;
    streamHeight_ = height;
    latest_.width = width;
    latest_.height = height;
    latest_.stride = stride;
    latest_.pixelFormat = format;
    latest_.pixels.assign(pixels, pixels + static_cast<std::size_t>(stride) * height);
    av_frame_free(&latestCard_);
    fresh_ = true;
    wake_.notify_one();
}

bool DesktopHost::cardPicture(const DmabufPicture& source) {
    {
        std::lock_guard<std::mutex> guard(lock_);
        if (!viewer_) {
            return true;
        }
    }
    GpuFrames* gpu = stream_.gpu();
    if (gpu == nullptr) {
        return false;
    }
    if (cardEncode_.load() && gpu->cudaReady()) {
        // NV12 at the size the viewer gets, made by a shader and handed to NVENC on the card.
        int width = 0;
        int height = 0;
        encodedSize(source.width, source.height, width, height);
        if (AVFrame* frame = gpu->toCuda(source, width, height)) {
            std::lock_guard<std::mutex> guard(lock_);
            if (trace_) {
                const std::int64_t now = nowNs();
                if (lastCaptureNs_ != 0) {
                    maxCaptureGapNs_ = std::max(maxCaptureGapNs_, now - lastCaptureNs_);
                }
                lastCaptureNs_ = now;
                ++captured_;
            }
            streamWidth_ = source.width;
            streamHeight_ = source.height;
            av_frame_free(&latestCard_);
            latestCard_ = frame;
            fresh_ = true;
            wake_.notify_one();
            return true;
        }
        cardEncode_.store(false);
    }
    // No CUDA (AMD, Intel) or NVENC said no: the picture is read back, still much faster than
    // GNOME's own shared-memory path.
    if (!gpu->toMemory(source, readback_)) {
        return false;
    }
    picture(readback_.data(), source.width, source.height, source.width * 4, AV_PIX_FMT_BGR0);
    return true;
}

void DesktopHost::sendCursor() {
    std::vector<DesktopPacket> packets;
    std::optional<Viewer> viewer;
    {
        std::lock_guard<std::mutex> guard(lock_);
        if (!viewer_ || !cursorKnown_ || streamWidth_ <= 0 || streamHeight_ <= 0) {
            return;
        }
        viewer = viewer_;
        const std::int64_t now = nowMs();
        if (!cursorPixels_.empty() && (cursorShapeSession_ != viewer->session || now - cursorShapeSentMs_ >= 2000)) {
            cursorShapeSession_ = viewer->session;
            cursorShapeSentMs_ = now;
            const std::size_t step = DesktopPacket::kMaxPayload;
            const std::size_t count = (cursorPixels_.size() + step - 1) / step;
            for (std::size_t index = 0; index < count; ++index) {
                DesktopPacket shape;
                shape.kind = DesktopKind::Cursor;
                shape.flags = DesktopPacket::kCursorShape;
                shape.session = viewer->session;
                shape.frameId = cursorShape_;
                shape.fragmentIndex = static_cast<std::uint16_t>(index);
                shape.fragmentCount = static_cast<std::uint16_t>(count);
                // The hot spot, as two 16-bit numbers.
                shape.timestamp = static_cast<std::uint32_t>(static_cast<std::uint16_t>(cursorHotX_)) << 16 | static_cast<std::uint16_t>(cursorHotY_);
                shape.width = static_cast<std::uint16_t>(cursorWidth_);
                shape.height = static_cast<std::uint16_t>(cursorHeight_);
                shape.payload.assign(cursorPixels_.begin() + static_cast<std::ptrdiff_t>(index * step), cursorPixels_.begin() + static_cast<std::ptrdiff_t>(std::min(cursorPixels_.size(), (index + 1) * step)));
                packets.push_back(std::move(shape));
            }
        }
        // The place is counted in the pixels of the picture the viewer gets.
        int width = 0;
        int height = 0;
        encodedSize(streamWidth_, streamHeight_, width, height);
        const std::int32_t x = static_cast<std::int32_t>(static_cast<std::int64_t>(cursorX_) * width / streamWidth_);
        const std::int32_t y = static_cast<std::int32_t>(static_cast<std::int64_t>(cursorY_) * height / streamHeight_);
        DesktopPacket place;
        place.kind = DesktopKind::Cursor;
        place.flags = static_cast<std::uint16_t>(DesktopPacket::kCursorPosition | (cursorVisible_ ? DesktopPacket::kCursorVisible : 0));
        place.session = viewer->session;
        for (const std::int32_t value : {x, y}) {
            for (int shift = 24; shift >= 0; shift -= 8) {
                place.payload.push_back(static_cast<std::uint8_t>(static_cast<std::uint32_t>(value) >> shift));
            }
        }
        packets.push_back(std::move(place));
    }
    for (const auto& packet : packets) {
        send(packet, viewer->address, viewer->key);
    }
}

DesktopHost::~DesktopHost() {
    stopSharing();
}

bool DesktopHost::canAddDisplay() const {
    return portal_->virtualAvailable();
}

QString DesktopHost::encoder() const {
    std::lock_guard<std::mutex> guard(lock_);
    return QString::fromStdString(encoderName_);
}

void DesktopHost::setStatus(const QString& text) {
    // Kept in the window's language: the pages show it as it is.
    status_ = L::t(text);
    emit changed();
}

void DesktopHost::share(int fps) {
    if (sharing_) {
        if (fps != fps_.load()) {
            fps_.store(fps);
            stream_.setRate(fps);
        }
        return;
    }
    fps_ = fps;
    if (active_ != nullptr && active_ != this) {
        active_->stopSharing();
    }
    active_ = this;
    const auto begin = [this](bool ok, const QString& error) {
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
        trace_ = qEnvironmentVariableIsSet("NEXUS_DESKTOP_SELFTEST");
        if (trace_) {
            selfTest();
            if (display_) {
                return;
            }
        }
        if (display_) {
            // The monitor is made when a viewer asks for one, in its size.
            announce("display");
            setStatus("Waiting for a computer to use as a display.");
            return;
        }
        openStream();
        announce({});
        setStatus("Sharing this screen.");
    };
    if (display_) {
        begin(true, {});
        return;
    }
    setStatus("Waiting for GNOME to share the screen.");
    portal_->start(true, begin, monitor_);
}

void DesktopHost::addDisplay(int width, int height) {
    adding_ = true;
    displayWidth_ = width;
    displayHeight_ = height;
    setStatus("Adding the display…");
    portal_->startVirtual([this](bool ok, const QString& error) {
        adding_ = false;
        if (!ok || !sharing_) {
            reject();
            if (sharing_) {
                setStatus(error.isEmpty() ? QString("The virtual display could not start.") : error);
            }
            return;
        }
        openStream();
        allow();
    });
}

void DesktopHost::selfTest() {
    Viewer fake;
    fake.address.sin_family = AF_INET;
    fake.address.sin_port = htons(9);
    inet_pton(AF_INET, "127.0.0.1", &fake.address.sin_addr);
    fake.id = "selftest";
    fake.session = 1;
    {
        std::lock_guard<std::mutex> guard(lock_);
        pending_ = fake;
        pendingName_ = "Self test";
    }
    if (display_) {
        const QStringList size = qEnvironmentVariable("NEXUS_DESKTOP_SELFTEST").split('x');
        addDisplay(size.value(0).toInt() > 0 ? size.value(0).toInt() : 1920, size.value(1).toInt() > 0 ? size.value(1).toInt() : 1080);
    } else {
        allow();
    }
}

void DesktopHost::viewerLeft() {
    {
        std::lock_guard<std::mutex> guard(lock_);
        viewer_.reset();
        pending_.reset();
        challenges_.clear();
    }
    for (int code : held_) {
        portal_->key(code, false);
    }
    held_.clear();
    if (display_) {
        // The virtual monitor goes with its viewer.
        stream_.close();
        portal_->stop();
        setStatus("Waiting for a computer to use as a display.");
    } else {
        setStatus("Sharing this screen.");
    }
}

void DesktopHost::openStream() {
    stream_.close();
    cardEncode_.store(true);
    const int fd = portal_->pipeWireFd();
    if (fd < 0 || !stream_.open(fd, portal_->node(), fps_.load(), display_ ? displayWidth_ : 0, display_ ? displayHeight_ : 0)) {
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
    {
        std::lock_guard<std::mutex> guard(lock_);
        av_frame_free(&latestCard_);
    }
    if (socket_ >= 0) {
        ::close(socket_);
        socket_ = -1;
    }
    if (mdns_) {
        mdns_->unpublish("_nexusrd._udp");
        announced_ = false;
    }
    portal_->stop();
    for (int code : held_) {
        portal_->key(code, false);
    }
    held_.clear();
    sharing_ = false;
    adding_ = false;
    if (active_ == this) {
        active_ = nullptr;
    }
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
        {
            // A viewer that sent nothing for 10 seconds, not even its keepalive, is gone.
            std::lock_guard<std::mutex> guard(lock_);
            if (viewer_ && viewer_->id != "selftest" && nowMs() - lastViewerMs_ > 10000) {
                sendReject(viewer_->address, viewer_->session);
                viewer_.reset();
                QMetaObject::invokeMethod(this, &DesktopHost::viewerLeft, Qt::QueuedConnection);
            }
        }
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
        if (packet->kind == DesktopKind::Answer) {
            QMetaObject::invokeMethod(this, [this, reply = *packet, from] { answer(reply, from); }, Qt::QueuedConnection);
            continue;
        }
        if (packet->kind == DesktopKind::Probe) {
            QMetaObject::invokeMethod(this, [this, probe = *packet, from] { answerProbe(probe, from); }, Qt::QueuedConnection);
            continue;
        }
        // Everything else comes from the viewer that holds the screen, for its own session.
        std::optional<DesktopKey> key;
        std::uint32_t session = 0;
        {
            std::lock_guard<std::mutex> guard(lock_);
            if (!viewer_ || !sameAddress(viewer_->address, from) || packet->session != viewer_->session) {
                continue;
            }
            key = viewer_->key;
            session = viewer_->session;
        }
        if (packet->kind == DesktopKind::Reject) {
            // The viewer closed its window.
            QMetaObject::invokeMethod(this, &DesktopHost::viewerLeft, Qt::QueuedConnection);
            continue;
        }
        auto open = reveal(*packet, key);
        if (!open || clearKind(open->kind)) {
            continue;
        }
        {
            std::lock_guard<std::mutex> guard(lock_);
            lastViewerMs_ = nowMs();
        }
        if (open->kind == DesktopKind::Keepalive) {
            // Answered, so a viewer whose key went out of step hears silence and says hello again.
            DesktopPacket alive;
            alive.kind = DesktopKind::Keepalive;
            alive.session = session;
            send(alive, from, key);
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

std::optional<DesktopKey> DesktopHost::sessionKey(const QString& id, const Bytes& context) const {
    NexusUuid device{};
    DesktopKey derived{};
    Core* core = session_->core();
    if (core == nullptr || !parseUuid(id.toStdString(), device.bytes)
        || !core->check(nexus_udp_key(core->raw(), &device, context.data(), context.size(), derived.data()))) {
        return std::nullopt;
    }
    return derived;
}

void DesktopHost::answerProbe(const DesktopPacket& packet, sockaddr_in from) {
    if (packet.payload.size() < 36 || !sharing_) {
        return;
    }
    // The probe carries the viewer's rotating id and no key: the core knows whether it is a trusted computer.
    const QString seen = QString::fromLatin1(reinterpret_cast<const char*>(packet.payload.data()), 36);
    const QString id = session_->resolvePresence(seen).toLower();
    const std::string label = "NXRD-PROBE";
    if (!sessionKey(id, Bytes(label.begin(), label.end()))) {
        return;
    }
    const QString announced = session_->presenceId();
    DesktopPacket present;
    present.kind = DesktopKind::Present;
    present.payload = probeReply((announced.isEmpty() ? session_->localId() : announced).toLower().toStdString(), display_ ? "display" : "");
    send(present, from, std::nullopt);
}

void DesktopHost::hello(const DesktopPacket& packet, sockaddr_in from) {
    if (!sharing_) {
        return;
    }
    const auto read = readHello(packet.payload);
    if (!read) {
        return;
    }
    // An open hello names a rotating id and a nonce. The core says whether it is a trusted computer and gives the
    // key for this session; the host only answers with its own nonce. A recorded hello sent again changes nothing.
    const QString id = session_->resolvePresence(QString::fromStdString(read->first)).toLower();
    const Bytes hostNonce = handshakeNonce();
    const std::optional<DesktopKey> key = sessionKey(id, handshakeContext(read->second, hostNonce));
    const bool wantsDisplay = (packet.flags & DesktopPacket::kVirtualDisplay) != 0 && packet.width >= 640 && packet.height >= 480;
    // A host that offers a monitor answers only a Hello that asks for one.
    if (!key || (display_ && !wantsDisplay)) {
        sendReject(from, 0);
        return;
    }
    Challenge challenge;
    challenge.key = *key;
    challenge.id = id;
    challenge.session = QRandomGenerator::global()->bounded(1u, 0x7fffffffu);
    challenge.width = std::min<int>(packet.width, 3840) & ~1;
    challenge.height = std::min<int>(packet.height, 2160) & ~1;
    challenge.madeMs = nowMs();
    const std::string slot = addressText(from).toStdString() + ":" + std::to_string(ntohs(from.sin_port));
    {
        std::lock_guard<std::mutex> guard(lock_);
        for (auto it = challenges_.begin(); it != challenges_.end();) {
            it = challenge.madeMs - it->second.madeMs >= 10000 ? challenges_.erase(it) : std::next(it);
        }
        if (challenges_.size() >= 16 && challenges_.count(slot) == 0) {
            return;
        }
        challenges_[slot] = challenge;
    }
    DesktopPacket reply;
    reply.kind = DesktopKind::Challenge;
    reply.session = challenge.session;
    reply.payload = hostNonce;
    send(reply, from, std::nullopt);
}

void DesktopHost::answer(const DesktopPacket& packet, sockaddr_in from) {
    if (!sharing_) {
        return;
    }
    const std::string slot = addressText(from).toStdString() + ":" + std::to_string(ntohs(from.sin_port));
    std::unique_lock<std::mutex> guard(lock_);
    const auto found = challenges_.find(slot);
    if (found == challenges_.end() || found->second.session != packet.session || nowMs() - found->second.madeMs >= 10000) {
        return;
    }
    const Challenge challenge = found->second;
    if (!reveal(packet, challenge.key)) {
        return;
    }
    challenges_.erase(found);
    if (viewer_ && sameAddress(viewer_->address, from) && viewer_->id == challenge.id) {
        // The same viewer again, for example after its accept was lost: it moves to the new key.
        viewer_->key = challenge.key;
        viewer_->session = challenge.session;
        lastViewerMs_ = nowMs();
        keyframeWanted_ = true;
        lastMouse_ = 0;
        seen_.clear();
        DesktopPacket accept;
        accept.kind = DesktopKind::Accept;
        accept.session = challenge.session;
        send(accept, from, challenge.key);
        wake_.notify_one();
        return;
    }
    // A trusted computer is let in without asking, as on Mac and Windows. Only one viewer at a time.
    if (viewer_ && viewer_->id != challenge.id) {
        sendReject(from, challenge.session);
        return;
    }
    Viewer next;
    next.address = from;
    next.key = challenge.key;
    next.id = challenge.id;
    next.session = challenge.session;
    pending_ = next;
    const TrustedRecord* record = session_->trustedRecord(challenge.id);
    pendingName_ = record != nullptr ? QString::fromStdString(record->name) : QString("A computer");
    if (display_) {
        if (!adding_) {
            // The viewer's screen in pixels, even and at most 3840×2160. Accept goes out once the monitor is there.
            guard.unlock();
            addDisplay(challenge.width, challenge.height);
        }
        return;
    }
    guard.unlock();
    allow();
}

void DesktopHost::allow() {
    std::lock_guard<std::mutex> guard(lock_);
    if (!pending_ || session_->core() == nullptr) {
        return;
    }
    if (viewer_ && !sameAddress(viewer_->address, pending_->address)) {
        sendReject(viewer_->address, viewer_->session);
    }
    viewer_ = pending_;
    pending_.reset();
    if (viewer_->id != "selftest") {
        remember(viewer_->id);
    }
    DesktopPacket accept;
    accept.kind = DesktopKind::Accept;
    accept.session = viewer_->session;
    send(accept, viewer_->address, viewer_->key);
    lastViewerMs_ = nowMs();
    keyframeWanted_ = true;
    lastMouse_ = 0;
    seen_.clear();
    status_ = L::f(display_ ? "%@ is this PC's display." : "%@ is viewing this screen.", pendingName_);
    QMetaObject::invokeMethod(this, [this] { emit changed(); }, Qt::QueuedConnection);
}

void DesktopHost::keepTrusted() {
    // The core decides, not the window's list: a computer is still trusted while the core gives it a key.
    const std::string label = "NXRD-PROBE";
    const Bytes probe(label.begin(), label.end());
    std::optional<Viewer> gone;
    {
        std::lock_guard<std::mutex> guard(lock_);
        for (auto it = challenges_.begin(); it != challenges_.end();) {
            it = sessionKey(it->second.id, probe) ? std::next(it) : challenges_.erase(it);
        }
        if (!viewer_ || viewer_->id == "selftest" || sessionKey(viewer_->id, probe)) {
            return;
        }
        gone = viewer_;
    }
    sendReject(gone->address, gone->session);
    viewerLeft();
}

void DesktopHost::reject() {
    std::lock_guard<std::mutex> guard(lock_);
    if (pending_) {
        sendReject(pending_->address, 0);
        pending_.reset();
    }
}

void DesktopHost::encodeLoop() {
    int encodedRate = 0;
    HevcEncoder encoder;
    Pacer pacer;
    ScreenFrame frame;
    // A picture on the card (CUDA NV12) when the capture makes them; frame is used otherwise.
    AVFrame* card = nullptr;
    bool haveFrame = false;
    std::int64_t traceStartNs = nowNs();
    std::int64_t traceEncodeNs = 0;
    std::int64_t traceEncodeMaxNs = 0;
    std::size_t traceBytes = 0;
    int traceFrames = 0;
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
                av_frame_free(&card);
                av_frame_free(&latestCard_);
                continue;
            }
            if (fresh_) {
                av_frame_free(&card);
                if (latestCard_ != nullptr) {
                    card = latestCard_;
                    latestCard_ = nullptr;
                } else {
                    std::swap(frame, latest_);
                }
                fresh_ = false;
                haveFrame = true;
            }
            // A keyframe at most once a second, unless it is the first one.
            if (keyframeWanted_ && (nowMs() - lastKeyframeMs_ >= 1000 || !encoder.isOpen())) {
                keyframe = true;
                keyframeWanted_ = false;
            } else if (!haveFrame || (card == nullptr && frame.pixels.empty())) {
                continue;
            }
        }
        if (!haveFrame) {
            continue;
        }
        int width = 0;
        int height = 0;
        if (card != nullptr) {
            width = card->width;
            height = card->height;
        } else {
            encodedSize(frame.width, frame.height, width, height);
        }
        // A new size, or a new rate picked while sharing: the encoder's rate control counts on its frame rate.
        const int rate = fps_.load();
        if (card != nullptr && (!encoder.usesFrames(card->hw_frames_ctx) || encoder.width() != width || encoder.height() != height || encodedRate != rate)) {
            encodedRate = rate;
            if (!encoder.openCuda(width, height, rate, card->hw_frames_ctx)) {
                // The capture reads the pictures back from now on; the next one opens the usual encoder.
                cardEncode_.store(false);
                av_frame_free(&card);
                haveFrame = false;
                std::lock_guard<std::mutex> guard(lock_);
                keyframeWanted_ = true;
                continue;
            }
            std::lock_guard<std::mutex> guard(lock_);
            encoderName_ = encoder.name();
            keyframe = true;
        } else if (card == nullptr && (!encoder.isOpen() || encoder.cuda() || encoder.width() != width || encoder.height() != height || encodedRate != rate)) {
            encodedRate = rate;
            if (!encoder.open(width, height, rate)) {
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
        const std::int64_t encodeStart = nowNs();
        const auto units = card != nullptr ? encoder.encode(card, keyframe) : encoder.encode(frame.pixels.data(), frame.width, frame.height, frame.stride, frame.pixelFormat, keyframe);
        if (trace_) {
            // One line a second: how evenly the pictures come and how long one takes to encode.
            const std::int64_t took = nowNs() - encodeStart;
            traceEncodeNs += took;
            traceEncodeMaxNs = std::max(traceEncodeMaxNs, took);
            ++traceFrames;
            for (const auto& unit : units) traceBytes += unit.size();
            if (encodeStart - traceStartNs >= 1'000'000'000LL) {
                int captured = 0;
                std::int64_t gap = 0;
                {
                    std::lock_guard<std::mutex> guard(lock_);
                    captured = captured_;
                    gap = maxCaptureGapNs_;
                    captured_ = 0;
                    maxCaptureGapNs_ = 0;
                }
                std::fprintf(stderr, "Desktop pace: %s%s %dx%d captured %d encoded %d, encode avg %.2f ms max %.2f ms, longest wait for a picture %.1f ms, %.1f Mbit/s\n",
                    encoder.name().c_str(), card != nullptr ? " (card)" : stream_.dmabuf() ? " (read back)" : " (shared memory)", width, height, captured, traceFrames, traceEncodeNs / 1e6 / std::max(1, traceFrames), traceEncodeMaxNs / 1e6, gap / 1e6, traceBytes * 8 / 1e6);
                traceStartNs = encodeStart;
                traceFrames = 0;
                traceEncodeNs = 0;
                traceEncodeMaxNs = 0;
                traceBytes = 0;
            }
        }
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
    av_frame_free(&card);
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
            const bool down = packet.payload[1] != 0;
            int code = packet.payload[0] == 1 ? 0x111 : 0x110;
            // Control-click is the right click on a Mac. Mac Control arrives here as Super (the
            // keys swap as on Windows), and Super-click does nothing useful on GNOME, so a left
            // press with it held is a right click; Super is let go for it.
            if (code == 0x110 && down && (held_.count(125) != 0 || held_.count(126) != 0)) {
                for (const int super : {125, 126}) {
                    if (held_.erase(super) != 0) portal_->key(super, false);
                }
                controlClick_ = true;
                code = 0x111;
            } else if (code == 0x110 && !down && controlClick_) {
                controlClick_ = false;
                code = 0x111;
            }
            portal_->button(code, down);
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

// The viewers let in once, by device id only. Lines "ip <address>" of older builds are not read.
bool DesktopHost::known(const QString& id) const {
    QFile file(allowFile_);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        return false;
    }
    while (!file.atEnd()) {
        const QString line = QString::fromUtf8(file.readLine()).trimmed();
        if (line.compare("id " + id, Qt::CaseInsensitive) == 0) {
            return true;
        }
    }
    return false;
}

void DesktopHost::remember(const QString& id) {
    if (known(id)) {
        return;
    }
    QFile file(allowFile_);
    if (file.open(QIODevice::Append | QIODevice::Text)) {
        QTextStream out(&file);
        out << "id " << id << "\n";
    }
}

}
