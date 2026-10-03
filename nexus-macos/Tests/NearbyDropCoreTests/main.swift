import Foundation

@main
struct NearbyDropTestRunner {
    static func main() async {
        let tests: [(String, () async throws -> Void)] = [
            ("roundTripAndSplitReads", { try FrameCodecTests().roundTripAndSplitReads() }),
            ("twoFramesInOneBuffer", { try FrameCodecTests().twoFramesInOneBuffer() }),
            ("badMagic", { try FrameCodecTests().badMagic() }),
            ("unsupportedVersion", { try FrameCodecTests().unsupportedVersion() }),
            ("oversizedControlPayload", { try FrameCodecTests().oversizedControlPayload() }),
            ("fileChunkRoundTrip", { try FrameCodecTests().fileChunkRoundTrip() }),
            ("uuidWireRoundTrip", { try FrameCodecTests().uuidWireRoundTrip() }),
            ("incompleteFrameWaits", { try FrameCodecTests().incompleteFrameWaits() }),
            ("signVerifyAndPublicExportOmitsPrivateKey", { try IdentityTests().signVerifyAndPublicExportOmitsPrivateKey() }),
            ("tamperedNameFailsVerification", { try IdentityTests().tamperedNameFailsVerification() }),
            ("certificateParsesAndMatchesKey", { try IdentityTests().certificateParsesAndMatchesKey() }),
            ("pairingSignatures", { try IdentityTests().pairingSignatures() }),
            ("trustIsBoundToKeyNotName", { try PairingTests().trustIsBoundToKeyNotName() }),
            ("transportSelectorPrefersLAN", { try PairingTests().transportSelectorPrefersLAN() }),
            ("streamingHashMatchesFullBuffer", { try FileTransferTests().streamingHashMatchesFullBuffer() }),
            ("filenameSanitizerRejectsTraversalAndReservedNames", { try FileTransferTests().filenameSanitizerRejectsTraversalAndReservedNames() }),
            ("transferStateMachine", { try FileTransferTests().transferStateMachine() }),
            ("metadataRejectsFoldersAndTraversal", { try FileTransferTests().metadataRejectsFoldersAndTraversal() }),
            ("localhostTransfer", { try await IntegrationTests().localhostTransfer() }),
        ]
        var failed = 0
        for (name, test) in tests {
            do {
                try await test()
                print("PASS \(name)")
            } catch {
                failed += 1
                print("FAIL \(name): \(error)")
            }
        }
        print("\(tests.count - failed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }
}
