package org.twopchat.twopchat_preview

import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/** Draws each picture of a decoder onto the surface of an encoder of another size. */
internal class FrameScaler(private val target: Surface, width: Int, height: Int) : AutoCloseable {
    private val arrived = Semaphore(0)
    private val thread = HandlerThread("2PChat-Frames").apply { start() }
    private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var context: EGLContext = EGL14.EGL_NO_CONTEXT
    private var window: EGLSurface = EGL14.EGL_NO_SURFACE
    private var texture: SurfaceTexture? = null
    private var program = 0
    private val transform = FloatArray(16)
    private val corners = ByteBuffer.allocateDirect(32).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
        put(floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f))
        position(0)
    }
    val surface: Surface

    init {
        try {
            connect()
            GLES20.glViewport(0, 0, width, height)
            program = GLES20.glCreateProgram()
            shader(GLES20.GL_VERTEX_SHADER, VERTEX)
            shader(GLES20.GL_FRAGMENT_SHADER, FRAGMENT)
            GLES20.glLinkProgram(program)
            GLES20.glUseProgram(program)
            val names = IntArray(1)
            GLES20.glGenTextures(1, names, 0)
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, names[0])
            for (filter in intArrayOf(GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_TEXTURE_MAG_FILTER)) {
                GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, filter, GLES20.GL_LINEAR)
            }
            for (wrap in intArrayOf(GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_TEXTURE_WRAP_T)) {
                GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, wrap, GLES20.GL_CLAMP_TO_EDGE)
            }
            check(GLES20.glGetError() == GLES20.GL_NO_ERROR)
            val source = SurfaceTexture(names[0])
            texture = source
            source.setOnFrameAvailableListener({ arrived.release() }, Handler(thread.looper))
            surface = Surface(source)
        } catch (error: Exception) {
            release()
            throw error
        }
    }

    private fun connect() {
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        check(EGL14.eglInitialize(display, IntArray(1), 0, IntArray(1), 0))
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        val wanted = intArrayOf(
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, EGLExt.EGL_RECORDABLE_ANDROID, 1, EGL14.EGL_NONE,
        )
        check(EGL14.eglChooseConfig(display, wanted, 0, configs, 0, 1, count, 0) && count[0] > 0)
        val version = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        context = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT, version, 0)
        check(context != EGL14.EGL_NO_CONTEXT)
        window = EGL14.eglCreateWindowSurface(display, configs[0], target, intArrayOf(EGL14.EGL_NONE), 0)
        check(window != EGL14.EGL_NO_SURFACE)
        check(EGL14.eglMakeCurrent(display, window, window, context))
    }

    private fun shader(kind: Int, source: String) {
        val shader = GLES20.glCreateShader(kind)
        GLES20.glShaderSource(shader, source)
        GLES20.glCompileShader(shader)
        GLES20.glAttachShader(program, shader)
        GLES20.glDeleteShader(shader)
    }

    /** Waits for the picture that the decoder was told to show. */
    fun draw(nanos: Long) {
        check(arrived.tryAcquire(5, TimeUnit.SECONDS))
        val texture = texture!!
        texture.updateTexImage()
        texture.getTransformMatrix(transform)
        GLES20.glUniformMatrix4fv(GLES20.glGetUniformLocation(program, "turn"), 1, false, transform, 0)
        val place = GLES20.glGetAttribLocation(program, "corner")
        GLES20.glEnableVertexAttribArray(place)
        GLES20.glVertexAttribPointer(place, 2, GLES20.GL_FLOAT, false, 0, corners)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        check(GLES20.glGetError() == GLES20.GL_NO_ERROR)
        EGLExt.eglPresentationTimeANDROID(display, window, nanos)
        check(EGL14.eglSwapBuffers(display, window))
    }

    private fun release() {
        texture?.release()
        texture = null
        if (display != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (window != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, window)
            if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
            EGL14.eglReleaseThread()
            display = EGL14.EGL_NO_DISPLAY
        }
        target.release()
        thread.quitSafely()
    }

    override fun close() {
        surface.release()
        release()
    }

    private companion object {
        const val VERTEX = """
            attribute vec2 corner;
            uniform mat4 turn;
            varying vec2 place;
            void main() {
                gl_Position = vec4(corner, 0.0, 1.0);
                place = (turn * vec4(corner * 0.5 + 0.5, 0.0, 1.0)).xy;
            }
        """

        // Must begin with the extension.
        const val FRAGMENT = "#extension GL_OES_EGL_image_external : require\n" +
            "precision mediump float;\n" +
            "varying vec2 place;\n" +
            "uniform samplerExternalOES source;\n" +
            "void main() { gl_FragColor = texture2D(source, place); }\n"
    }
}
