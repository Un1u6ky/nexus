#include "ChildProcess.hpp"
#include "L.hpp"
#include "DesktopViewer.hpp"
#include "ui/WindowChrome.hpp"

#include <QEnterEvent>
#include <QGuiApplication>
#include <QMouseEvent>
#include <QCursor>
#include <QWindow>

#include "BandPool.hpp"
#include "MacKeys.hpp"
#include "Session.hpp"
#include "Uuid.hpp"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libswscale/swscale.h>
}

#include <QApplication>
#include <QCloseEvent>
#include <QCryptographicHash>
#include <QDateTime>
#include <QKeyEvent>
#include <QMetaObject>
#include <QPainter>
#include <QProcess>
#include <QTimer>
#include <QUuid>
#include <QWheelEvent>

#include <arpa/inet.h>
#include <chrono>
#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <limits>
#include <poll.h>
#include <string>
#include <sys/socket.h>
#include <unistd.h>

namespace nexus {
namespace {

constexpr int kHostPort = 47623;

std::int64_t nowMs() {
    return QDateTime::currentMSecsSinceEpoch();
}

// The hardware picture format the decoder opened with, when the stream allows it; otherwise the
// first software one, so an odd stream still decodes on the processor.
AVPixelFormat pickFormat(AVCodecContext* context, const AVPixelFormat* offered) {
    const auto wanted = static_cast<AVPixelFormat>(reinterpret_cast<std::intptr_t>(context->opaque));
    for (const AVPixelFormat* format = offered; *format != AV_PIX_FMT_NONE; ++format) {
        if (*format == wanted) return *format;
    }
    for (const AVPixelFormat* format = offered; *format != AV_PIX_FMT_NONE; ++format) {
        if (*format != AV_PIX_FMT_CUDA && *format != AV_PIX_FMT_VAAPI) return *format;
    }
    return AV_PIX_FMT_NONE;
}

// HEVC on the graphics card: NVDEC on NVIDIA, VA-API on AMD and Intel, as Moonlight does. The
// Mac's VideoToolbox makes one slice a picture, so slice threads on the processor ran one at a
// time and could not keep up with 2560×1440 at 60 or 120 a second: the queue filled, was dropped,
// and the picture stood still until the next keyframe. The processor stays as the fallback.
AVCodecContext* openDecoder(std::string& name) {
    const AVCodec* codec = avcodec_find_decoder(AV_CODEC_ID_HEVC);
    const std::pair<AVHWDeviceType, AVPixelFormat> devices[] = {{AV_HWDEVICE_TYPE_CUDA, AV_PIX_FMT_CUDA}, {AV_HWDEVICE_TYPE_VAAPI, AV_PIX_FMT_VAAPI}};
    for (const auto& [type, format] : devices) {
        if (qEnvironmentVariableIsSet("NEXUS_VIEWER_SOFTWARE")) break;
        AVBufferRef* device = nullptr;
        if (av_hwdevice_ctx_create(&device, type, nullptr, nullptr, 0) < 0) continue;
        AVCodecContext* context = avcodec_alloc_context3(codec);
        context->flags |= AV_CODEC_FLAG_LOW_DELAY;
        context->hw_device_ctx = device;
        context->opaque = reinterpret_cast<void*>(static_cast<std::intptr_t>(format));
        context->get_format = pickFormat;
        // The newest picture waits for the shower while the decoder goes on: room for it.
        context->extra_hw_frames = 4;
        if (avcodec_open2(context, codec, nullptr) == 0) {
            name = av_hwdevice_get_type_name(type);
            return context;
        }
        avcodec_free_context(&context);
    }
    AVCodecContext* context = avcodec_alloc_context3(codec);
    // Low delay: every picture comes out as soon as it arrives. Frame threads would hold the
    // last one back until the next, which on a quiet screen looks like typing lag.
    context->flags |= AV_CODEC_FLAG_LOW_DELAY | AV_CODEC_FLAG_OUTPUT_CORRUPT;
    context->thread_count = 8;
    context->thread_type = FF_THREAD_SLICE;
    avcodec_open2(context, codec, nullptr);
    name = "processor";
    return context;
}

// Counted for the once-a-second line the viewer prints (stderr, so the journal keeps it).
std::atomic<int> traceAssembled{0};
std::atomic<int> traceKeyframeAsks{0};
std::atomic<int> traceQueueDrops{0};
std::atomic<int> tracePaints{0};
std::atomic<long long> tracePaintUs{0};
std::atomic<long long> tracePaintMaxUs{0};
std::atomic<int> traceInFlight{0};

std::uint8_t macModifiers(Qt::KeyboardModifiers modifiers) {
    std::uint8_t mask = 0;
    if (modifiers & Qt::ShiftModifier) mask |= mackeys::kShift;
    if (modifiers & Qt::ControlModifier) mask |= mackeys::kControl;
    if (modifiers & Qt::AltModifier) mask |= mackeys::kOption;
    if (modifiers & Qt::MetaModifier) mask |= mackeys::kCommand;
    return mask;
}

}

DesktopViewer::DesktopViewer(Session* session, QString peerId, QString peerName, QString host, QWidget* parent, bool display, QSize screen, bool relay)
    : QWidget(parent, Qt::Window), session_(session), display_(display), relay_(relay), screen_(screen), peerId_(std::move(peerId)), peerName_(std::move(peerName)) {
    if (!relay_) {
        setAttribute(Qt::WA_DeleteOnClose);
        setWindowTitle(peerName_);
    }
    if (const TrustedRecord* record = session_->trustedRecord(peerId_)) {
        fingerprint_ = QString::fromStdString(record->fingerprint);
    }
    if (!relay_) {
        resize(1280, 720);
        setMouseTracking(true);
        setFocusPolicy(Qt::StrongFocus);
        setAttribute(Qt::WA_OpaquePaintEvent);
    }
    // As a monitor of the other computer the window fills the screen and its picture already has that computer's
    // pointer in it: this computer's own pointer over it would be a second one. The remote desktop window keeps it.
    if (display_ && !relay_) {
        setCursor(Qt::BlankCursor);
    }
    chrome_ = !relay_ && !display_ && ownsDecoration();
    host_.sin_family = AF_INET;
    host_.sin_port = htons(kHostPort);
    inet_pton(AF_INET, host.toLatin1().constData(), &host_.sin_addr);
    socket_ = ::socket(AF_INET, SOCK_DGRAM, 0);
    const int buffer = 8 * 1024 * 1024;
    setsockopt(socket_, SOL_SOCKET, SO_RCVBUF, &buffer, sizeof buffer);
    receiver_ = std::thread([this] { receiveLoop(); });
    decoder_ = std::thread([this] { decodeLoop(); });
    helloNonce_ = handshakeNonce();
    auto* hello = new QTimer(this);
    connect(hello, &QTimer::timeout, this, [this] {
        std::lock_guard<std::mutex> guard(lock_);
        const std::int64_t now = nowMs();
        // Until the host accepts, the hello goes again (UDP may lose it). Accepted but silent for 5 seconds: the host
        // may have moved to a key whose accept was lost, and a new hello sorts it out. A keepalive every 2 seconds.
        const bool lost = accepted_ && now - lastHeardMs_ >= 5000;
        if (!accepted_ || (lost && now - lastHelloMs_ >= 1000)) {
            sendHello();
        }
        if (accepted_ && now - lastKeepaliveMs_ >= 2000) {
            sendKeepalive();
        }
    });
    hello->start(500);
    {
        std::lock_guard<std::mutex> guard(lock_);
        sendHello();
    }
    // GNOME takes Super+Space for itself, so the window never sees it. When the layout
    // changes while this window is in front, the other computer switches too.
    if (!relay_) {
        layoutWatch_ = new QProcess(this);
        endWithNexus(layoutWatch_);
        connect(layoutWatch_, &QProcess::readyReadStandardOutput, this, [this] {
            layoutWatch_->readAllStandardOutput();
            if (isActiveWindow() && nowMs() - lastSwitchMs_ > 300) {
                sendLanguageSwitch();
            }
        });
        layoutWatch_->start("gsettings", {"monitor", "org.gnome.desktop.input-sources", "mru-sources"});
    }
    fpsStart_ = nowMs();
    // Input numbers start from the clock: a host remembers the last move of an earlier
    // viewer and ignores anything numbered lower.
    sequence_ = (static_cast<std::uint32_t>(nowMs()) & 0x7fffffffu) | 1u;
}

DesktopViewer::~DesktopViewer() {
    running_.store(false);
    wake_.notify_all();
    if (receiver_.joinable()) receiver_.join();
    if (decoder_.joinable()) decoder_.join();
    if (socket_ >= 0) ::close(socket_);
}

// Call with lock_ held. A rotating id and this window's nonce, never the device id or key.
void DesktopViewer::sendHello() {
    DesktopPacket hello;
    hello.kind = DesktopKind::Hello;
    if (display_) {
        hello.flags = DesktopPacket::kVirtualDisplay;
        hello.width = static_cast<std::uint16_t>(std::min(screen_.width(), 3840) & ~1);
        hello.height = static_cast<std::uint16_t>(std::min(screen_.height(), 2160) & ~1);
    }
    const QString announced = session_->presenceId();
    const QString id = announced.isEmpty() ? QUuid::createUuid().toString(QUuid::WithoutBraces) : announced;
    hello.payload = helloPayload(id.toLower().toStdString(), helloNonce_);
    lastHelloMs_ = nowMs();
    const Bytes bytes = hello.encode();
    ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<const sockaddr*>(&host_), sizeof host_);
}

