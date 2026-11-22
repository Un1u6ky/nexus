package nexus.android.find

/**
 * Find packets that devices nearby write over Bluetooth, put together from their pieces. Anyone in range can write
 * before any pairing, and the core checks the packet only once it is whole, so this keeps at most one packet's
 * bytes per sender and a few senders. Before, an offset far past the packet or a stream of new addresses grew the
 * buffer without end, and the Bluetooth thread and the main thread changed it at the same time.
 */
class FindWrites(private val size: Int = PACKET, private val senders: Int = SENDERS) {
    sealed class Outcome {
        /** Past the packet, or a gap before it: the write is refused and the sender starts again. */
        object Refused : Outcome()
        object Waiting : Outcome()
        class Packet(val bytes: ByteArray) : Outcome()
    }

    private val partial = LinkedHashMap<String, ByteArray>()

    @Synchronized
    fun write(sender: String, offset: Int, value: ByteArray, prepared: Boolean): Outcome {
        val previous = if (offset == 0) ByteArray(0) else partial[sender] ?: ByteArray(0)
        if (offset < 0 || offset > previous.size || offset + value.size > size) {
            partial.remove(sender)
            return Outcome.Refused
        }
        val merged = ByteArray(maxOf(previous.size, offset + value.size))
        previous.copyInto(merged)
        value.copyInto(merged, offset)
        if (!prepared && merged.size == size) {
            partial.remove(sender)
            return Outcome.Packet(merged)
        }
        partial.remove(sender)
        partial[sender] = merged
        while (partial.size > senders) partial.remove(partial.keys.first())
        return Outcome.Waiting
    }

    /** The end of a long (prepared) write. A whole packet comes back when the sender asked to apply it. */
    @Synchronized
    fun execute(sender: String, apply: Boolean): ByteArray? {
        val packet = partial.remove(sender) ?: return null
        return if (apply && packet.size == size) packet else null
    }

    @Synchronized
    fun forget(sender: String) {
        partial.remove(sender)
    }

    @Synchronized
    fun clear() {
        partial.clear()
    }

    @Synchronized
    fun waiting(): Int = partial.size

    companion object {
        const val PACKET = 155
        const val SENDERS = 8
    }
}
