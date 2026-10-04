import CryptoKit
import Foundation

enum FileTransferSession {
    static func send(
        files urls: [URL],
        peerName: String,
        link: TransferLink,
        cancel: CancelFlag,
        progress: @escaping (TransferSnapshot) -> Void
    ) async throws {
        let files = try PreparedFile.prepare(urls)
        let transferId = UUID()
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        var machine = TransferStateMachine()
        var reporter = ProgressReporter(
            transferId: transferId,
            peerName: peerName,
            direction: .outgoing,
            fileName: files.first?.filename ?? "file",
            bytesTotal: total,
            onUpdate: progress
        )
        do {
            try check(cancel)
            try machine.apply(.request)
            ndLog(.transfer, "Starting file transfer")
            reporter.phase = machine.phase
            reporter.statusText = "Hashing"
            reporter.emit()
            let request = TransferRequestMessage(
                transferId: transferId.uuidString.lowercased(),
                fileCount: files.count,
                totalBytes: total
            )
            try await link.send(.transferRequest(request))
            for (index, file) in files.enumerated() {
                let metadata = FileMetadataMessage(
                    transferId: transferId.uuidString.lowercased(),
                    fileIndex: index,
                    filename: file.filename,
                    size: file.size,
                    mimeType: file.mimeType,
                    sha256: Hex.encode(file.sha256),
                    kind: "file"
                )
                try await link.send(.fileMetadata(metadata))
            }
            try machine.apply(.metadataReady)
            reporter.phase = machine.phase
            reporter.statusText = "Waiting for acceptance"
            reporter.emit()
            let decision = try await link.receive(timeout: Timeouts.accept)
            switch decision {
            case .transferAccept:
                try machine.apply(.accept)
            case .transferReject:
                try machine.apply(.reject)
                reporter.phase = machine.phase
                reporter.statusText = "Declined"
                reporter.emit()
                throw NearbyError.rejected
            case .cancel:
                try machine.apply(.cancel)
                throw NearbyError.cancelled
            case .error(let error):
                try machine.apply(.fail)
                throw NearbyError.protocolViolation(error.message)
            default:
                throw NearbyError.protocolViolation("Expected transfer decision")
            }
            try machine.apply(.startBytes)
            reporter.phase = machine.phase
            reporter.statusText = "Transferring"
            var sent: Int64 = 0
            for (index, file) in files.enumerated() {
                try check(cancel)
                reporter.fileName = file.filename
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                var offset: UInt64 = 0
                while offset < UInt64(file.size) {
                    try check(cancel)
                    let chunk = try handle.read(upToCount: ProtocolConstants.maxChunkData) ?? Data()
                    if chunk.isEmpty { break }
                    try await link.send(.fileChunk(FileChunk(
                        transferId: transferId,
                        fileIndex: UInt32(index),
                        offset: offset,
                        data: chunk
                    )))
                    offset += UInt64(chunk.count)
                    sent += Int64(chunk.count)
                    reporter.bytesDone = sent
                    reporter.emit()
                }
                guard Int64(offset) == file.size else { throw NearbyError.sizeMismatch }
            }
            try machine.apply(.bytesFinished)
            reporter.phase = machine.phase
            reporter.statusText = "Verifying"
            reporter.emit()
            try await link.send(.transferComplete(TransferCompleteMessage(transferId: transferId.uuidString.lowercased())))
            let finished = try await link.receive(timeout: Timeouts.verify)
            switch finished {
            case .transferComplete:
                try machine.apply(.hashOk)
                reporter.phase = .completed
                reporter.bytesDone = total
                reporter.statusText = "Completed"
                reporter.emit()
                ndLog(.transfer, "Completed")
            case .error(let error):
                if error.code == "hash_mismatch" {
                    try machine.apply(.hashFailed)
                    throw NearbyError.hashMismatch
                }
                try machine.apply(.fail)
                throw NearbyError.protocolViolation(error.message)
            case .cancel:
                try machine.apply(.cancel)
                throw NearbyError.cancelled
            default:
                throw NearbyError.protocolViolation("Expected TRANSFER_COMPLETE")
            }
        } catch {
            try? await fail(error, transferId: transferId, link: link, machine: &machine, reporter: &reporter, cancel: cancel)
            throw error
        }
    }

