package org.twopchat.twopchat_preview

import android.media.MediaDataSource
import java.io.IOException

/** A file of the sealed store as the engine opened it. Dart closes the handle. */
internal class SealedMedia(private val handle: Long) : MediaDataSource() {
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        val got = readNative(handle, position, buffer, offset, size)
        if (got < 0) throw IOException("The file cannot be read")
        return if (got == 0) -1 else got
    }

    override fun getSize(): Long = sizeNative(handle)

    override fun close() = Unit

    private companion object {
        init {
            System.loadLibrary("2pchat_preview")
        }

        @JvmStatic
        external fun sizeNative(handle: Long): Long

        @JvmStatic
        external fun readNative(handle: Long, position: Long, target: ByteArray, offset: Int, size: Int): Int
    }
}