// Call with lock_ held.
void DesktopViewer::sendKeepalive() {
    if (!key_) {
        return;
    }
    lastKeepaliveMs_ = nowMs();
    DesktopPacket alive;
    alive.kind = DesktopKind::Keepalive;
    alive.session = session_id_;
    const Bytes bytes = protect(alive, key_).encode();
    ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<const sockaddr*>(&host_), sizeof host_);
}

void DesktopViewer::answerChallenge(const DesktopPacket& challenge) {
    if (challenge.payload.size() != static_cast<std::size_t>(DesktopPacket::kNonceSize) || challenge.session == 0) {
        return;
    }
    std::optional<DesktopKey> key;
    Bytes nonce;
    {
        std::lock_guard<std::mutex> guard(lock_);
        if (const auto found = offered_.find(challenge.session); found != offered_.end()) {
            key = found->second;
        }
        nonce = helloNonce_;
    }
    if (!key) {
        // The core gives the key only for a trusted host.
        NexusUuid device{};
        DesktopKey derived{};
        Core* core = session_->core();
        const Bytes context = handshakeContext(nonce, challenge.payload);
        if (core == nullptr || !parseUuid(peerId_.toStdString(), device.bytes)
            || !core->check(nexus_udp_key(core->raw(), &device, context.data(), context.size(), derived.data()))) {
            return;
        }
        key = derived;
        std::lock_guard<std::mutex> guard(lock_);
        if (offered_.size() >= 16) {
            offered_.clear();
        }
        offered_[challenge.session] = derived;
    }
    DesktopPacket answer;
    answer.kind = DesktopKind::Answer;
    answer.session = challenge.session;
    const Bytes bytes = protect(answer, key).encode();
    ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<const sockaddr*>(&host_), sizeof host_);
}

void DesktopViewer::requestKeyframe() {
    const std::int64_t now = nowMs();
    if (now - lastKeyframeAsk_ < 1000 || !key_) {
        return;
    }
    lastKeyframeAsk_ = now;
    ++traceKeyframeAsks;
    DesktopPacket ask;
    ask.kind = DesktopKind::RequestKeyframe;
    ask.session = session_id_;
    const Bytes bytes = protect(ask, key_).encode();
    ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<const sockaddr*>(&host_), sizeof host_);
}