    static func receive(
        link: TransferLink,
        peer: VerifiedPeer,
        cancel: CancelFlag,
        progress: @escaping (TransferSnapshot) -> Void,
        offer: (IncomingOffer) async -> IncomingDecision
    ) async throws {
        let first = try await link.receive(timeout: Timeouts.accept)
        guard case .transferRequest(let request) = first else {
            throw NearbyError.protocolViolation("Expected TRANSFER_REQUEST")
        }
        guard let transferId = UUID(uuidString: request.transferId) else {
            throw NearbyError.protocolViolation("Bad transfer id")
        }
        guard request.fileCount > 0, request.fileCount <= ProtocolConstants.maxFilesPerTransfer else {
            throw NearbyError.unsupported("Too many files")
        }
        guard request.totalBytes >= 0, request.totalBytes <= ProtocolConstants.maxFileBytes else {
            throw NearbyError.unsupported("Transfer is too large")
        }
        var machine = TransferStateMachine()
        try machine.apply(.request)
        var metadata: [FileMetadataMessage] = []
        while metadata.count < request.fileCount {
            let message = try await link.receive(timeout: Timeouts.accept)
            if case .cancel = message {
                throw NearbyError.cancelled
            }
            guard case .fileMetadata(let item) = message else {
                throw NearbyError.protocolViolation("Expected FILE_METADATA")
            }
            try TransferValidator.validate(item, transferId: transferId, expectedIndex: metadata.count)
            metadata.append(item)
        }
        let summed = metadata.reduce(Int64(0)) { $0 + $1.size }
        guard summed == request.totalBytes else {
            throw NearbyError.sizeMismatch
        }
        try machine.apply(.metadataReady)
        let incoming = IncomingOffer(
            transferId: transferId,
            peerName: peer.deviceName,
            peerId: peer.deviceId,
            files: metadata.map {
                IncomingFile(index: $0.fileIndex, filename: $0.filename, size: $0.size, mimeType: $0.mimeType)
            }
        )
        var reporter = ProgressReporter(
            transferId: transferId,
            peerName: peer.deviceName,
            direction: .incoming,
            fileName: metadata.first?.filename ?? "file",
            bytesTotal: request.totalBytes,
            onUpdate: progress
        )
        reporter.phase = machine.phase
        reporter.statusText = "Waiting for acceptance"
        reporter.emit()
        let decision = await offer(incoming)
        guard decision.accepted else {
            try machine.apply(.reject)
            try await link.send(.transferReject(TransferDecisionMessage(transferId: request.transferId)))
            reporter.phase = .rejected
            reporter.statusText = "Declined"
            reporter.emit()
            return
        }
        let directory = decision.directory ?? downloadsDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let accessing = directory.startAccessingSecurityScopedResource()
        defer { if accessing { directory.stopAccessingSecurityScopedResource() } }
        try machine.apply(.accept)
        try await link.send(.transferAccept(TransferDecisionMessage(transferId: request.transferId)))
        try machine.apply(.startBytes)
        reporter.phase = machine.phase
        reporter.statusText = "Transferring"
        ndLog(.transfer, "Starting file transfer")
        var partials: [URL] = []
        var succeeded = false
        defer { if !succeeded { PartialFiles.remove(partials) } }
        do {
            var receivedTotal: Int64 = 0
            for item in metadata {
                try check(cancel)
                reporter.fileName = item.filename
                let partial = PartialFiles.make(directory: directory, transferId: transferId, index: item.fileIndex)
                partials.append(partial)
                FileManager.default.createFile(atPath: partial.path, contents: nil)
                let handle = try FileHandle(forWritingTo: partial)
                defer { try? handle.close() }
                var hasher = SHA256()
                var received: UInt64 = 0
                while received < UInt64(item.size) {
                    let message = try await link.receive(timeout: Timeouts.stall)
                    if case .cancel = message { throw NearbyError.cancelled }
                    guard case .fileChunk(let chunk) = message else {
                        throw NearbyError.protocolViolation("Expected FILE_CHUNK")
                    }
                    guard chunk.transferId == transferId, chunk.fileIndex == UInt32(item.fileIndex) else {
                        throw NearbyError.protocolViolation("Unexpected chunk")
                    }
                    guard chunk.offset == received else { throw NearbyError.sizeMismatch }
                    let next = received + UInt64(chunk.data.count)
                    guard next <= UInt64(item.size) else { throw NearbyError.sizeMismatch }
                    try handle.write(contentsOf: chunk.data)
                    hasher.update(data: chunk.data)
                    received = next
                    receivedTotal += Int64(chunk.data.count)
                    reporter.bytesDone = receivedTotal
                    reporter.emit()
                }
                let digest = Data(hasher.finalize())
                guard Hex.encode(digest) == item.sha256.lowercased() else {
                    throw NearbyError.hashMismatch
                }
            }
            let done = try await link.receive(timeout: Timeouts.verify)
            if case .cancel = done { throw NearbyError.cancelled }
            guard case .transferComplete = done else {
                throw NearbyError.protocolViolation("Expected TRANSFER_COMPLETE")
            }
            try machine.apply(.bytesFinished)
            reporter.phase = machine.phase
            reporter.statusText = "Verifying"
            reporter.emit()
            for item in metadata {
                let partial = PartialFiles.make(directory: directory, transferId: transferId, index: item.fileIndex)
                let destination = try FilenameSanitizer.destination(directory: directory, filename: item.filename)
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: partial, to: destination)
            }
            partials.removeAll()
            try machine.apply(.hashOk)
            try await link.send(.transferComplete(TransferCompleteMessage(transferId: request.transferId)))
            reporter.phase = .completed
            reporter.bytesDone = request.totalBytes
            reporter.statusText = "Completed"
            reporter.emit()
            ndLog(.transfer, "Completed")
            succeeded = true
        } catch {
            try? await fail(error, transferId: transferId, link: link, machine: &machine, reporter: &reporter, cancel: cancel)
            throw error
        }
    }

    private static func check(_ flag: CancelFlag) throws {
        if flag.isCancelled { throw NearbyError.cancelled }
    }

    private static func fail(
        _ error: Error,
        transferId: UUID,
        link: TransferLink,
        machine: inout TransferStateMachine,
        reporter: inout ProgressReporter,
        cancel: CancelFlag
    ) async throws {
        if let nearby = error as? NearbyError, nearby == .rejected {
            return
        }
        let cancelled = cancel.isCancelled || (error as? NearbyError) == .cancelled
        if cancelled {
            if !machine.phase.isTerminal {
                try? machine.apply(.cancel)
            }
            try? await link.send(.cancel(CancelMessage(transferId: transferId.uuidString.lowercased(), reason: "user")))
            reporter.phase = .cancelled
            reporter.statusText = "Cancelled"
            reporter.emit()
            ndLog(.transfer, "Cancelled")
            return
        }
        if !machine.phase.isTerminal {
            try? machine.apply(.fail)
        }
        if let nearby = error as? NearbyError, nearby != .rejected {
            try? await link.send(.error(ErrorMessage(code: code(for: nearby), message: nearby.description, transferId: transferId)))
        }
        reporter.phase = .failed
        reporter.statusText = "Failed"
        reporter.emit()
        ndLog(.error, "Transfer failed: \(error)")
    }

    private static func code(for error: NearbyError) -> String {
        switch error {
        case .hashMismatch: return "hash_mismatch"
        case .sizeMismatch: return "size_mismatch"
        case .invalidFilename: return "invalid_name"
        case .timeout: return "timeout"
        case .busy: return "busy"
        case .unsupported: return "unsupported"
        case .cancelled: return "transfer_cancelled"
        default: return "protocol"
        }
    }

    private static func downloadsDirectory() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Downloads", isDirectory: true)
    }
}

