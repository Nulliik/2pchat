package org.twopchat.twopchat_preview

import android.graphics.ImageFormat
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

/**
 * Decodes the beginning of a video the user chose into small frames for a sticker, in order: seeking
 * to each frame decodes everything before it again.
 */
internal class VideoFrames(messenger: BinaryMessenger) : AutoCloseable {
    private val channel = MethodChannel(messenger, "2pchat/video_frames")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    // Only touched by the worker.
    private var video: Video? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> {
                    val path = call.argument<String>("path")
                    val handle = call.argument<Number>("handle")?.toLong() ?: 0
                    val side = call.argument<Int>("side") ?: 0
                    run(result) {
                        release()
                        require(side in 16..1024)
                        Video(path, handle, side).also { video = it }.duration
                    }
                }
                "next" -> {
                    val at = call.argument<Number>("at")?.toLong() ?: 0
                    val seek = call.argument<Boolean>("seek") ?: false
                    run(result) { video?.next(at, seek) }
                }
                "close" -> run(result) { release() }
                else -> result.notImplemented()
            }
        }
    }

    private fun run(result: MethodChannel.Result, work: () -> Any?) = worker.execute {
        try {
            val value = work()
            main.post { result.success(value) }
        } catch (_: Exception) {
            main.post { result.error("video", "Could not read the video", null) }
        }
    }

    private fun release(): Any? {
        video?.close()
        video = null
        return null
    }

    override fun close() {
        channel.setMethodCallHandler(null)
        worker.execute { release() }
        worker.shutdown()
    }

    private class Video(path: String?, handle: Long, private val side: Int) : AutoCloseable {
        private val extractor = MediaExtractor()
        private var codec: MediaCodec? = null
        private var rotation = 0
        private var bt709 = false
        private var fed = false
        val duration: Long

        init {
            try {
                if (path != null) extractor.setDataSource(path) else extractor.setDataSource(SealedMedia(handle))
                val track = (0 until extractor.trackCount).first {
                    extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME).orEmpty().startsWith("video/")
                }
                extractor.selectTrack(track)
                val format = extractor.getTrackFormat(track)
                duration = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) / 1000 else 0
                // Turned here, with the frame: a decoder turns only what it shows itself.
                if (format.containsKey(MediaFormat.KEY_ROTATION)) rotation = format.getInteger(MediaFormat.KEY_ROTATION)
                val width = format.getInteger(MediaFormat.KEY_WIDTH)
                val height = format.getInteger(MediaFormat.KEY_HEIGHT)
                require(width.toLong() * height <= MAX_PIXELS)
                bt709 = min(width, height) >= 720
                format.setInteger(
                    MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible,
                )
                codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!).apply {
                    configure(format, null, null, 0)
                    start()
                }
            } catch (error: Exception) {
                close()
                throw error
            }
        }

        /**
         * The first frame at or after a time, or null at the end. Seeking gives the whole frame
         * before the time instead, at once.
         */
        fun next(time: Long, seek: Boolean): Map<String, Any>? {
            val codec = codec ?: return null
            if (seek) {
                extractor.seekTo(time * 1000, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                codec.flush()
                fed = false
            }
            val at = if (seek) 0 else time
            val info = MediaCodec.BufferInfo()
            var idle = 0
            while (idle < MAX_IDLE) {
                if (!fed) feed(codec)
                val index = codec.dequeueOutputBuffer(info, WAIT_US)
                if (index < 0) {
                    idle++
                    continue
                }
                idle = 0
                val wanted = info.size > 0 && info.presentationTimeUs / 1000 >= at
                val frame = if (wanted) codec.getOutputImage(index)?.use(::convert) else null
                codec.releaseOutputBuffer(index, false)
                if (wanted) return requireNotNull(frame)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return null
            }
            throw IllegalStateException("The decoder does not answer")
        }

        private fun feed(codec: MediaCodec) {
            while (true) {
                val index = codec.dequeueInputBuffer(0)
                if (index < 0) return
                val size = extractor.readSampleData(codec.getInputBuffer(index) ?: return, 0)
                if (size < 0) {
                    codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    fed = true
                    return
                }
                codec.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                extractor.advance()
            }
        }

        private fun convert(image: Image): Map<String, Any> {
            require(image.format == ImageFormat.YUV_420_888)
            val crop = image.cropRect
            val turned = rotation == 90 || rotation == 270
            val width = if (turned) crop.height() else crop.width()
            val height = if (turned) crop.width() else crop.height()
            val scale = min(1f, side.toFloat() / max(width, height))
            val outWidth = max(1, (width * scale).toInt())
            val outHeight = max(1, (height * scale).toInt())
            val (luma, blue, red) = image.planes
            val (lumas, blues, reds) = image.planes.map(::copy)
            // Averages of each area keep thin lines; chroma is coarse already. At most two by two
            // samples of an area: a whole one costs seconds a frame for a phone video.
            val out = ByteArray(outWidth * outHeight * 4)
            for (y in 0 until outHeight) {
                val y0 = y * height / outHeight
                val y1 = max(y0 + 1, (y + 1) * height / outHeight)
                val stepY = max(1, (y1 - y0 + 1) / 2)
                for (x in 0 until outWidth) {
                    val x0 = x * width / outWidth
                    val x1 = max(x0 + 1, (x + 1) * width / outWidth)
                    val stepX = max(1, (x1 - x0 + 1) / 2)
                    var sum = 0
                    var count = 0
                    for (v in y0 until y1 step stepY) {
                        for (u in x0 until x1 step stepX) {
                            val sx = crop.left + sourceX(u, v, crop.width())
                            val sy = crop.top + sourceY(u, v, crop.height())
                            sum += lumas[sy * luma.rowStride + sx * luma.pixelStride].toInt() and 0xff
                            count++
                        }
                    }
                    val u = (x0 + x1) / 2
                    val v = (y0 + y1) / 2
                    val cx = (crop.left + sourceX(min(u, width - 1), min(v, height - 1), crop.width())) / 2
                    val cy = (crop.top + sourceY(min(u, width - 1), min(v, height - 1), crop.height())) / 2
                    val cb = (blues[cy * blue.rowStride + cx * blue.pixelStride].toInt() and 0xff) - 128
                    val cr = (reds[cy * red.rowStride + cx * red.pixelStride].toInt() and 0xff) - 128
                    val l = 1.164f * (sum / count - 16)
                    val at = (y * outWidth + x) * 4
                    if (bt709) {
                        out[at] = byte(l + 1.793f * cr)
                        out[at + 1] = byte(l - 0.213f * cb - 0.533f * cr)
                        out[at + 2] = byte(l + 2.112f * cb)
                    } else {
                        out[at] = byte(l + 1.596f * cr)
                        out[at + 1] = byte(l - 0.392f * cb - 0.813f * cr)
                        out[at + 2] = byte(l + 2.017f * cb)
                    }
                    out[at + 3] = -1
                }
            }
            return mapOf("width" to outWidth, "height" to outHeight, "data" to out)
        }

        // Reading a direct buffer byte by byte is slow.
        private fun copy(plane: Image.Plane) = ByteArray(plane.buffer.remaining()).also { plane.buffer.get(it) }

        // Where a point of the upright picture is stored; rotation is how far to turn clockwise.
        private fun sourceX(u: Int, v: Int, width: Int) = when (rotation) {
            90 -> v
            180 -> width - 1 - u
            270 -> width - 1 - v
            else -> u
        }

        private fun sourceY(u: Int, v: Int, height: Int) = when (rotation) {
            90 -> height - 1 - u
            180 -> height - 1 - v
            270 -> u
            else -> v
        }

        private fun byte(value: Float) = min(255f, max(0f, value)).toInt().toByte()

        override fun close() {
            codec?.release()
            codec = null
            extractor.release()
        }
    }

    private companion object {
        const val MAX_PIXELS = 4096L * 4096
        const val WAIT_US = 10_000L
        const val MAX_IDLE = 500 // five seconds
    }
}