void DesktopViewer::receiveLoop() {
    std::vector<std::uint8_t> buffer(65536);
    FrameAssembler assembler;
    while (running_.load()) {
        pollfd waiting{socket_, POLLIN, 0};
        if (::poll(&waiting, 1, 200) <= 0) {
            std::lock_guard<std::mutex> guard(lock_);
            if (accepted_ && waitingKeyframe_) requestKeyframe();
            continue;
        }
        sockaddr_in from{};
        socklen_t length = sizeof from;
        const ssize_t size = ::recvfrom(socket_, buffer.data(), buffer.size(), 0, reinterpret_cast<sockaddr*>(&from), &length);
        if (size <= 0 || from.sin_addr.s_addr != host_.sin_addr.s_addr) {
            continue;
        }
        auto packet = DesktopPacket::decode(buffer.data(), static_cast<std::size_t>(size));
        if (!packet) {
            continue;
        }
        if (packet->kind == DesktopKind::Challenge) {
            answerChallenge(*packet);
            continue;
        }
        if (packet->kind == DesktopKind::Accept) {
            // Sealed with the key of a challenge this viewer answered, for that session.
            std::lock_guard<std::mutex> guard(lock_);
            const auto found = offered_.find(packet->session);
            if (found == offered_.end() || !reveal(*packet, found->second)) {
                continue;
            }
            accepted_ = true;
            // A Mac host says it scrolls the natural way; the wheel turns over, as on Windows.
            naturalScroll_ = (packet->flags & DesktopPacket::kNaturalScroll) != 0;
            key_ = found->second;
            session_id_ = packet->session;
            lastHeardMs_ = nowMs();
            lastKeepaliveMs_ = lastHeardMs_;
            lastKeyframeAsk_ = 0;
            requestKeyframe();
            continue;
        }
        if (packet->kind == DesktopKind::Reject) {
            bool wasAccepted = false;
            {
                std::lock_guard<std::mutex> guard(lock_);
                wasAccepted = accepted_;
                // An open reject: before a session any, after it only one for this session.
                if (accepted_ && packet->session != session_id_) {
                    continue;
                }
            }
            QMetaObject::invokeMethod(this, [this, wasAccepted] {
                finish(wasAccepted ? "The other computer stopped sharing." : "The other computer declined.");
            }, Qt::QueuedConnection);
            return;
        }
        std::optional<DesktopKey> key;
        {
            std::lock_guard<std::mutex> guard(lock_);
            if (packet->session != session_id_) {
                continue;
            }
            key = key_;
        }
        auto open = reveal(*packet, key);
        if (!open || clearKind(open->kind)) {
            continue;
        }
        {
            std::lock_guard<std::mutex> guard(lock_);
            lastHeardMs_ = nowMs();
        }
        if (open->kind == DesktopKind::Keepalive) {
            continue;
        }
        if (open->kind == DesktopKind::Cursor) {
            DesktopPacket cursor = *open;
            QMetaObject::invokeMethod(this, [this, cursor] {
                if (cursor.flags & DesktopPacket::kCursorShape) {
                    if (cursor.frameId != cursorShape_) {
                        cursorParts_.clear();
                        cursorShape_ = cursor.frameId;
                    }
                    cursorParts_[cursor.fragmentIndex] = cursor.payload;
                    if (cursorParts_.size() == cursor.fragmentCount) {
                        Bytes pixels;
                        for (const auto& [index, part] : cursorParts_) pixels.insert(pixels.end(), part.begin(), part.end());
                        if (pixels.size() >= static_cast<std::size_t>(cursor.width) * cursor.height * 4) {
                            QImage shape(pixels.data(), cursor.width, cursor.height, QImage::Format_ARGB32);
                            cursor_ = shape.copy();
                            cursorHot_ = QPoint(static_cast<std::int16_t>(cursor.timestamp >> 16), static_cast<std::int16_t>(cursor.timestamp & 0xffff));
                        }
                    }
                }
                if ((cursor.flags & DesktopPacket::kCursorPosition) && cursor.payload.size() >= 8) {
                    const auto read = [&](int at) { return static_cast<std::int32_t>((cursor.payload[at] << 24) | (cursor.payload[at + 1] << 16) | (cursor.payload[at + 2] << 8) | cursor.payload[at + 3]); };
                    cursorAt_ = QPoint(read(0), read(4));
                    cursorVisible_ = (cursor.flags & DesktopPacket::kCursorVisible) != 0;
                    update();
                }
            }, Qt::QueuedConnection);
            continue;
        }
        auto frame = assembler.ingest(*open);
        if (assembler.replacedUnfinishedFrame()) {
            std::lock_guard<std::mutex> guard(lock_);
            waitingKeyframe_ = true;
            frames_.clear();
            requestKeyframe();
        }
        if (frame) {
            std::lock_guard<std::mutex> guard(lock_);
            // A whole frame that never arrived breaks every frame after it until the next keyframe.
            if (lastFrameId_ && frame->id != *lastFrameId_ + 1 && !frame->keyframe) {
                waitingKeyframe_ = true;
                frames_.clear();
                requestKeyframe();
            }
            lastFrameId_ = frame->id;
            if (waitingKeyframe_ && !frame->keyframe) {
                continue;
            }
            if (frame->keyframe) {
                int type = -1;
                for (std::size_t at = 0; at + 3 < frame->payload.size(); ++at) {
                    if (frame->payload[at] == 0 && frame->payload[at + 1] == 0 && frame->payload[at + 2] == 1) {
                        const int kind = (frame->payload[at + 3] >> 1) & 0x3f;
                        if (kind < 32) { type = kind; break; }
                    }
                }
            }
            waitingKeyframe_ = false;
            ++traceAssembled;
            if (frames_.size() > 60 && !frame->keyframe) {
                ++traceQueueDrops;
                // Dropping a frame silently would leave the next ones without their reference
                // and grey. A decoder this far behind waits for a keyframe instead: the picture
                // holds for a moment. A shorter queue catches up (decodeLoop shows the newest);
                // the first pictures, while NVDEC starts, once filled 30.
                waitingKeyframe_ = true;
                frames_.clear();
                requestKeyframe();
                continue;
            }
            frames_.push_back(std::move(*frame));
            wake_.notify_one();
        }
    }
}