enum PartialFiles {
    static func make(directory: URL, transferId: UUID, index: Int) -> URL {
        directory.appendingPathComponent(".\(transferId.uuidString.lowercased()).\(index).partial")
    }

    static func remove(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

struct ProgressReporter {
    var transferId: UUID
    var peerName: String
    var direction: TransferDirection
    var fileName: String
    var bytesTotal: Int64
    var bytesDone: Int64 = 0
    var phase: TransferPhase = .idle
    var statusText: String = "Connecting"
    var onUpdate: (TransferSnapshot) -> Void
    private var speed = SpeedEstimator()
    private var lastLoggedPercent = -1

    mutating func emit() {
        let rate = speed.mark(bytes: bytesDone)
        let remaining = bytesTotal - bytesDone
        let eta = rate > 1 && remaining > 0 ? Double(remaining) / rate : nil
        onUpdate(TransferSnapshot(
            id: transferId,
            peerName: peerName,
            direction: direction,
            fileName: fileName,
            bytesDone: bytesDone,
            bytesTotal: bytesTotal,
            phase: phase,
            speedBytesPerSecond: rate,
            etaSeconds: eta,
            statusText: statusText
        ))
        guard bytesTotal > 0 else { return }
        let percent = Int((bytesDone * 100) / bytesTotal)
        if percent != lastLoggedPercent {
            lastLoggedPercent = percent
            ndLog(.transfer, "\(ByteFormat.format(bytesDone)) / \(ByteFormat.format(bytesTotal))")
        }
    }
}
