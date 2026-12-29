#pragma once

#include <QElapsedTimer>
#include <QProcess>
#include <QTemporaryFile>

#include <array>
#include <deque>

namespace nexus {

class TransferChime {
public:
    enum Cue { Sending, Sent, Receiving, Received };

    TransferChime();
    ~TransferChime();
    void play(Cue cue);

private:
    void playNext();

    QTemporaryFile wave_;
    QProcess player_;
    QElapsedTimer clock_;
    std::array<qint64, 4> last_{{-350, -350, -350, -350}};
    std::deque<Cue> pending_;
};

} // namespace nexus
