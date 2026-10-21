package nexus.android.camera

import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Range
import android.util.Size
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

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
    private var reader: android.media.ImageReader? = null
    private var codec: MediaCodec? = null
    private var header = ByteArray(0)
    private var frames = 0
    private var interval = 1
    private var started = 0L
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
            reader?.close()
            runCatching { codec?.stop() }
            codec?.release()
            session = null
            device = null
            reader = null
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
        try {
            val id = cameraId(cameras) ?: run {
                failed("This phone has no camera.")
                return
            }
            val characteristics = cameras.getCameraCharacteristics(id)
            val facing = characteristics.get(CameraCharacteristics.LENS_FACING)
            val mirror = facing == CameraCharacteristics.LENS_FACING_FRONT
            val capW = if (maxWidth > 0) minOf(1920, maxWidth) else 1280
            val capH = if (maxHeight > 0) minOf(1080, maxHeight) else 720
            val fps = if (maxFps > 0) minOf(60, maxFps) else 30
            val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val sizes = map?.getOutputSizes(ImageFormat.YUV_420_888) ?: arrayOf(Size(1280, 720))
            val size = sizes
                .filter { fits(it.width, it.height, capW, capH) }
                .maxByOrNull { it.width * it.height }
                ?: sizes.minByOrNull { it.width * it.height }
                ?: Size(1280, 720)
            interval = maxOf(fps * 2, 1)
            val portraitW = if (size.width >= size.height) size.height else size.width
            val portraitH = if (size.width >= size.height) size.width else size.height
            startEncoder(portraitW, portraitH, fps)
            reader = android.media.ImageReader.newInstance(size.width, size.height, ImageFormat.YUV_420_888, 2)
            reader?.setOnImageAvailableListener({ imageReader ->
                val image = imageReader.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    if (running) encode(image, mirror)
                } finally {
                    image.close()
                }
            }, handler)
            cameras.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    device = camera
                    val surface = reader?.surface ?: return
                    camera.createCaptureSession(listOf(surface), object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(capture: CameraCaptureSession) {
                            session = capture
                            val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                            request.addTarget(surface)
                            fpsRange(characteristics, fps)?.let { request.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
                            capture.setRepeatingRequest(request.build(), null, handler)
                            ready(portraitW, portraitH, fps)
                        }

                        override fun onConfigureFailed(capture: CameraCaptureSession) {
                            failed("The camera could not start.")
                        }
                    }, handler)
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    failed("The camera could not start.")
                }
            }, handler)
        } catch (error: Exception) {
            failed(error.message ?: "The camera could not start.")
        }
    }

    private fun cameraId(cameras: CameraManager): String? {
        val ids = cameras.cameraIdList
        return ids.firstOrNull {
            cameras.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_FRONT
        } ?: ids.firstOrNull()
    }

    private fun fits(width: Int, height: Int, capW: Int, capH: Int): Boolean {
        val longSide = maxOf(width, height)
        val shortSide = minOf(width, height)
        return longSide <= maxOf(capW, capH) && shortSide <= minOf(capW, capH)
    }

    private fun fpsRange(characteristics: CameraCharacteristics, fps: Int): Range<Int>? {
        val ranges = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES) ?: return null
        return ranges.firstOrNull { fps in it.lower..it.upper } ?: ranges.maxByOrNull { it.upper }
    }

    private fun startEncoder(width: Int, height: Int, fps: Int) {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
        format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar)
        format.setInteger(MediaFormat.KEY_BIT_RATE, if (maxOf(width, height) >= 1920) 8_000_000 else 3_000_000)
        format.setInteger(MediaFormat.KEY_FRAME_RATE, fps)
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
        format.setInteger(MediaFormat.KEY_PRIORITY, 0)
        if (Build.VERSION.SDK_INT >= 29) format.setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
        if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LATENCY, 0)
        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        encoder.start()
        codec = encoder
        started = 0
        frames = 0
        header = ByteArray(0)
    }

    private fun encode(image: Image, mirror: Boolean) {
        val encoder = codec ?: return
        if (frames % interval == 0) {
            val params = android.os.Bundle()
            params.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            encoder.setParameters(params)
        }
        val nv12 = portraitNv12(image, mirror)
        val index = encoder.dequeueInputBuffer(10_000)
        if (index >= 0) {
            val input = encoder.getInputBuffer(index) ?: return
            if (input.capacity() < nv12.size) return
            input.clear()
            input.put(nv12)
            val now = System.nanoTime() / 1000
            if (started == 0L) started = now
            encoder.queueInputBuffer(index, 0, nv12.size, now - started, 0)
            frames++
        }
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
                } else {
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

private fun portraitNv12(image: Image, mirror: Boolean): ByteArray {
    val width = image.width
    val height = image.height
    val rotate = width >= height
    val outW = if (rotate) height else width
    val outH = if (rotate) width else height
    val nv12 = ByteArray(outW * outH * 3 / 2)
    val y = image.planes[0]
    val u = image.planes[1]
    val v = image.planes[2]
    val yBuf = y.buffer
    val uBuf = u.buffer
    val vBuf = v.buffer
    fun sample(buffer: ByteBuffer, row: Int, pixel: Int, x: Int, yPos: Int): Int {
        val offset = yPos * row + x * pixel
        if (offset < 0 || offset >= buffer.limit()) return 0
        return buffer.get(offset).toInt() and 0xff
    }
    for (dy in 0 until outH) {
        for (dx in 0 until outW) {
            val sx: Int
            val sy: Int
            if (rotate) {
                val px = if (mirror) outW - 1 - dx else dx
                sx = dy
                sy = height - 1 - px
            } else {
                sx = if (mirror) outW - 1 - dx else dx
                sy = dy
            }
            nv12[dy * outW + dx] = sample(yBuf, y.rowStride, y.pixelStride, sx, sy).toByte()
        }
    }
    val chroma = outW * outH
    var dy = 0
    while (dy < outH) {
        var dx = 0
        while (dx < outW) {
            val sx: Int
            val sy: Int
            if (rotate) {
                val px = if (mirror) outW - 1 - dx else dx
                sx = dy
                sy = height - 1 - px
            } else {
                sx = if (mirror) outW - 1 - dx else dx
                sy = dy
            }
            val offset = chroma + (dy / 2) * outW + dx
            nv12[offset] = sample(uBuf, u.rowStride, u.pixelStride, sx, sy).toByte()
            nv12[offset + 1] = sample(vBuf, v.rowStride, v.pixelStride, sx, sy).toByte()
            dx += 2
        }
        dy += 2
    }
    return nv12
}
