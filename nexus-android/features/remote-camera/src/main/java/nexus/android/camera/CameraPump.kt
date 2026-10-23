package nexus.android.camera

import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLExt
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Handler
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/** Draws each camera frame, rotated upright, into the encoder input. */
// TODO: the remote camera picture is still stretched.
class CameraPump(
    private val sensorWidth: Int,
    private val sensorHeight: Int,
    private val outWidth: Int,
    private val outHeight: Int,
    private val sensor: Int,
    private val mirror: Boolean,
) {
    private var display = EGL14.EGL_NO_DISPLAY
    private var context = EGL14.EGL_NO_CONTEXT
    private var window = EGL14.EGL_NO_SURFACE
    private var texture = 0
    private var program = 0
    private var positionHandle = 0
    private var texHandle = 0
    private var matrixHandle = 0
    private var mirrorHandle = 0
    private var angleHandle = 0
    private val displayAngle = CameraFrame.displayAngle(sensor).toFloat()
    private var surfaceTexture: SurfaceTexture? = null
    var input: Surface? = null
        private set
    private val matrix = FloatArray(16)
    private val positions = buffer(
        floatArrayOf(
            -1f, -1f,
            1f, -1f,
            -1f, 1f,
            1f, 1f,
        ),
    )
    private val coords = buffer(
        floatArrayOf(
            0f, 1f,
            1f, 1f,
            0f, 0f,
            1f, 0f,
        ),
    )

    fun open(encoder: Surface, handler: Handler, onFrame: () -> Unit): Boolean {
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (display == EGL14.EGL_NO_DISPLAY) return false
        if (!EGL14.eglInitialize(display, IntArray(1), 0, IntArray(1), 0)) return false
        val attrib = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGLExt.EGL_RECORDABLE_ANDROID, 1,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        if (!EGL14.eglChooseConfig(display, attrib, 0, configs, 0, 1, count, 0) || count[0] == 0) return false
        val config = configs[0] ?: return false
        val ctxAttrib = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT, ctxAttrib, 0)
        if (context == EGL14.EGL_NO_CONTEXT) return false
        window = EGL14.eglCreateWindowSurface(display, config, encoder, intArrayOf(EGL14.EGL_NONE), 0)
        if (window == EGL14.EGL_NO_SURFACE) return false
        if (!EGL14.eglMakeCurrent(display, window, window, context)) return false
        texture = externalTexture()
        program = program()
        if (program == 0) return false
        positionHandle = GLES20.glGetAttribLocation(program, "aPosition")
        texHandle = GLES20.glGetAttribLocation(program, "aTexCoord")
        matrixHandle = GLES20.glGetUniformLocation(program, "uTexMatrix")
        mirrorHandle = GLES20.glGetUniformLocation(program, "uMirror")
        angleHandle = GLES20.glGetUniformLocation(program, "uAngle")
        val preview = SurfaceTexture(texture)
        preview.setDefaultBufferSize(sensorWidth, sensorHeight)
        preview.setOnFrameAvailableListener({
            draw()
            onFrame()
        }, handler)
        surfaceTexture = preview
        input = Surface(preview)
        return true
    }

    fun close() {
        input?.release()
        input = null
        surfaceTexture?.setOnFrameAvailableListener(null)
        surfaceTexture?.release()
        surfaceTexture = null
        if (display != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (window != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, window)
            if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
            EGL14.eglReleaseThread()
            EGL14.eglTerminate(display)
        }
        display = EGL14.EGL_NO_DISPLAY
        context = EGL14.EGL_NO_CONTEXT
        window = EGL14.EGL_NO_SURFACE
    }

    private fun draw() {
        val preview = surfaceTexture ?: return
        preview.updateTexImage()
        preview.getTransformMatrix(matrix)
        GLES20.glViewport(0, 0, outWidth, outHeight)
        GLES20.glClearColor(0f, 0f, 0f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture)
        GLES20.glUniformMatrix4fv(matrixHandle, 1, false, matrix, 0)
        GLES20.glUniform1f(mirrorHandle, if (mirror) 1f else 0f)
        GLES20.glUniform1f(angleHandle, displayAngle)
        positions.position(0)
        GLES20.glVertexAttribPointer(positionHandle, 2, GLES20.GL_FLOAT, false, 0, positions)
        GLES20.glEnableVertexAttribArray(positionHandle)
        coords.position(0)
        GLES20.glVertexAttribPointer(texHandle, 2, GLES20.GL_FLOAT, false, 0, coords)
        GLES20.glEnableVertexAttribArray(texHandle)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glDisableVertexAttribArray(positionHandle)
        GLES20.glDisableVertexAttribArray(texHandle)
        EGL14.eglSwapBuffers(display, window)
    }
}

private fun buffer(values: FloatArray): FloatBuffer {
    return ByteBuffer.allocateDirect(values.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
        put(values)
        position(0)
    }
}

private fun externalTexture(): Int {
    val ids = IntArray(1)
    GLES20.glGenTextures(1, ids, 0)
    GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, ids[0])
    GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
    GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
    GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
    GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
    return ids[0]
}

private fun program(): Int {
    val vertex = shader(
        GLES20.GL_VERTEX_SHADER,
        """
        attribute vec2 aPosition;
        attribute vec2 aTexCoord;
        uniform mat4 uTexMatrix;
        uniform float uMirror;
        uniform float uAngle;
        varying vec2 vTex;
        void main() {
          gl_Position = vec4(aPosition, 0.0, 1.0);
          vec2 t = (uTexMatrix * vec4(aTexCoord, 0.0, 1.0)).xy;
          if (uMirror > 0.5) t.x = 1.0 - t.x;
          t -= vec2(0.5);
          if (uAngle > 45.0 && uAngle < 135.0) t = vec2(t.y, -t.x);
          else if (uAngle > 135.0 && uAngle < 225.0) t = vec2(-t.x, -t.y);
          else if (uAngle > 225.0) t = vec2(-t.y, t.x);
          vTex = t + vec2(0.5);
        }
        """.trimIndent(),
    )
    val fragment = shader(
        GLES20.GL_FRAGMENT_SHADER,
        """
        #extension GL_OES_EGL_image_external : require
        precision mediump float;
        varying vec2 vTex;
        uniform samplerExternalOES sTexture;
        void main() {
          gl_FragColor = texture2D(sTexture, vTex);
        }
        """.trimIndent(),
    )
    if (vertex == 0 || fragment == 0) return 0
    val program = GLES20.glCreateProgram()
    GLES20.glAttachShader(program, vertex)
    GLES20.glAttachShader(program, fragment)
    GLES20.glLinkProgram(program)
    val linked = IntArray(1)
    GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, linked, 0)
    return if (linked[0] == 0) 0 else program
}

private fun shader(kind: Int, source: String): Int {
    val shader = GLES20.glCreateShader(kind)
    GLES20.glShaderSource(shader, source)
    GLES20.glCompileShader(shader)
    val compiled = IntArray(1)
    GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, compiled, 0)
    return if (compiled[0] == 0) 0 else shader
}
