#include "TransferChime.hpp"

#include <QDataStream>

#include <algorithm>
#include <cmath>
#include <vector>

namespace nexus {
namespace {

QByteArray wave(TransferChime::Cue cue) {
    // Match the short notification sounds used by the other Nexus apps.
    constexpr std::array frequencies{523, 659, 392, 330};
    constexpr int rate = 48000;
    constexpr int length = rate * 24 / 100;
    constexpr int gap = rate * 15 / 100;
    constexpr double tau = 6.283185307179586;
    const bool doubleTap = cue == TransferChime::Sent || cue == TransferChime::Received;
    std::vector<double> samples(length + (doubleTap ? gap : 0));
    for (int tap = 0; tap < (doubleTap ? 2 : 1); ++tap) {
        const double level = tap == 0 ? 0.92 : 0.62;
        for (int index = 0; index < length; ++index) {
            const double time = static_cast<double>(index) / rate;
            const double phase = tau * frequencies[cue] * time;
            const double body = std::sin(phase) * std::exp(-16 * time);
            const double click = std::sin(2.5 * phase) * std::exp(-46 * time);
            samples[tap * gap + index] += level * (body + 0.28 * click);
        }
    }

    QByteArray result;
    QDataStream out(&result, QIODevice::WriteOnly);
    out.setByteOrder(QDataStream::LittleEndian);
    const auto bytes = static_cast<quint32>(samples.size() * sizeof(qint16));
    out.writeRawData("RIFF", 4);
    out << quint32(36 + bytes);
    out.writeRawData("WAVEfmt ", 8);
    out << quint32(16) << quint16(1) << quint16(1) << quint32(rate)
        << quint32(rate * 2) << quint16(2) << quint16(16);
    out.writeRawData("data", 4);
    out << bytes;
    for (double sample : samples) {
        out << static_cast<qint16>(32000 * std::clamp(sample, -1.0, 1.0));
    }
    return result;
}

} // namespace

TransferChime::TransferChime() {
    clock_.start();
    player_.setStandardErrorFile(QProcess::nullDevice());
    QObject::connect(&player_, &QProcess::finished, &player_, [this] { playNext(); });
    QObject::connect(&player_, &QProcess::errorOccurred, &player_, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) pending_.clear();
    });
}

TransferChime::~TransferChime() {
    player_.disconnect(&player_);
    if (player_.state() != QProcess::NotRunning) {
        player_.kill();
        player_.waitForFinished(1000);
    }
}

void TransferChime::play(Cue cue) {
    const auto now = clock_.elapsed();
    if (now - last_[cue] < 350 || std::find(pending_.begin(), pending_.end(), cue) != pending_.end()) {
        return;
    }
    last_[cue] = now;
    pending_.push_back(cue);
    if (player_.state() == QProcess::NotRunning) playNext();
}

void TransferChime::playNext() {
    if (pending_.empty()) return;
    const auto data = wave(pending_.front());
    pending_.pop_front();
    if (!wave_.open() || !wave_.resize(0) || wave_.write(data) != data.size() || !wave_.flush()) {
        wave_.close();
        pending_.clear();
        return;
    }
    wave_.close();
    player_.start("pw-play", {"--media-role", "Notification", wave_.fileName()});
}

} // namespace nexus
