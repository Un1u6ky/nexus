// The window can close while a thread still sends: the core stays alive for that thread, and no event reaches
// the Session that is gone. Built with ASan (NEXUS_SANITIZE) this also catches a use after free.
#include "Session.hpp"

#include "nexus.h"

#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QTemporaryDir>

#include <atomic>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <thread>

using namespace nexus;

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

NexusCore* peerCore = nullptr;

// The person at the other computer allows the pairing too.
void peerEvents(const NexusEvent* event, void*) {
    if (event != nullptr && event->kind == NEXUS_EVENT_PAIRING_REQUESTED) {
        const NexusUuid device = event->device_id;
        std::thread([device] { nexus_decide_pairing(peerCore, &device, 1); }).detach();
    }
}

void pump(int ms) {
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < ms) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
    }
}

}

int main(int argc, char** argv) {
    QTemporaryDir root;
    // Nothing of this test goes to the user's keyring or folders: no session bus, its own home.
    qputenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent");
    qputenv("HOME", root.path().toUtf8());
    qputenv("XDG_DATA_HOME", (root.path() + "/data").toUtf8());
    qputenv("XDG_CONFIG_HOME", (root.path() + "/config").toUtf8());
    QCoreApplication app(argc, argv);

    // The other computer: accepts pairing and files on its own, loopback only.
    const std::string peerData = (root.path() + "/peer").toStdString();
    QDir().mkpath(QString::fromStdString(peerData + "/in"));
    NexusCore* peer = nexus_core_create(peerData.c_str(), "Peer", (peerData + "/in").c_str(), 0, 1, 1);
    expect(peer != nullptr, "the peer core starts");
    peerCore = peer;
    nexus_set_event_callback(peer, peerEvents, nullptr);
    std::uint16_t port = 0;
    expect(nexus_core_start(peer, &port).status == NEXUS_OK && port != 0, "the peer listens");

    auto* session = new Session;
    session->start();
    std::shared_ptr<Core> core = session->sharedCore();
    expect(core && core->raw() != nullptr, "the session's core is up");
    std::atomic<int> events{0};
    QObject::connect(session, &Session::changed, [&events] { events.fetch_add(1); });

    // The window answers the pairing question; here the test does. connect waits for that answer, so it runs
    // on a thread while this one delivers the Session's events.
    QObject::connect(session, &Session::pairingRequested, [session](const QString& id) { session->answerPairing(id, true); });
    NexusUuid peerId{};
    std::atomic<int> connected{-1};
    std::thread connecting([raw = core->raw(), port, &peerId, &connected] {
        const NexusResult result = nexus_connect(raw, "127.0.0.1", port, &peerId);
        nexus_string_free(result.message);
        connected = result.status;
    });
    QElapsedTimer pairing;
    pairing.start();
    while (connected.load() < 0 && pairing.elapsed() < 15000) {
        pump(20);
    }
    connecting.join();
    expect(connected.load() == NEXUS_OK, "the session pairs with the peer");

    const std::string big = (root.path() + "/big.bin").toStdString();
    {
        std::ofstream file(big, std::ios::binary);
        std::string chunk(1 << 20, 'n');
        for (int index = 0; index < 512; ++index) {
            file.write(chunk.data(), static_cast<std::streamsize>(chunk.size()));
        }
    }

    // As FindPage, ClipboardPage, and the pointer do: the thread holds the core, not the Session.
    std::atomic<bool> finished{false};
    std::atomic<int> result{-1};
    std::thread sender([core, peerId, big, &finished, &result]() mutable {
        char* sha = nullptr;
        const NexusResult sent = nexus_send_file(core->raw(), &peerId, big.c_str(), &sha);
        nexus_string_free(sent.message);
        result = sent.status;
        nexus_string_free(sha);
        core.reset();
        finished = true;
    });
    core.reset();

    pump(300);
    expect(!finished.load(), "the send is still running when the window goes");
    delete session;
    // Events the core sends now must not reach the Session that is gone.
    pump(500);
    QElapsedTimer waited;
    waited.start();
    while (!finished.load() && waited.elapsed() < 60000) {
        pump(50);
    }
    sender.join();
    expect(finished.load(), "the send ends");
    expect(result.load() == NEXUS_OK, "the file still arrives after the window closed");
    pump(300);

    nexus_set_event_callback(peer, nullptr, nullptr);
    nexus_core_destroy(peer);
    std::cout << checks << " checks passed\n";
    return 0;
}
