import Foundation
import NexusFileTransfer

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let terminal: [TransferPhase] = [.completed, .rejected, .failed, .cancelled]
let open: [TransferPhase] = [.idle, .requested, .waitingForAcceptance, .accepted, .transferring, .verifying]
for phase in terminal {
    check(phase.isTerminal, "\(phase.rawValue) ends a transfer")
}
for phase in open {
    check(!phase.isTerminal, "\(phase.rawValue) is still in progress")
}

func snapshot(done: Int64, total: Int64, phase: TransferPhase) -> TransferSnapshot {
    TransferSnapshot(
        id: UUID(),
        peerName: "Other",
        direction: .incoming,
        fileName: "note.txt",
        bytesDone: done,
        bytesTotal: total,
        phase: phase,
        speedBytesPerSecond: 0,
        etaSeconds: nil,
        statusText: ""
    )
}

check(snapshot(done: 0, total: 0, phase: .transferring).fraction == 0, "an empty transfer has not started")
check(snapshot(done: 0, total: 0, phase: .completed).fraction == 1, "a completed empty transfer is finished")
check(snapshot(done: 50, total: 100, phase: .transferring).fraction == 0.5, "progress is bytes done over the total")
check(snapshot(done: 150, total: 100, phase: .transferring).fraction == 1, "progress does not pass the end")

let file = IncomingFile(index: 2, filename: "photo.jpg", size: 40, mimeType: "image/jpeg")
check(file.id == 2, "a file in an offer is identified by its index")
let transfer = UUID()
let offer = IncomingOffer(transferId: transfer, peerName: "Mac", peerId: UUID(), files: [file])
check(offer.id == transfer && offer.files == [file], "an incoming offer is the transfer and its files")

print("file transfer tests passed")
