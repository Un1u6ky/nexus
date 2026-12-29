package nexus.android.core

import java.util.UUID

const val TRUST_UNKNOWN = 0
const val TRUST_TRUSTED = 1
const val TRUST_BLOCKED = 2

const val NEARBY_LAN = 1
const val NEARBY_BLUETOOTH = 2

data class NexusDevice(
    val id: UUID,
    val name: String,
    val platform: String,
    val host: String,
    val port: Int,
    val fingerprint: String,
    val capabilities: List<String>,
    val trust: Int,
    val online: Boolean,
    val bluetooth: Boolean,
    val lan: Boolean,
    val direct: Boolean = false,
) {
    val canSendFiles: Boolean
        get() {
            val files = capabilities.isEmpty() || capabilities.contains("file-transfer")
            val nearby = trust == TRUST_TRUSTED && bluetooth && !lan && !direct &&
                android.os.Build.VERSION.SDK_INT >= 29
            return files && trust != TRUST_BLOCKED && online && (nearby || (host.isNotEmpty() && port != 0))
        }

    /** An unconfirmed device can be confirmed in a shared network or, without one, over Bluetooth. */
    val canConfirm: Boolean
        get() = online && trust == TRUST_UNKNOWN &&
            (canSendFiles || (bluetooth && android.os.Build.VERSION.SDK_INT >= 29))
}

data class TrustedDevice(
    val id: UUID,
    val name: String,
    val fingerprint: String,
    val trust: Int,
    val platform: String,
)

data class NexusIdentity(val id: UUID, val name: String, val fingerprint: String)

/** Route and measured quality for one device. rttMs is -1 until a ping over an open session succeeds. */
data class ConnectionQuality(
    val route: NexusClient.DirectPlan,
    val direct: Boolean,
    val lan: Boolean,
    val bluetooth: Boolean,
    val online: Boolean,
    val session: Boolean,
    val rttMs: Int,
    val resumes: Int,
    val resumeFailures: Int,
)

sealed class NexusEvent {
    data class DeviceFound(val id: UUID, val name: String, val platform: String) : NexusEvent()
    data class DeviceLost(val id: UUID) : NexusEvent()
    /** Another device asks to pair. code is the six digits its screen shows too. */
    data class PairingRequested(val id: UUID, val name: String, val platform: String, val fingerprint: String, val code: String = "") : NexusEvent()
    /** This phone asked to pair: show code until the pairing completes or is rejected. */
    data class PairingCode(val id: UUID, val name: String, val platform: String, val code: String) : NexusEvent()
    data class PairingCompleted(val id: UUID) : NexusEvent()
    /** A pairing ended without trust. Hide the code. */
    data class PairingRejected(val id: UUID) : NexusEvent()
    data class TrustChanged(val id: UUID, val message: String) : NexusEvent()
    /** peerName is the sender's own name: a device never confirmed here may not be in the list. */
    data class TransferRequested(val device: UUID, val transfer: UUID, val name: String, val bytes: Long, val peerName: String = "") : NexusEvent()
    data class TransferProgress(val transfer: UUID, val device: UUID, val name: String, val done: Long, val total: Long, val speed: Long, val eta: Long) : NexusEvent()
    /** paths is where a received transfer was saved inside Nexus, one per top-level file or folder. Empty for a sent one. */
    data class TransferCompleted(val transfer: UUID, val sha: String, val paths: List<String> = emptyList()) : NexusEvent()
    data class TransferFailed(val transfer: UUID, val message: String) : NexusEvent()
    data class TransferCancelled(val transfer: UUID) : NexusEvent()
    data class Clipboard(val device: UUID, val text: String) : NexusEvent()
    data class ClipboardImage(val device: UUID, val path: String) : NexusEvent()
    /** A Find device packet came over the LAN. Open it like one from Bluetooth. */
    class Find(val device: UUID, val packet: ByteArray) : NexusEvent()
    data class DeviceStatusRequested(val device: UUID) : NexusEvent()
    data class DeviceStatus(val device: UUID, val model: String, val system: String, val state: String, val percent: Int) : NexusEvent()
    /** A feature message from a trusted device. feature is its name, json the message the core already checked. */
    data class Feature(val device: UUID, val feature: String, val json: String) : NexusEvent()
    data class Error(val message: String) : NexusEvent()
    data object Other : NexusEvent()
}

sealed class NexusMedia {
    data class Opened(val device: UUID?, val video: Boolean, val audio: Boolean, val maxWidth: Int, val maxHeight: Int, val maxFps: Int) : NexusMedia()
    data object Stopped : NexusMedia()
    data object KeyframeWanted : NexusMedia()
    /** A computer starts playing its sound on this phone. */
    data class StreamOpened(val device: UUID?, val sampleRate: Int, val channels: Int) : NexusMedia()
    class StreamAudio(val timestampUs: Long, val bytes: ByteArray) : NexusMedia()
    data class StreamStopped(val reason: String) : NexusMedia()
    data object Other : NexusMedia()
}

fun uuidBytes(id: UUID): ByteArray {
    val out = ByteArray(16)
    val hi = id.mostSignificantBits
    val lo = id.leastSignificantBits
    for (index in 0 until 8) {
        out[index] = (hi ushr (56 - 8 * index)).toByte()
        out[8 + index] = (lo ushr (56 - 8 * index)).toByte()
    }
    return out
}

fun uuidOf(bytes: ByteArray): UUID {
    var hi = 0L
    var lo = 0L
    for (index in 0 until 8) {
        hi = (hi shl 8) or (bytes[index].toLong() and 0xff)
        lo = (lo shl 8) or (bytes[8 + index].toLong() and 0xff)
    }
    return UUID(hi, lo)
}