void DesktopViewer::decodeLoop() {
    std::string decoderName;
    AVCodecContext* context = openDecoder(decoderName);
    std::fprintf(stderr, "Remote desktop viewer: HEVC decoded on the %s\n", decoderName.c_str());
    // NEXUS_DESKTOP_TRACE: one line a second on how the pictures come, decode, and show.
    const bool trace = qEnvironmentVariableIsSet("NEXUS_DESKTOP_TRACE");
    AVFrame* frame = av_frame_alloc();
    AVPacket* packet = av_packet_alloc();

    // Decoding and showing run apart. Every picture has to be decoded, since the next ones refer
    // to it, and that takes about a millisecond on the card. Making it a picture for the window
    // took five or more, so at 120 a second the decoder fell behind, the queue overflowed, and the
    // picture stood still until the next keyframe. The decoder now only leaves its newest picture
    // here; the shower takes whatever is newest when it is free and skips the ones in between.
    struct Newest {
        std::mutex lock;
        std::condition_variable wake;
        AVFrame* frame = av_frame_alloc();
        int width = 0;
        int height = 0;
        bool fresh = false;
        bool quit = false;
    } newest;
    std::atomic<int> shown{0};
    std::atomic<int> replaced{0};
    std::atomic<long long> showUs{0};
    std::atomic<long long> showMaxUs{0};
    std::thread shower([this, &newest, &shown, &replaced, &showUs, &showMaxUs] {
        constexpr int kBands = 8;
        BandPool pool(kBands);
        std::vector<SwsContext*> bands(kBands, nullptr);
        AVFrame* picture = av_frame_alloc();
        AVFrame* inMemory = av_frame_alloc();
        // A few window-sized images that come round again: a new 15 MB image for every picture
        // cost the kernel more than the conversion. One still held by the window is not reused.
        std::vector<QImage> images(3);
        for (;;) {
            int width = 0;
            int height = 0;
            {
                std::unique_lock<std::mutex> guard(newest.lock);
                newest.wake.wait(guard, [&newest] { return newest.quit || newest.fresh; });
                if (newest.quit) break;
                av_frame_unref(picture);
                av_frame_move_ref(picture, newest.frame);
                width = newest.width;
                height = newest.height;
                newest.fresh = false;
            }
            const auto started = std::chrono::steady_clock::now();
            const AVFrame* source = picture;
            if (picture->hw_frames_ctx != nullptr) {
                av_frame_unref(inMemory);
                if (av_hwframe_transfer_data(inMemory, picture, 0) < 0) {
                    continue;
                }
                source = inMemory;
            }
            // Scale straight to the window size, in eight bands at once, so painting is a plain copy.
            const QSize box(targetWidth_.load(), targetHeight_.load());
            const QSize fitted = QSize(source->width, source->height).scaled(box, Qt::KeepAspectRatio);
            const int outWidth = std::max(2, fitted.width() & ~1);
            const int outHeight = std::max(2, fitted.height() & ~1);
            // Written in place while only this list holds it (bits() on a shared image would copy it).
            QImage* image = nullptr;
            for (auto& spare : images) {
                if (spare.size() == QSize(outWidth, outHeight) && spare.isDetached()) {
                    image = &spare;
                    break;
                }
            }
            if (image == nullptr) {
                std::rotate(images.begin(), images.begin() + 1, images.end());
                images.back() = QImage(outWidth, outHeight, QImage::Format_RGB32);
                image = &images.back();
            }
            const int band = ((outHeight / kBands) + 2) & ~1;
            const auto format = static_cast<AVPixelFormat>(source->format);
            struct Band {
                SwsContext* context = nullptr;
                int top = 0;
                int srcTop = 0;
                int srcRows = 0;
            };
            std::vector<Band> work;
            for (int index = 0; index < kBands; ++index) {
                const int top = index * band;
                const int rows = std::min(band, outHeight - top);
                if (rows <= 0) break;
                // The source rows that land in this band, rounded to whole chroma rows.
                const int srcTop = (static_cast<long long>(top) * source->height / outHeight) & ~1;
                const int srcBottom = index == kBands - 1 || top + rows >= outHeight ? source->height : (static_cast<long long>(top + rows) * source->height / outHeight) & ~1;
                const int srcRows = srcBottom - srcTop;
                if (srcRows <= 0) continue;
                bands[index] = sws_getCachedContext(bands[index], source->width, srcRows, format, outWidth, rows, AV_PIX_FMT_BGRA, SWS_BILINEAR, nullptr, nullptr, nullptr);
                if (bands[index] == nullptr) continue;
                const int* bt709 = sws_getCoefficients(SWS_CS_ITU709);
                sws_setColorspaceDetails(bands[index], bt709, 0, bt709, 1, 0, 1 << 16, 1 << 16);
                work.push_back({bands[index], top, srcTop, srcRows});
            }
            std::uint8_t* bits = image->bits();
            const int stride = static_cast<int>(image->bytesPerLine());
            pool.run(static_cast<int>(work.size()), [&](int index) {
                const Band& part = work[static_cast<std::size_t>(index)];
                const bool nv12 = format == AV_PIX_FMT_NV12;
                const std::uint8_t* planes[4] = {
                    source->data[0] + static_cast<std::ptrdiff_t>(part.srcTop) * source->linesize[0],
                    source->data[1] + static_cast<std::ptrdiff_t>(part.srcTop / 2) * source->linesize[1],
                    nv12 ? nullptr : source->data[2] + static_cast<std::ptrdiff_t>(part.srcTop / 2) * source->linesize[2],
                    nullptr,
                };
                std::uint8_t* target[1] = {bits + static_cast<std::ptrdiff_t>(part.top) * stride};
                const int strides[1] = {stride};
                sws_scale(part.context, planes, source->linesize, 0, part.srcRows, target, strides);
            });
            const long long took = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - started).count();
            ++shown;
            showUs += took;
            if (took > showMaxUs.load()) showMaxUs = took;
            ++traceInFlight;
            QMetaObject::invokeMethod(this, [this, image = *image, width, height] {
                --traceInFlight;
                picture_ = image;
                frameWidth_ = width;
                frameHeight_ = height;
                ++frames_count_;
                const std::int64_t now = nowMs();
                if (now - fpsStart_ >= 1000) {
                    // The rate the other computer's picture comes at, shown in the header.
                    shownFps_ = qRound(frames_count_ * 1000.0 / static_cast<double>(now - fpsStart_));
                    frames_count_ = 0;
                    fpsStart_ = now;
                }
                update();
            }, Qt::QueuedConnection);
        }
        for (auto* part : bands) sws_freeContext(part);
        av_frame_free(&picture);
        av_frame_free(&inMemory);
    });

    std::int64_t traceStart = nowMs();
    int traceDecoded = 0, traceFailed = 0, traceWaiting = 0;
    std::size_t traceQueue = 0;
    double traceDecodeMs = 0, traceDecodeMax = 0;
    while (running_.load()) {
        if (trace && nowMs() - traceStart >= 1000) {
            const int paints = tracePaints.exchange(0);
            const int showed = shown.exchange(0);
            std::fprintf(stderr, "Viewer pace: assembled %d decoded %d shown %d painted %d, decode avg %.2f ms max %.2f ms, to a picture avg %.2f ms max %.2f ms, paint avg %.2f ms max %.2f ms, skipped as older %d, longest queue %zu, skipped waiting for a keyframe %d, keyframe asks %d, queue dropped %d, failed %d\n",
                traceAssembled.exchange(0), traceDecoded, showed, paints, traceDecodeMs / std::max(1, traceDecoded), traceDecodeMax,
                showUs.exchange(0) / 1000.0 / std::max(1, showed), showMaxUs.exchange(0) / 1000.0,
                tracePaintUs.exchange(0) / 1000.0 / std::max(1, paints), tracePaintMaxUs.exchange(0) / 1000.0, replaced.exchange(0),
                traceQueue, traceWaiting, traceKeyframeAsks.exchange(0), traceQueueDrops.exchange(0), traceFailed);
            traceStart = nowMs();
            traceDecoded = traceFailed = traceWaiting = 0;
            traceQueue = 0;
            traceDecodeMs = traceDecodeMax = 0;
        }
        AssembledFrame next;
        {
            std::unique_lock<std::mutex> guard(lock_);
            wake_.wait_for(guard, std::chrono::milliseconds(200), [this] { return !running_.load() || !frames_.empty(); });
            if (!running_.load()) break;
            if (frames_.empty()) continue;
            traceQueue = std::max(traceQueue, frames_.size());
            next = std::move(frames_.front());
            frames_.pop_front();
            // Frames queued before a loss would decode against a missing picture and come out grey.
            if (waitingKeyframe_ && !next.keyframe) {
                ++traceWaiting;
                continue;
            }
        }
        if (next.keyframe) {
            avcodec_flush_buffers(context);
        }
        av_new_packet(packet, static_cast<int>(next.payload.size()));
        std::copy(next.payload.begin(), next.payload.end(), packet->data);
        const auto decodeStart = std::chrono::steady_clock::now();
        bool failed = avcodec_send_packet(context, packet) < 0;
        av_packet_unref(packet);
        while (!failed && avcodec_receive_frame(context, frame) >= 0) {
            const double took = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - decodeStart).count();
            ++traceDecoded;
            traceDecodeMs += took;
            traceDecodeMax = std::max(traceDecodeMax, took);
            // A picture the decoder had to patch up is grey: skip it and ask for a keyframe.
            if (frame->decode_error_flags != 0 || (frame->flags & AV_FRAME_FLAG_CORRUPT)) {
                failed = true;
                break;
            }
            if (relay_) {
                std::function<void(const AVFrame*)> sink;
                {
                    std::lock_guard<std::mutex> guard(relaySinkLock_);
                    sink = onDecoded_;
                }
                if (sink) {
                    const AVFrame* source = frame;
                    AVFrame* memory = nullptr;
                    if (frame->hw_frames_ctx != nullptr) {
                        memory = av_frame_alloc();
                        if (memory == nullptr || av_hwframe_transfer_data(memory, frame, 0) < 0) {
                            if (memory != nullptr) av_frame_free(&memory);
                            continue;
                        }
                        source = memory;
                    }
                    relayWidth_.store(source->width);
                    relayHeight_.store(source->height);
                    sink(source);
                    if (memory != nullptr) av_frame_free(&memory);
                }
                continue;
            }
            {
                std::lock_guard<std::mutex> guard(newest.lock);
                if (newest.fresh) ++replaced;
                av_frame_unref(newest.frame);
                av_frame_move_ref(newest.frame, frame);
                newest.width = next.width;
                newest.height = next.height;
                newest.fresh = true;
            }
            newest.wake.notify_one();
        }
        if (failed) {
            ++traceFailed;
            std::lock_guard<std::mutex> guard(lock_);
            waitingKeyframe_ = true;
            frames_.clear();
            requestKeyframe();
        }
    }
    {
        std::lock_guard<std::mutex> guard(newest.lock);
        newest.quit = true;
    }
    newest.wake.notify_one();
    shower.join();
    av_frame_free(&newest.frame);
    av_frame_free(&frame);
    av_packet_free(&packet);
    avcodec_free_context(&context);
}

