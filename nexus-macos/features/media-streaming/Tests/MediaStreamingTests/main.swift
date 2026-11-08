import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusMediaStreaming

check(PCMPack.int16(1) == 32767 && PCMPack.int16(-2) == -32767 && PCMPack.int16(0) == 0, "samples are clipped and scaled")
let data = PCMPack.interleave([[0.5, -0.5], [1, 0]])
let values = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Int16(littleEndian: $0) }
check(values == [16384, 32767, -16384, 0], "two channels interleave left, right")
check(PCMPack.interleave([]).isEmpty, "no channels give no bytes")
check(SystemSoundCapture.sampleRate == 48_000 && SystemSoundCapture.channels == 2, "the stream is 48 kHz stereo, as the core accepts")
let back = PCMUnpack.planes(data, channels: 2)
check(back.count == 2 && back[0] == [0.5, -0.5] && back[1] == [Float(32767) / 32768, 0], "phone sound unpacks into left and right planes")
check(PCMUnpack.planes(Data(), channels: 2).allSatisfy(\.isEmpty), "no bytes give no frames")
print("media streaming tests passed")
