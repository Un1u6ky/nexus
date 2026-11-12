#include "ChildProcess.hpp"
#include "L.hpp"
#include "DesktopViewer.hpp"

#include "MacKeys.hpp"
#include "Session.hpp"

extern "C" {
#include <libavcodec/avcodec.h>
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
#include <QWheelEvent>

#include <arpa/inet.h>
#include <chrono>
#include <cstdio>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

namespace nexus {
namespace {

constexpr int kHostPort = 47623;

std::int64_t nowMs() {
    return QDateTime::currentMSecsSinceEpoch();
}

std::uint8_t macModifiers(Qt::KeyboardModifiers modifiers) {
    std::uint8_t mask = 0;
    if (modifiers & Qt::ShiftModifier) mask |= mackeys::kShift;
    if (modifiers & Qt::ControlModifier) mask |= mackeys::kControl;
    if (modifiers & Qt::AltModifier) mask |= mackeys::kOption;
    if (modifiers & Qt::MetaModifier) mask |= mackeys::kCommand;
    return mask;
}

}

DesktopViewer::DesktopViewer(Session* session, QString peerId, QString peerName, QString host, QWidget* parent, bool display, QSize screen)
    : QWidget(parent, Qt::Window), session_(session), display_(display), screen_(screen), peerId_(std::move(peerId)), peerName_(std::move(peerName)) {
    setAttribute(Qt::WA_DeleteOnClose);
    setWindowTitle(peerName_);
    if (const TrustedRecord* record = session_->trustedRecord(peerId_)) {
        fingerprint_ = QString::fromStdString(record->fingerprint);
    }
    resize(1280, 720);
    setMouseTracking(true);
    setFocusPolicy(Qt::StrongFocus);
    setAttribute(Qt::WA_OpaquePaintEvent);
    host_.sin_family = AF_INET;
    host_.sin_port = htons(kHostPort);
    inet_pton(AF_INET, host.toLatin1().constData(), &host_.sin_addr);
    socket_ = ::socket(AF_INET, SOCK_DGRAM, 0);
    const int buffer = 8 * 1024 * 1024;
    setsockopt(socket_, SOL_SOCKET, SO_RCVBUF, &buffer, sizeof buffer);
    receiver_ = std::thread([this] { receiveLoop(); });
    decoder_ = std::thread([this] { decodeLoop(); });
    auto* hello = new QTimer(this);
    connect(hello, &QTimer::timeout, this, [this, hello] {
        std::lock_guard<std::mutex> guard(lock_);
        if (accepted_) {
            hello->stop();
            return;
        }
        sendHello();
    });
    hello->start(500);
    sendHello();
    // GNOME takes Super+Space for itself, so the window never sees it. When the layout
    // changes while this window is in front, the other computer switches too.
    layoutWatch_ = new QProcess(this);
    endWithNexus(layoutWatch_);
    connect(layoutWatch_, &QProcess::readyReadStandardOutput, this, [this] {
        layoutWatch_->readAllStandardOutput();
        if (isActiveWindow() && nowMs() - lastSwitchMs_ > 300) {
            sendLanguageSwitch();
        }
    });
    layoutWatch_->start("gsettings", {"monitor", "org.gnome.desktop.input-sources", "mru-sources"});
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

void DesktopViewer::sendHello() {
    if (session_->core() == nullptr) {
        return;
    }
    DesktopPacket hello;
    hello.kind = DesktopKind::Hello;
    if (display_) {
        hello.flags = DesktopPacket::kVirtualDisplay;
        hello.width = static_cast<std::uint16_t>(std::min(screen_.width(), 3840) & ~1);
        hello.height = static_cast<std::uint16_t>(std::min(screen_.height(), 2160) & ~1);
    }
    const QByteArray id = session_->localId().toLower().toLatin1();
    hello.payload.assign(id.begin(), id.end());
    std::array<std::uint8_t, 65> own{};
    nexus_device_public_key(session_->core()->raw(), own.data());
    hello.payload.insert(hello.payload.end(), own.begin(), own.end());
    const Bytes bytes = hello.encode();
    ::sendto(socket_, bytes.data(), bytes.size(), 0, reinterpret_cast<const sockaddr*>(&host_), sizeof host_);
}

void DesktopViewer::requestKeyframe() {
    const std::int64_t now = nowMs();
    if (now - lastKeyframeAsk_ < 1000 || !key_) {
        return;
    }
    lastKeyframeAsk_ = now;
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
        if (packet->kind == DesktopKind::Accept) {
            if (packet->payload.size() < 65 || session_->core() == nullptr) {
                continue;
            }
            const QByteArray hash = QCryptographicHash::hash(QByteArray(reinterpret_cast<const char*>(packet->payload.data()), 65), QCryptographicHash::Sha256).toHex();
            if (fingerprint_.compare(QString::fromLatin1(hash), Qt::CaseInsensitive) != 0) {
                continue;
            }
            DesktopKey key{};
            if (!session_->core()->check(nexus_agree(session_->core()->raw(), packet->payload.data(), 65, key.data()))) {
                continue;
            }
            std::lock_guard<std::mutex> guard(lock_);
            if (!accepted_) {
                accepted_ = true;
                // A Mac host says it scrolls the natural way; the wheel turns over, as on Windows.
                naturalScroll_ = (packet->flags & DesktopPacket::kNaturalScroll) != 0;
                key_ = key;
                session_id_ = packet->session;
                lastKeyframeAsk_ = 0;
                requestKeyframe();
            }
            continue;
        }
        if (packet->kind == DesktopKind::Reject) {
            bool wasAccepted = false;
            {
                std::lock_guard<std::mutex> guard(lock_);
                wasAccepted = accepted_;
            }
            QMetaObject::invokeMethod(this, [this, wasAccepted] {
                finish(wasAccepted ? "The other computer stopped sharing." : "The other computer declined.");
            }, Qt::QueuedConnection);
            return;
        }
        std::optional<DesktopKey> key;
        {
            std::lock_guard<std::mutex> guard(lock_);
            key = key_;
        }
        auto open = reveal(*packet, key);
        if (!open) {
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
            if (frames_.size() > 8 && !frame->keyframe) {
                // Dropping a frame silently would leave the next ones without their reference
                // and grey. Wait for a keyframe instead: the picture holds for a moment.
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
    const AVCodec* codec = avcodec_find_decoder(AV_CODEC_ID_HEVC);
    AVCodecContext* context = avcodec_alloc_context3(codec);
    // Low delay: every picture comes out as soon as it arrives. Frame threads would hold the
    // last one back until the next, which on a quiet screen looks like typing lag.
    context->flags |= AV_CODEC_FLAG_LOW_DELAY | AV_CODEC_FLAG_OUTPUT_CORRUPT;
    context->thread_count = 8;
    context->thread_type = FF_THREAD_SLICE;
    avcodec_open2(context, codec, nullptr);
    AVFrame* frame = av_frame_alloc();
    AVPacket* packet = av_packet_alloc();
    SwsContext* scale = nullptr;
    std::vector<SwsContext*> bands(8, nullptr);
    while (running_.load()) {
        AssembledFrame next;
        {
            std::unique_lock<std::mutex> guard(lock_);
            wake_.wait_for(guard, std::chrono::milliseconds(200), [this] { return !running_.load() || !frames_.empty(); });
            if (!running_.load()) break;
            if (frames_.empty()) continue;
            next = std::move(frames_.front());
            frames_.pop_front();
            // Frames queued before a loss would decode against a missing picture and come out grey.
            if (waitingKeyframe_ && !next.keyframe) {
                continue;
            }
        }
        if (next.keyframe) {
            avcodec_flush_buffers(context);
        }
        av_new_packet(packet, static_cast<int>(next.payload.size()));
        std::copy(next.payload.begin(), next.payload.end(), packet->data);
        bool failed = avcodec_send_packet(context, packet) < 0;
        av_packet_unref(packet);
        while (!failed && avcodec_receive_frame(context, frame) >= 0) {
            // A picture the decoder had to patch up is grey: skip it and ask for a keyframe.
            if (frame->decode_error_flags != 0 || (frame->flags & AV_FRAME_FLAG_CORRUPT)) {
                failed = true;
                break;
            }
            // Scale straight to the window size, in eight bands at once, so painting is a plain copy.
            const QSize box(targetWidth_.load(), targetHeight_.load());
            const QSize fitted = QSize(frame->width, frame->height).scaled(box, Qt::KeepAspectRatio);
            const int outWidth = std::max(2, fitted.width() & ~1);
            const int outHeight = std::max(2, fitted.height() & ~1);
            QImage image(outWidth, outHeight, QImage::Format_RGB32);
            constexpr int kBands = 8;
            const int band = ((outHeight / kBands) + 2) & ~1;
            std::vector<std::thread> workers;
            const auto format = static_cast<AVPixelFormat>(frame->format);
            for (int index = 0; index < kBands; ++index) {
                const int top = index * band;
                const int rows = std::min(band, outHeight - top);
                if (rows <= 0) break;
                // The source rows that land in this band, rounded to whole chroma rows.
                const int srcTop = (static_cast<long long>(top) * frame->height / outHeight) & ~1;
                const int srcBottom = index == kBands - 1 || top + rows >= outHeight ? frame->height : (static_cast<long long>(top + rows) * frame->height / outHeight) & ~1;
                const int srcRows = srcBottom - srcTop;
                if (srcRows <= 0) continue;
                bands[index] = sws_getCachedContext(bands[index], frame->width, srcRows, format, outWidth, rows, AV_PIX_FMT_BGRA, SWS_BILINEAR, nullptr, nullptr, nullptr);
                if (bands[index] == nullptr) continue;
                const int* bt709 = sws_getCoefficients(SWS_CS_ITU709);
                sws_setColorspaceDetails(bands[index], bt709, 0, bt709, 1, 0, 1 << 16, 1 << 16);
                SwsContext* context = bands[index];
                workers.emplace_back([&image, frame, format, context, top, rows, srcTop, srcRows] {
                    const bool nv12 = format == AV_PIX_FMT_NV12;
                    const std::uint8_t* source[4] = {
                        frame->data[0] + static_cast<std::ptrdiff_t>(srcTop) * frame->linesize[0],
                        frame->data[1] + static_cast<std::ptrdiff_t>(srcTop / 2) * frame->linesize[1],
                        nv12 ? nullptr : frame->data[2] + static_cast<std::ptrdiff_t>(srcTop / 2) * frame->linesize[2],
                        nullptr,
                    };
                    std::uint8_t* target[1] = {image.bits() + static_cast<std::ptrdiff_t>(top) * image.bytesPerLine()};
                    const int strides[1] = {static_cast<int>(image.bytesPerLine())};
                    (void)rows;
                    sws_scale(context, source, frame->linesize, 0, srcRows, target, strides);
                });
            }
            for (auto& worker : workers) worker.join();
            QMetaObject::invokeMethod(this, [this, image, width = next.width, height = next.height] {
                picture_ = image;
                frameWidth_ = width;
                frameHeight_ = height;
                ++frames_count_;
                const std::int64_t now = nowMs();
                if (now - fpsStart_ >= 1000) {
                    setWindowTitle(L::f("%@ · %lld fps", peerName_, qRound(frames_count_ * 1000.0 / (now - fpsStart_))));
                    frames_count_ = 0;
                    fpsStart_ = now;
                }
                update();
            }, Qt::QueuedConnection);
        }
        if (failed) {
            std::lock_guard<std::mutex> guard(lock_);
            waitingKeyframe_ = true;
            frames_.clear();
            requestKeyframe();
        }
    }
    sws_freeContext(scale);
    for (auto* band : bands) sws_freeContext(band);
    av_frame_free(&frame);
    av_packet_free(&packet);
    avcodec_free_context(&context);
}

QRect DesktopViewer::pictureRect() const {
    if (picture_.isNull()) {
        return rect();
    }
    const QSize size = picture_.size().scaled(this->size(), Qt::KeepAspectRatio);
    return QRect(QPoint((width() - size.width()) / 2, (height() - size.height()) / 2), size);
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
    QPainter painter(this);
    painter.fillRect(rect(), Qt::black);
    if (picture_.isNull()) {
        painter.setPen(Qt::white);
        painter.drawText(rect(), Qt::AlignCenter, L::f("Connecting to %@…", peerName_));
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

void DesktopViewer::mouseMoveEvent(QMouseEvent* event) {
    const auto [x, y] = framePoint(event->position());
    sendInput(DesktopKind::MouseMove, x, y, {});
}

void DesktopViewer::mousePressEvent(QMouseEvent* event) {
    const auto [x, y] = framePoint(event->position());
    if (event->button() == Qt::LeftButton || event->button() == Qt::RightButton) {
        sendInput(DesktopKind::MouseButton, x, y, {static_cast<std::uint8_t>(event->button() == Qt::RightButton ? 1 : 0), 1});
    }
}

void DesktopViewer::mouseReleaseEvent(QMouseEvent* event) {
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