QRect DesktopViewer::pictureRect() const {
    const QRect room = rect().adjusted(0, header(), 0, 0);
    if (picture_.isNull()) {
        return room;
    }
    const QSize size = picture_.size().scaled(room.size(), Qt::KeepAspectRatio);
    return QRect(QPoint(room.left() + (room.width() - size.width()) / 2, room.top() + (room.height() - size.height()) / 2), size);
}

namespace {
constexpr int kHeader = 40;
constexpr int kEdge = 5;
}

int DesktopViewer::header() const {
    return chrome_ && !isFullScreen() ? kHeader : 0;
}

QString DesktopViewer::headerButton(const QPointF& point) const {
    if (header() == 0 || point.y() >= header()) {
        return {};
    }
    const QStringList buttons = windowButtons();
    double right = width() - 12;
    for (int index = static_cast<int>(buttons.size()) - 1; index >= 0; --index) {
        const QRectF box(right - 24, (kHeader - 24) / 2.0, 24, 24);
        if (box.adjusted(-4, -4, 4, 4).contains(point)) {
            return buttons[index];
        }
        right -= 24 + 12;
    }
    return {};
}

Qt::Edges DesktopViewer::edgesAt(const QPointF& point) const {
    if (!chrome_ || isFullScreen() || isMaximized()) {
        return {};
    }
    Qt::Edges edges;
    if (point.x() < kEdge) edges |= Qt::LeftEdge;
    if (point.x() >= width() - kEdge) edges |= Qt::RightEdge;
    if (point.y() < kEdge) edges |= Qt::TopEdge;
    if (point.y() >= height() - kEdge) edges |= Qt::BottomEdge;
    return edges;
}

