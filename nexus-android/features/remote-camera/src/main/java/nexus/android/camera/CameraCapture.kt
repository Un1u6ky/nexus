package nexus.android.camera

import android.content.Context
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraAccessException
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
import android.view.OrientationEventListener
import android.view.Surface
import java.io.ByteArrayOutputStream

class CameraCapture(
    context: Context,
    private val send: (flags: Int, timestampUs: Long, bytes: ByteArray) -> Unit,
    private val ready: (width: Int, height: Int, fps: Int) -> Unit,
    private val failed: (String) -> Unit,
) {
    private val app = context.applicationContext
    private val manager = context.getSystemService(CameraManager::class.java)
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var pump: CameraPump? = null
    private var codec: MediaCodec? = null
    private var encoderSurface: Surface? = null
    private var orientation: OrientationEventListener? = null
    private var header = ByteArray(0)
    private var frames = 0
    private var interval = 1
    private var sensorWidth = 0
    private var sensorHeight = 0
    private var sensorAngle = 0
    private var mirror = false
    private var fps = 30
    private var ranges = emptyList<Pair<Int, Int>>()
    private var held = 0
    private var outW = 0
    private var outH = 0
    private var sessionToken = 0
    @Volatile private var running = false
    @Volatile private var opened = false
    @Volatile private var keyframeWanted = false
    private var pendingTurn: Int? = null

    fun start(maxWidth: Int, maxHeight: Int, maxFps: Int) {
        if (running) return
        running = true
        opened = false
        val worker = HandlerThread("nexus-camera")
        worker.start()
        thread = worker
        val loop = Handler(worker.looper)
        handler = loop
        watchPhone()
        loop.post { open(maxWidth, maxHeight, maxFps) }
    }

    fun stop() {
        running = false
        orientation?.disable()
        orientation = null
        handler?.post {
            sessionToken++
            session?.close()
            device?.close()
            releaseEncoder()
            session = null
            device = null
        }
        thread?.quitSafely()
        thread = null
    }

    private fun watchPhone() {
        val listener = object : OrientationEventListener(app) {
            override fun onOrientationChanged(degrees: Int) {
                // With the system rotation lock on, the picture stays upright like the phone's own screen.
                val turn = if (rotationLocked()) 0 else CameraFrame.heldAngle(degrees) ?: return
                handler?.post { turnPhone(turn) }
            }
        }
        orientation = listener
        if (listener.canDetectOrientation()) listener.enable()
    }

    private fun rotationLocked(): Boolean = runCatching {
        android.provider.Settings.System.getInt(app.contentResolver, android.provider.Settings.System.ACCELEROMETER_ROTATION, 1) == 0
    }.getOrDefault(false)

    private fun turnPhone(turn: Int) {
        if (!running) return
        if (turn == held) {
            pendingTurn = null
            return
        }
        if (pendingTurn == turn) return
        pendingTurn = turn
        // A new orientation restarts the camera and the encoder, which stops the picture for a moment.
        // A shaken phone flipped it several times a second and the picture stopped for seconds,
        // so the turn is applied only once the phone stays in it.
        handler?.postDelayed({
            if (!running || pendingTurn != turn) return@postDelayed
            pendingTurn = null
            held = turn
            if (device == null) return@postDelayed
            mount()
        }, TURN_SETTLE_MS)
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
            mirror = facing == CameraCharacteristics.LENS_FACING_FRONT
            sensorAngle = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            val (capW, capH) = CameraFrame.caps(maxWidth, maxHeight)
            val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val sizes = map?.getOutputSizes(SurfaceTexture::class.java)?.map { it.width to it.height }.orEmpty()
            val (width, height) = CameraFrame.choose(sizes, capW, capH) ?: run {
                fail("This camera did not report a frame size.")
                return
            }
            sensorWidth = width
            sensorHeight = height
            ranges = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
                ?.map { it.lower to it.upper }
                .orEmpty()
            fps = CameraFrame.reportedFps(ranges, maxFps)
            interval = maxOf(fps * KEYFRAME_SECONDS, 1)
            cameras.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (!running) {
                        camera.close()
                        return
                    }
                    opened = true
                    device = camera
                    mount()
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    if (!opened) fail("The camera could not start.")
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    fail(when (error) {
                        CameraDevice.StateCallback.ERROR_CAMERA_IN_USE,
                        CameraDevice.StateCallback.ERROR_MAX_CAMERAS_IN_USE -> "The camera is in use."
                        CameraDevice.StateCallback.ERROR_CAMERA_DISABLED -> "The camera is disabled."
                        else -> "The camera could not start."
                    })
                }
            }, loop)
            loop.postDelayed({
                if (running && !opened) fail("The camera did not open.")
            }, 4_000)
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
            releaseEncoder()
            fail(cameraFailure(error))
        }
    }

    private fun mount() {
        val camera = device ?: return
        val loop = handler ?: return
        if (!running || sensorWidth == 0) return
        val (width, height) = CameraFrame.outputSize(sensorWidth, sensorHeight, sensorAngle, held)
        if (width == outW && height == outH && pump != null) {
            pump?.held = held
            return
        }
        sessionToken++
        val token = sessionToken
        session?.close()
        session = null
        releaseEncoder()
        val encoder = startEncoder(width, height, fps)
        val surface = encoder.createInputSurface()
        encoderSurface = surface
        encoder.start()
        codec = encoder
        val drawer = CameraPump(sensorWidth, sensorHeight, width, height, sensorAngle, mirror)
        drawer.held = held
        if (!drawer.open(surface, loop) { onFrame(encoder) }) {
            drawer.close()
            surface.release()
            encoderSurface = null
            codec = null
            runCatching { encoder.stop() }
            encoder.release()
            fail("The camera could not start.")
            return
        }
        pump = drawer
        outW = width
        outH = height
        val preview = drawer.input ?: run {
            fail("The camera could not start.")
            return
        }
        try {
            camera.createCaptureSession(listOf(preview), object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(capture: CameraCaptureSession) {
                    if (!running || token != sessionToken) {
                        capture.close()
                        return
                    }
                    session = capture
                    val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                    request.addTarget(preview)
                    CameraFrame.controlRange(ranges, fps)?.let { range ->
                        request.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(range.first, range.second))
                    }
                    capture.setRepeatingRequest(request.build(), null, loop)
                    ready(width, height, fps)
                }

                override fun onConfigureFailed(capture: CameraCaptureSession) {
                    if (token == sessionToken) fail("The camera rejected this frame size.")
                }
            }, loop)
        } catch (error: Exception) {
            fail(cameraFailure(error))
        }
    }

    private fun releaseEncoder() {
        val oldPump = pump
        val oldCodec = codec
        pump = null
        codec = null
        oldPump?.close()
        encoderSurface?.release()
        encoderSurface = null
        if (oldCodec != null) {
            runCatching { oldCodec.stop() }
            oldCodec.release()
        }
    }

    private fun fail(message: String) {
        if (!running) return
        running = false
        failed(message)
    }

    private fun cameraFailure(error: Exception): String = when (error) {
        is SecurityException -> "Camera permission is missing."
        is CameraAccessException -> when (error.reason) {
            CameraAccessException.CAMERA_IN_USE,
            CameraAccessException.MAX_CAMERAS_IN_USE -> "The camera is in use."
            CameraAccessException.CAMERA_DISABLED -> "The camera is disabled."
            else -> "The camera could not start."
        }
        else -> "The camera could not start."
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
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, KEYFRAME_SECONDS)
        format.setInteger(MediaFormat.KEY_PRIORITY, 0)
        if (Build.VERSION.SDK_INT >= 29) format.setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
        if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LATENCY, 0)
        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        // Constant bitrate keeps a shaken camera from producing frames several times the usual size,
        // which a slow link cannot carry in time.
        val cbr = runCatching {
            encoder.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).encoderCapabilities
                ?.isBitrateModeSupported(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR) == true
        }.getOrDefault(false)
        if (cbr) format.setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        frames = 0
        header = ByteArray(0)
        return encoder
    }

    // The core dropped stale video on a slow link. The next frame is a keyframe so the picture starts again.
    fun requestKeyframe() {
        keyframeWanted = true
        // Asked on the camera thread at once. Waiting for the next drawn frame let some encoders skip the request.
        handler?.post {
            val encoder = codec ?: return@post
            if (!running || !keyframeWanted) return@post
            keyframeWanted = false
            requestSyncFrame(encoder)
        }
    }

    private fun requestSyncFrame(encoder: MediaCodec) {
        val params = android.os.Bundle()
        params.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
        runCatching { encoder.setParameters(params) }
    }

    private fun onFrame(encoder: MediaCodec) {
        if (!running) return
        if (frames % interval == 0 || keyframeWanted) {
            keyframeWanted = false
            requestSyncFrame(encoder)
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

// Over TCP nothing is lost, so a keyframe is only needed at the start and after the core drops stale video.
// A keyframe every two seconds made a frame several times larger arrive that often and stall a slow link.
private const val KEYFRAME_SECONDS = 10

// How long the phone has to stay in a new orientation before the camera turns with it.
private const val TURN_SETTLE_MS = 800L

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
