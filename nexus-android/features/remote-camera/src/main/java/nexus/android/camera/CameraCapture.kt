package nexus.android.camera

import android.content.Context
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Range
import android.view.Surface
import java.io.ByteArrayOutputStream

class CameraCapture(
    context: Context,
    private val send: (flags: Int, timestampUs: Long, bytes: ByteArray) -> Unit,
    private val ready: (width: Int, height: Int, fps: Int) -> Unit,
    private val failed: (String) -> Unit,
) {
    private val manager = context.getSystemService(CameraManager::class.java)
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var pump: CameraPump? = null
    private var codec: MediaCodec? = null
    private var encoderSurface: Surface? = null
    private var header = ByteArray(0)
    private var frames = 0
    private var interval = 1
    @Volatile private var running = false

    fun start(maxWidth: Int, maxHeight: Int, maxFps: Int) {
        if (running) return
        running = true
        val worker = HandlerThread("nexus-camera")
        worker.start()
        thread = worker
        val loop = Handler(worker.looper)
        handler = loop
        loop.post { open(maxWidth, maxHeight, maxFps) }
    }

    fun stop() {
        running = false
        handler?.post {
            session?.close()
            device?.close()
            pump?.close()
            runCatching { codec?.stop() }
            codec?.release()
            session = null
            device = null
            pump = null
            encoderSurface = null
            codec = null
        }
        thread?.quitSafely()
        thread = null
    }

    private fun open(maxWidth: Int, maxHeight: Int, maxFps: Int) {
        val cameras = manager ?: run {
            failed("This phone has no camera.")
            return
        }
        val loop = handler ?: return
        try {
            val id = cameraId(cameras) ?: run {
                failed("This phone has no camera.")
                return
            }
            val characteristics = cameras.getCameraCharacteristics(id)
            val facing = characteristics.get(CameraCharacteristics.LENS_FACING)
            val mirror = facing == CameraCharacteristics.LENS_FACING_FRONT
            val sensor = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            val (capW, capH) = CameraFrame.caps(maxWidth, maxHeight)
            val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val sizes = map?.getOutputSizes(SurfaceTexture::class.java)?.map { it.width to it.height } ?: listOf(1280 to 720)
            val (width, height) = CameraFrame.choose(sizes, capW, capH)
            val (outW, outH) = CameraFrame.outputSize(width, height, sensor)
            val ranges = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
                ?.map { it.lower to it.upper }
                .orEmpty()
            val fps = CameraFrame.reportedFps(ranges, maxFps)
            interval = maxOf(fps * 2, 1)
            val encoder = startEncoder(outW, outH, fps)
            val surface = encoder.createInputSurface()
            encoderSurface = surface
            encoder.start()
            codec = encoder
            val drawer = CameraPump(width, height, outW, outH, sensor, mirror)
            if (!drawer.open(surface, loop) { onFrame(encoder) }) {
                drawer.close()
                surface.release()
                encoderSurface = null
                codec = null
                runCatching { encoder.stop() }
                encoder.release()
                failed("The camera could not start.")
                return
            }
            pump = drawer
            val preview = drawer.input ?: run {
                failed("The camera could not start.")
                return
            }
            cameras.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    device = camera
                    camera.createCaptureSession(listOf(preview), object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(capture: CameraCaptureSession) {
                            session = capture
                            val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                            request.addTarget(preview)
                            CameraFrame.controlRange(ranges, fps)?.let { range ->
                                request.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(range.first, range.second))
                            }
                            capture.setRepeatingRequest(request.build(), null, loop)
                            ready(outW, outH, fps)
                        }

                        override fun onConfigureFailed(capture: CameraCaptureSession) {
                            failed("The camera could not start.")
                        }
                    }, loop)
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    failed("The camera could not start.")
                }
            }, loop)
        } catch (error: Exception) {
            pump?.close()
            pump = null
            val encoder = codec
            codec = null
            encoderSurface = null
            if (encoder != null) {
                runCatching { encoder.stop() }
                encoder.release()
            }
            failed(error.message ?: "The camera could not start.")
        }
    }

    private fun cameraId(cameras: CameraManager): String? {
        val ids = cameras.cameraIdList
        return ids.firstOrNull {
            cameras.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_FRONT
        } ?: ids.firstOrNull()
    }

    private fun startEncoder(width: Int, height: Int, fps: Int): MediaCodec {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
        format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        format.setInteger(MediaFormat.KEY_BIT_RATE, if (maxOf(width, height) >= 1920) 8_000_000 else 4_000_000)
        format.setInteger(MediaFormat.KEY_FRAME_RATE, fps)
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
        format.setInteger(MediaFormat.KEY_PRIORITY, 0)
        if (Build.VERSION.SDK_INT >= 29) format.setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
        if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LATENCY, 0)
        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        frames = 0
        header = ByteArray(0)
        return encoder
    }

    private fun onFrame(encoder: MediaCodec) {
        if (!running) return
        if (frames % interval == 0) {
            val params = android.os.Bundle()
            params.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            runCatching { encoder.setParameters(params) }
        }
        frames++
        drain(encoder)
    }

    private fun drain(encoder: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        while (true) {
            val index = encoder.dequeueOutputBuffer(info, 0)
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                header = annexHeader(encoder.outputFormat)
                continue
            }
            if (index < 0) return
            val output = encoder.getOutputBuffer(index)
            if (output != null && info.size > 0) {
                val bytes = ByteArray(info.size)
                output.position(info.offset)
                output.limit(info.offset + info.size)
                output.get(bytes)
                val annex = toAnnexB(bytes)
                val key = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
                val payload = if (key && header.isNotEmpty() && !annex.startsWithNal(header)) header + annex else annex
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                    header = toAnnexB(bytes)
                } else if (running) {
                    send(if (key) 1 else 0, info.presentationTimeUs, payload)
                }
            }
            encoder.releaseOutputBuffer(index, false)
        }
    }

    private fun annexHeader(format: MediaFormat): ByteArray {
        val out = ByteArrayOutputStream()
        listOf("csd-0", "csd-1").forEach { key ->
            val buffer = format.getByteBuffer(key) ?: return@forEach
            val bytes = ByteArray(buffer.remaining())
            buffer.duplicate().get(bytes)
            out.write(toAnnexB(bytes))
        }
        return out.toByteArray()
    }
}

private fun ByteArray.startsWithNal(header: ByteArray): Boolean {
    if (header.isEmpty() || size < header.size) return false
    return header.indices.all { this[it] == header[it] }
}

internal fun toAnnexB(data: ByteArray): ByteArray {
    if (data.size >= 4 && data[0] == 0.toByte() && data[1] == 0.toByte() &&
        (data[2] == 1.toByte() || (data[2] == 0.toByte() && data[3] == 1.toByte()))
    ) {
        return data
    }
    val out = ByteArrayOutputStream()
    var index = 0
    while (index + 4 <= data.size) {
        val length = ((data[index].toInt() and 0xff) shl 24) or
            ((data[index + 1].toInt() and 0xff) shl 16) or
            ((data[index + 2].toInt() and 0xff) shl 8) or
            (data[index + 3].toInt() and 0xff)
        index += 4
        if (length <= 0 || index + length > data.size) break
        out.write(byteArrayOf(0, 0, 0, 1))
        out.write(data, index, length)
        index += length
    }
    return if (out.size() == 0) data else out.toByteArray()
}