bool DesktopViewer::chromePress(QMouseEvent* event) {
    if (!chrome_ || event->button() != Qt::LeftButton || windowHandle() == nullptr) {
        return false;
    }
    const QPointF point = event->position();
    if (const Qt::Edges edges = edgesAt(point); edges != Qt::Edges()) {
        windowHandle()->startSystemResize(edges);
        return true;
    }
    if (header() == 0 || point.y() >= header()) {
        return false;
    }
    const QString button = headerButton(point);
    if (button == "close") {
        close();
    } else if (button == "maximize") {
        isMaximized() ? showNormal() : showMaximized();
    } else if (button == "minimize") {
        showMinimized();
    } else {
        windowHandle()->startSystemMove();
    }
    return true;
}

void DesktopViewer::mouseDoubleClickEvent(QMouseEvent* event) {
    if (chrome_ && header() > 0 && event->position().y() < header() && headerButton(event->position()).isEmpty()) {
        isMaximized() ? showNormal() : showMaximized();
        return;
    }
    mousePressEvent(event);
}

// A dark bar in the colours of a GNOME header over a video, the computer's name in the middle, the buttons right.
void DesktopViewer::paintHeader(QPainter& painter) {
    if (header() == 0) {
        return;
    }
    painter.save();
    painter.setRenderHint(QPainter::Antialiasing);
    painter.fillRect(QRect(0, 0, width(), header()), QColor(36, 36, 42));
    painter.fillRect(QRect(0, header() - 1, width(), 1), QColor(255, 255, 255, 24));
    QFont font = this->font();
    font.setWeight(QFont::DemiBold);
    painter.setFont(font);
    painter.setPen(QColor(255, 255, 255, 225));
    painter.drawText(QRect(120, 0, width() - 240, header()), Qt::AlignCenter, peerName_);
    // How many pictures a second the other computer's screen comes at, on the left.
    if (shownFps_ > 0) {
        QFont small = this->font();
        painter.setFont(small);
        painter.setPen(QColor(255, 255, 255, 150));
        painter.drawText(QRect(14, 0, 120, header()), Qt::AlignVCenter | Qt::AlignLeft, L::f("%lld fps", shownFps_));
    }
    const QStringList buttons = windowButtons();
    const QPointF mouse = mapFromGlobal(QCursor::pos());
    double right = width() - 12;
    for (int index = static_cast<int>(buttons.size()) - 1; index >= 0; --index) {
        const QRectF box(right - 24, (kHeader - 24) / 2.0, 24, 24);
        painter.setPen(Qt::NoPen);
        painter.setBrush(QColor(255, 255, 255, box.adjusted(-4, -4, 4, 4).contains(mouse) ? 50 : 26));
        painter.drawEllipse(box);
        painter.setPen(QPen(QColor(255, 255, 255, 230), 1.4, Qt::SolidLine, Qt::RoundCap));
        painter.setBrush(Qt::NoBrush);
        const QPointF c = box.center();
        if (buttons[index] == "close") {
            painter.drawLine(c + QPointF(-3.5, -3.5), c + QPointF(3.5, 3.5));
            painter.drawLine(c + QPointF(3.5, -3.5), c + QPointF(-3.5, 3.5));
        } else if (buttons[index] == "maximize") {
            painter.drawRect(QRectF(c.x() - 4, c.y() - 4, 8, 8));
        } else {
            painter.drawLine(c + QPointF(-4, 3), c + QPointF(4, 3));
        }
        right -= 24 + 12;
    }
    painter.restore();
}

std::pair<std::uint16_t, std::uint16_t> DesktopViewer::framePoint(const QPointF& point) const {
    const QRect area = pictureRect();
    if (area.width() <= 0 || area.height() <= 0 || frameWidth_ <= 0 || frameHeight_ <= 0) {
        return {0, 0};
    }
    const double nx = std::clamp((point.x() - area.x()) / area.width(), 0.0, 1.0);
    const double ny = std::clamp((point.y() - area.y()) / area.height(), 0.0, 1.0);
    return {static_cast<std::uint16_t>(std::min(static_cast<int>(nx * frameWidth_), frameWidth_ - 1)), static_cast<std::uint16_t>(std::min(static_cast<int>(ny * frameHeight_), frameHeight_ - 1))};
}

