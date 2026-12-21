package nexus.android.display

import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build

/** The actual HEVC limits differ from the panel's native size on some tablets. */
internal object DisplayDecoders {
    private const val MIME = MediaFormat.MIMETYPE_VIDEO_HEVC

    fun available(): List<MediaCodecInfo> = runCatching {
        MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { codec ->
            !codec.isEncoder && (Build.VERSION.SDK_INT < 29 || !codec.isAlias) &&
                codec.supportedTypes.any { it.equals(MIME, ignoreCase = true) }
        }.sortedByDescending(::hardware)
    }.getOrDefault(emptyList())

    fun hardware(codec: MediaCodecInfo): Boolean = if (Build.VERSION.SDK_INT >= 29) codec.isHardwareAccelerated else
        !codec.name.startsWith("OMX.google.") && !codec.name.startsWith("c2.android.")

    fun supports(codec: MediaCodecInfo, width: Int, height: Int): Boolean = runCatching {
        codec.getCapabilitiesForType(MIME).videoCapabilities?.isSizeSupported(width, height) == true
    }.getOrDefault(false)

    fun maxRate(codec: MediaCodecInfo, width: Int, height: Int): Int = runCatching {
        codec.getCapabilitiesForType(MIME).videoCapabilities?.getSupportedFrameRatesFor(width, height)?.upper?.toInt()?.coerceIn(1, 120) ?: 60
    }.getOrDefault(60)

    /** Prefer a monitor that the hardware can decode at native aspect ratio before using software. */
    fun virtualSize(width: Int, height: Int): Pair<Int, Int> {
        val all = available()
        val accelerated = all.filter(::hardware)
        return DisplayPlan.compatibleSize(width, height) { w, h -> accelerated.any { supports(it, w, h) } }
            ?: DisplayPlan.compatibleSize(width, height) { w, h -> all.any { supports(it, w, h) } }
            ?: DisplayPlan.size(width, height)
    }
}