void DesktopViewer::paintEvent(QPaintEvent*) {
    const auto paintStart = std::chrono::steady_clock::now();
    struct Timed {
        std::chrono::steady_clock::time_point start;
        ~Timed() {
            const long long us = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - start).count();
            ++tracePaints;
            tracePaintUs += us;
            if (us > tracePaintMaxUs.load()) tracePaintMaxUs = us;
        }
    } timed{paintStart};
    QPainter painter(this);
    painter.fillRect(rect(), Qt::black);
    paintHeader(painter);
    painter.setClipRect(rect().adjusted(0, header(), 0, 0));
    if (picture_.isNull()) {
        painter.setPen(Qt::white);
        painter.drawText(pictureRect(), Qt::AlignCenter, L::f("Connecting to %@…", peerName_));
        return;
    }
    const QRect area = pictureRect();
    if (area.size() == picture_.size()) {
        painter.drawImage(area.topLeft(), picture_);
    } else {
        painter.drawImage(area, picture_);
    }
    if (cursorVisible_ && !cursor_.isNull() && frameWidth_ > 0) {
        const double sx = static_cast<double>(area.width()) / frameWidth_;
        const double sy = static_cast<double>(area.height()) / frameHeight_;
        const QPointF at(area.x() + (cursorAt_.x() - cursorHot_.x()) * sx, area.y() + (cursorAt_.y() - cursorHot_.y()) * sy);
        painter.drawImage(QRectF(at, QSizeF(cursor_.width() * sx, cursor_.height() * sy)), cursor_);
    }
}

void DesktopViewer::sendInput(DesktopKind kind, std::uint16_t x, std::uint16_t y, Bytes payload) {
    std::lock_guard<std::mutex> guard(lock_);
    if (!accepted_ || !key_) {
        return;
    }
    DesktopPacket packet;
    packet.kind = kind;
    packet.session = session_id_;
    packet.frameId = sequence_++;
    packet.width = x;
    packet.height = y;
    packet.payload = std::move(payload);
    const Bytes bytes = protect(packet, key_).encode();
    ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<const sockaddr*>(&host_), sizeof host_);
}

void DesktopViewer::askKeyframe() {
    std::lock_guard<std::mutex> guard(lock_);
    if (!accepted_ || !key_) {
        return;
    }
    lastKeyframeAsk_ = 0;
    requestKeyframe();
}

void DesktopViewer::relayMove(double x, double y) {
    const int width = std::max(1, relayWidth_.load());
    const int height = std::max(1, relayHeight_.load());
    const auto px = static_cast<std::uint16_t>(std::clamp(x, 0.0, 1.0) * (width - 1));
    const auto py = static_cast<std::uint16_t>(std::clamp(y, 0.0, 1.0) * (height - 1));
    sendInput(DesktopKind::MouseMove, px, py, {});
}

void DesktopViewer::relayButton(int button, bool down, double x, double y) {
    const int width = std::max(1, relayWidth_.load());
    const int height = std::max(1, relayHeight_.load());
    const auto px = static_cast<std::uint16_t>(std::clamp(x, 0.0, 1.0) * (width - 1));
    const auto py = static_cast<std::uint16_t>(std::clamp(y, 0.0, 1.0) * (height - 1));
    sendInput(DesktopKind::MouseButton, px, py, {static_cast<std::uint8_t>(std::clamp(button, 0, 255)), static_cast<std::uint8_t>(down ? 1 : 0)});
}

void DesktopViewer::relayScroll(double delta) {
    if (std::abs(delta) < 0.01) {
        return;
    }
    {
        std::lock_guard<std::mutex> guard(lock_);
        if (naturalScroll_) delta = -delta;
    }
    const auto value = static_cast<std::uint16_t>(static_cast<std::int16_t>(std::clamp(delta, static_cast<double>(std::numeric_limits<std::int16_t>::min()), static_cast<double>(std::numeric_limits<std::int16_t>::max()))));
    const auto px = static_cast<std::uint16_t>(std::max(1, relayWidth_.load()) / 2);
    const auto py = static_cast<std::uint16_t>(std::max(1, relayHeight_.load()) / 2);
    sendInput(DesktopKind::Scroll, px, py, {static_cast<std::uint8_t>(value >> 8), static_cast<std::uint8_t>(value)});
}

void DesktopViewer::relayKey(std::uint16_t mac, bool down, std::uint8_t modifiers) {
    sendInput(DesktopKind::Key, 0, 0, {static_cast<std::uint8_t>(mac >> 8), static_cast<std::uint8_t>(mac), static_cast<std::uint8_t>(down ? 1 : 0), modifiers});
}

void DesktopViewer::mouseMoveEvent(QMouseEvent* event) {
    if (chrome_) {
        // Over the header or an edge the pointer belongs to this window, not to the other computer.
        const Qt::Edges edges = edgesAt(event->position());
        const bool horizontal = edges == Qt::LeftEdge || edges == Qt::RightEdge;
        const bool vertical = edges == Qt::TopEdge || edges == Qt::BottomEdge;
        const bool backslash = edges == (Qt::TopEdge | Qt::LeftEdge) || edges == (Qt::BottomEdge | Qt::RightEdge);
        if (edges != Qt::Edges()) {
            setCursor(horizontal ? Qt::SizeHorCursor : vertical ? Qt::SizeVerCursor : backslash ? Qt::SizeFDiagCursor : Qt::SizeBDiagCursor);
        } else {
            unsetCursor();
        }
        if (header() > 0) {
            update(QRect(0, 0, width(), header()));
        }
        if (edges != Qt::Edges() || event->position().y() < header()) {
            return;
        }
    }
    const auto [x, y] = framePoint(event->position());
    sendInput(DesktopKind::MouseMove, x, y, {});
}

void DesktopViewer::mousePressEvent(QMouseEvent* event) {
    if (chromePress(event)) {
        return;
    }
    const auto [x, y] = framePoint(event->position());
    if (event->button() == Qt::LeftButton || event->button() == Qt::RightButton) {
        sendInput(DesktopKind::MouseButton, x, y, {static_cast<std::uint8_t>(event->button() == Qt::RightButton ? 1 : 0), 1});
    }
}

void DesktopViewer::mouseReleaseEvent(QMouseEvent* event) {
    if (chrome_ && (event->position().y() < header() || edgesAt(event->position()) != Qt::Edges())) {
        return;
    }
    const auto [x, y] = framePoint(event->position());
    if (event->button() == Qt::LeftButton || event->button() == Qt::RightButton) {
        sendInput(DesktopKind::MouseButton, x, y, {static_cast<std::uint8_t>(event->button() == Qt::RightButton ? 1 : 0), 0});
    }
}

void DesktopViewer::wheelEvent(QWheelEvent* event) {
    // Wheel notches go as 120 per step, like Windows.
    int delta = event->angleDelta().y();
    {
        std::lock_guard<std::mutex> guard(lock_);
        if (naturalScroll_) delta = -delta;
    }
    if (delta == 0) {
        return;
    }
    const auto [x, y] = framePoint(event->position());
    const auto value = static_cast<std::uint16_t>(static_cast<std::int16_t>(std::clamp(delta, -32768, 32767)));
    sendInput(DesktopKind::Scroll, x, y, {static_cast<std::uint8_t>(value >> 8), static_cast<std::uint8_t>(value)});
}

void DesktopViewer::handleKey(QKeyEvent* event, bool down) {
    if (event->isAutoRepeat() && !down) {
        return;
    }
    const auto native = event->nativeScanCode();
    if (native < 8) {
        return;
    }
    const auto evdev = static_cast<std::uint16_t>(native - 8);
    // Ctrl+Alt+Shift+D leaves the full-screen display, as on Windows.
    if (display_ && down && event->key() == Qt::Key_D
        && (event->modifiers() & (Qt::ControlModifier | Qt::AltModifier | Qt::ShiftModifier)) == (Qt::ControlModifier | Qt::AltModifier | Qt::ShiftModifier)) {
        close();
        return;
    }
    std::uint8_t modifiers = macModifiers(QApplication::queryKeyboardModifiers());
    if (down && mackeys::isLanguageSwitch(evdev, modifiers)) {
        sendLanguageSwitch();
        swallowSwitch_ = true;
        return;
    }
    if (swallowSwitch_) {
        if (!down) {
            if (modifiers == 0) swallowSwitch_ = false;
            return;
        }
        swallowSwitch_ = false;
    }
    const auto mac = mackeys::fromEvdev(evdev);
    if (!mac) {
        return;
    }
    const std::uint16_t code = mackeys::swapCommandAndControl(*mac);
    const std::uint8_t mask = mackeys::swapModifiers(modifiers);
    sendInput(DesktopKind::Key, 0, 0, {static_cast<std::uint8_t>(code >> 8), static_cast<std::uint8_t>(code), static_cast<std::uint8_t>(down ? 1 : 0), mask});
}

void DesktopViewer::sendLanguageSwitch() {
    lastSwitchMs_ = nowMs();
    sendInput(DesktopKind::Key, 0, 0, {0, mackeys::kLanguage, 1, 0});
    sendInput(DesktopKind::Key, 0, 0, {0, mackeys::kLanguage, 0, 0});
}

void DesktopViewer::keyPressEvent(QKeyEvent* event) {
    handleKey(event, true);
}

void DesktopViewer::keyReleaseEvent(QKeyEvent* event) {
    handleKey(event, false);
}

bool DesktopViewer::event(QEvent* event) {
    // Tab and Shift+Tab belong to the other computer, not to focus changes here.
    if (event->type() == QEvent::KeyPress) {
        auto* key = static_cast<QKeyEvent*>(event);
        if (key->key() == Qt::Key_Tab || key->key() == Qt::Key_Backtab) {
            keyPressEvent(key);
            return true;
        }
    }
    return QWidget::event(event);
}

// As a monitor of the other computer this computer's pointer is hidden while it is over the window: the other
// computer's pointer is in the picture. A blank cursor on the window alone was not applied on Wayland, so it is
// also set for the whole app while the pointer is over the window.
void DesktopViewer::enterEvent(QEnterEvent* event) {
    QWidget::enterEvent(event);
    if (display_ && !cursorOverridden_) {
        QGuiApplication::setOverrideCursor(Qt::BlankCursor);
        cursorOverridden_ = true;
    }
}

void DesktopViewer::leaveEvent(QEvent* event) {
    QWidget::leaveEvent(event);
    if (cursorOverridden_) {
        QGuiApplication::restoreOverrideCursor();
        cursorOverridden_ = false;
    }
}

void DesktopViewer::resizeEvent(QResizeEvent* event) {
    const qreal ratio = devicePixelRatioF();
    targetWidth_.store(std::max(2, static_cast<int>(width() * ratio)));
    targetHeight_.store(std::max(2, static_cast<int>(height() * ratio)));
    QWidget::resizeEvent(event);
}

void DesktopViewer::focusInEvent(QFocusEvent* event) {
    grabKeyboard();
    QWidget::focusInEvent(event);
}

void DesktopViewer::focusOutEvent(QFocusEvent* event) {
    releaseKeyboard();
    QWidget::focusOutEvent(event);
}

void DesktopViewer::finish(const QString& message) {
    emit ended(message);
    close();
}

void DesktopViewer::closeEvent(QCloseEvent* event) {
    releaseKeyboard();
    if (cursorOverridden_) {
        QGuiApplication::restoreOverrideCursor();
        cursorOverridden_ = false;
    }
    if (layoutWatch_ != nullptr) {
        layoutWatch_->kill();
        layoutWatch_->waitForFinished(500);
    }
    if (running_.exchange(false) && socket_ >= 0) {
        // An open Reject tells the host this viewer is gone: it stops sending and takes a virtual monitor away.
        DesktopPacket bye;
        bye.kind = DesktopKind::Reject;
        bye.session = session_id_;
        const Bytes bytes = bye.encode();
        ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<const sockaddr*>(&host_), sizeof host_);
    }
    QWidget::closeEvent(event);
}

}
