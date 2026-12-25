package org.twopchat.twopchat_preview

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CancellationException
import kotlin.concurrent.thread
import kotlin.math.max
import kotlin.math.min

/**
 * Cuts and compresses a video the user chose, into H.264 and AAC. The result goes into the engine's
 * memory, which seals it; nothing is written to the disk.
 */
internal class VideoTranscoder(messenger: BinaryMessenger) : AutoCloseable {
    private val channel = MethodChannel(messenger, "2pchat/video_transcoder")
    private var job: Job? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    job?.cancelled = true
                    val next = Job(
                        path = call.argument<String>("path")!!,
                        fromUs = call.argument<Number>("from")!!.toLong() * 1000,
                        toUs = call.argument<Number>("to")!!.toLong() * 1000,
                        side = call.argument<Int>("side")!!,
                        bitrate = call.argument<Int>("bitrate")!!,
                    )
                    job = next
                    thread(name = "2PChat-Transcoder") {
                        next.draft = runCatching { next.run() }.getOrNull()
                        next.finished = true
                    }
                    result.success(null)
                }
                // Once finished, the draft is the caller's.
                "state" -> {
                    val current = job
                    val finished = current == null || current.finished
                    if (finished) job = null
                    result.success(
                        mapOf(
                            "progress" to (current?.progress ?: 0.0),
                            "finished" to finished,
                            "draft" to if (finished) current?.draft else null,
                        ),
                    )
                }
                "cancel" -> {
                    job?.cancelled = true
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun close() {
        channel.setMethodCallHandler(null)
        job?.cancelled = true
    }

    private class Job(
        private val path: String,
        private val fromUs: Long,
        private val toUs: Long,
        private val side: Int,
        private val bitrate: Int,
    ) {
        @Volatile var cancelled = false
        @Volatile var progress = 0.0
        @Volatile var finished = false
        @Volatile var draft: Long? = null

        fun run(): Long {
            require(toUs > fromUs && fromUs >= 0 && side in 0..4096 && bitrate in 50_000..50_000_000)
            val file = memoryFileNative()
            check(file >= 0)
            ParcelFileDescriptor.adoptFd(file).use { memory ->
                var muxer: MediaMuxer? = null
                var video: VideoTrack? = null
                var audio: AudioTrack? = null
                try {
                    muxer = MediaMuxer(memory.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
                    video = VideoTrack(path, fromUs, toUs, side, bitrate, ::checkCancelled)
                    audio = AudioTrack.open(path, fromUs, toUs, ::checkCancelled)
                    write(muxer, video, audio)
                    muxer.stop()
                } finally {
                    video?.close()
                    audio?.close()
                    muxer?.let { runCatching { it.release() } }
                }
                checkCancelled()
                val draft = draftNative(memory.fd)
                check(draft >= 0)
                return draft
            }
        }

        private fun write(muxer: MediaMuxer, video: VideoTrack, audio: AudioTrack?) {
            var picture = video.next()
            var sound = audio?.next()
            checkNotNull(picture)
            muxer.setOrientationHint(video.rotation)
            val videoTrack = muxer.addTrack(video.format!!)
            val audioTrack = if (sound == null) -1 else muxer.addTrack(audio!!.format!!)
            muxer.start()
            while (picture != null || sound != null) {
                checkCancelled()
                val first = sound
                if (first != null &&
                    (picture == null || first.info.presentationTimeUs <= picture.info.presentationTimeUs)
                ) {
                    muxer.writeSampleData(audioTrack, first.data, first.info)
                    sound = audio!!.next()
                } else if (picture != null) {
                    muxer.writeSampleData(videoTrack, picture.data, picture.info)
                    progress = min(1.0, picture.info.presentationTimeUs.toDouble() / (toUs - fromUs))
                    picture = video.next()
                }
            }
        }

        private fun checkCancelled() {
            if (cancelled) throw CancellationException()
        }
    }

    private class Sample(val data: ByteBuffer, val info: MediaCodec.BufferInfo)

    /** Pictures decoded, made smaller on the GPU and encoded again. */
    private class VideoTrack(
        path: String,
        private val fromUs: Long,
        private val toUs: Long,
        side: Int,
        bitrate: Int,
        private val checkCancelled: () -> Unit,
    ) : AutoCloseable {
        private val extractor = MediaExtractor()
        private var decoder: MediaCodec? = null
        private var encoder: MediaCodec? = null
        private var scaler: FrameScaler? = null
        private var fed = false
        private var decoded = false
        private var frames = 0
        private var finished = false // also the last sample may say so
        var rotation = 0
            private set
        var format: MediaFormat? = null
            private set

        init {
            try {
                extractor.setDataSource(path)
                val source = select(extractor, "video/")!!
                if (source.containsKey(MediaFormat.KEY_ROTATION)) rotation = source.getInteger(MediaFormat.KEY_ROTATION)
                // Players turn the result; turning it here as well would turn it twice.
                source.setInteger(MediaFormat.KEY_ROTATION, 0)
                extractor.seekTo(fromUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                val width = source.getInteger(MediaFormat.KEY_WIDTH)
                val height = source.getInteger(MediaFormat.KEY_HEIGHT)
                require(width.toLong() * height <= MAX_PIXELS)
                val (outWidth, outHeight) = encode(source, width, height, side, bitrate)
                scaler = FrameScaler(encoder!!.createInputSurface(), outWidth, outHeight)
                encoder!!.start()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && hdr(source)) {
                    source.setInteger(MediaFormat.KEY_COLOR_TRANSFER_REQUEST, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                }
                decoder = MediaCodec.createDecoderByType(source.getString(MediaFormat.KEY_MIME)!!).apply {
                    configure(source, scaler!!.surface, null, 0)
                    start()
                }
            } catch (error: Exception) {
                close()
                throw error
            }
        }

        private fun hdr(format: MediaFormat) = format.containsKey(MediaFormat.KEY_COLOR_TRANSFER) &&
            format.getInteger(MediaFormat.KEY_COLOR_TRANSFER) in
            listOf(MediaFormat.COLOR_TRANSFER_ST2084, MediaFormat.COLOR_TRANSFER_HLG)

        private fun encode(source: MediaFormat, width: Int, height: Int, side: Int, bitrate: Int): Pair<Int, Int> {
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            encoder = codec
            val limits = codec.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).videoCapabilities!!
            val scale = if (side == 0) 1f else min(1f, side.toFloat() / min(width, height))
            fun fit(value: Int, step: Int) = max(step, (value * scale / step + .5f).toInt() * step)
            val size = listOf(2, 16).map { step ->
                fit(width, max(step, limits.widthAlignment)) to fit(height, max(step, limits.heightAlignment))
            }.first { (w, h) -> limits.isSizeSupported(w, h) }
            val rate =
                if (source.containsKey(MediaFormat.KEY_FRAME_RATE)) source.getInteger(MediaFormat.KEY_FRAME_RATE) else 30
            codec.configure(
                MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, size.first, size.second).apply {
                    setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                    setInteger(MediaFormat.KEY_BIT_RATE, limits.bitrateRange.clamp(bitrate))
                    setInteger(MediaFormat.KEY_FRAME_RATE, rate.coerceIn(1, 120))
                    setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
                },
                null,
                null,
                MediaCodec.CONFIGURE_FLAG_ENCODE,
            )
            return size
        }

        fun next(): Sample? {
            if (finished) return null
            val encoder = encoder!!
            val info = MediaCodec.BufferInfo()
            val idle = Idle(checkCancelled)
            while (true) {
                val index = encoder.dequeueOutputBuffer(info, if (decoded) WAIT_US else 0)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    format = encoder.outputFormat
                } else if (index >= 0) {
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) finished = true
                    val sample = sampleOf(encoder.getOutputBuffer(index)!!, info)
                    encoder.releaseOutputBuffer(index, false)
                    if (sample != null) return sample
                    if (finished) return null
                } else if (!decoded && decode()) {
                    idle.reset()
                } else {
                    idle.again()
                }
            }
        }

        /** Moves the decoder on; whether anything happened. */
        private fun decode(): Boolean {
            val decoder = decoder!!
            var moved = false
            if (!fed) {
                val index = decoder.dequeueInputBuffer(0)
                if (index >= 0) {
                    val size = extractor.readSampleData(decoder.getInputBuffer(index)!!, 0)
                    if (size < 0) {
                        decoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        fed = true
                    } else {
                        decoder.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                    moved = true
                }
            }
            val info = MediaCodec.BufferInfo()
            val index = decoder.dequeueOutputBuffer(info, if (moved) 0 else WAIT_US)
            if (index < 0) return moved || index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED
            val time = info.presentationTimeUs
            val shown = info.size > 0 && time in fromUs until toUs
            decoder.releaseOutputBuffer(index, shown)
            if (shown) {
                scaler!!.draw((time - fromUs) * 1000)
                frames++
            }
            // Frames come in the order they are shown.
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0 || time >= toUs) {
                check(frames > 0)
                decoded = true
                encoder!!.signalEndOfInputStream()
            }
            return true
        }

        override fun close() {
            decoder?.release()
            encoder?.release()
            scaler?.close()
            extractor.release()
        }
    }

    /** Sound as it is, or encoded again if it is not AAC. */
    private abstract class AudioTrack(protected val extractor: MediaExtractor) : AutoCloseable {
        abstract val format: MediaFormat?

        abstract fun next(): Sample?

        override fun close() = extractor.release()

        companion object {
            fun open(path: String, fromUs: Long, toUs: Long, checkCancelled: () -> Unit): AudioTrack? {
                val extractor = MediaExtractor()
                try {
                    extractor.setDataSource(path)
                    val source = select(extractor, "audio/")
                    if (source == null) {
                        extractor.release()
                        return null
                    }
                    extractor.seekTo(fromUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                    return if (source.getString(MediaFormat.KEY_MIME) == MediaFormat.MIMETYPE_AUDIO_AAC) {
                        Copied(extractor, source, fromUs, toUs)
                    } else {
                        Encoded(extractor, source, fromUs, toUs, checkCancelled)
                    }
                } catch (error: Exception) {
                    extractor.release()
                    throw error
                }
            }
        }
    }

    private class Copied(
        extractor: MediaExtractor,
        override val format: MediaFormat,
        private val fromUs: Long,
        private val toUs: Long,
    ) : AudioTrack(extractor) {
        private val buffer = ByteBuffer.allocate(
            if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE).coerceIn(1 shl 14, 1 shl 20)
            } else {
                1 shl 16
            },
        )

        override fun next(): Sample? {
            while (extractor.sampleTime in 0 until fromUs) extractor.advance()
            val time = extractor.sampleTime
            if (time < 0 || time >= toUs) return null
            val size = extractor.readSampleData(buffer, 0)
            if (size < 0) return null
            extractor.advance()
            val info = MediaCodec.BufferInfo()
            info.set(0, size, time - fromUs, MediaCodec.BUFFER_FLAG_KEY_FRAME)
            val data = buffer.duplicate()
            data.position(0)
            data.limit(size)
            return Sample(data, info)
        }
    }

    private class Encoded(
        extractor: MediaExtractor,
        source: MediaFormat,
        private val fromUs: Long,
        private val toUs: Long,
        private val checkCancelled: () -> Unit,
    ) : AudioTrack(extractor) {
        private val decoder = MediaCodec.createDecoderByType(source.getString(MediaFormat.KEY_MIME)!!)
        private var encoder: MediaCodec? = null
        private var rate = 0
        private var channels = 0
        private var sent = 0L
        private var fed = false // the decoder got the end
        private var decoded = false // and gave everything
        private var ended = false // the encoder got the end
        private var finished = false // and gave everything
        private var pcm = ByteArray(0)
        private var at = 0
        override var format: MediaFormat? = null
            private set

        init {
            try {
                decoder.configure(source, null, null, 0)
                decoder.start()
            } catch (error: Exception) {
                decoder.release()
                throw error
            }
        }

        override fun next(): Sample? {
            if (finished) return null
            val info = MediaCodec.BufferInfo()
            val idle = Idle(checkCancelled)
            while (true) {
                val encoder = encoder
                if (encoder != null) {
                    val index = encoder.dequeueOutputBuffer(info, if (ended) WAIT_US else 0)
                    if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        format = encoder.outputFormat
                        idle.reset()
                        continue
                    }
                    if (index >= 0) {
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) finished = true
                        val sample = sampleOf(encoder.getOutputBuffer(index)!!, info)
                        encoder.releaseOutputBuffer(index, false)
                        if (sample != null) return sample
                        if (finished) return null
                    }
                } else if (decoded) {
                    return null // no sound in this part
                }
                if (encode() || decode()) idle.reset() else idle.again()
            }
        }

        private fun encode(): Boolean {
            val encoder = encoder ?: return false
            if (ended || at >= pcm.size && !decoded) return false
            val index = encoder.dequeueInputBuffer(0)
            if (index < 0) return false
            val target = encoder.getInputBuffer(index)!!
            val frame = 2 * outChannels()
            val size = min(target.capacity() / frame * frame, pcm.size - at)
            val time = sent * 1_000_000 / rate
            if (size <= 0) {
                ended = true
                encoder.queueInputBuffer(index, 0, 0, time, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                return true
            }
            target.put(pcm, at, size)
            at += size
            sent += size / frame
            encoder.queueInputBuffer(index, 0, size, time, 0)
            return true
        }

        private fun outChannels() = min(2, channels)

        private fun decode(): Boolean {
            if (at < pcm.size || decoded) return false
            var moved = false
            if (!fed) {
                val input = decoder.dequeueInputBuffer(0)
                if (input >= 0) {
                    val time = extractor.sampleTime
                    val size = extractor.readSampleData(decoder.getInputBuffer(input)!!, 0)
                    if (size < 0 || time >= toUs) {
                        fed = true
                        decoder.queueInputBuffer(input, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    } else {
                        decoder.queueInputBuffer(input, 0, size, time, 0)
                        extractor.advance()
                    }
                    moved = true
                }
            }
            val info = MediaCodec.BufferInfo()
            val index = decoder.dequeueOutputBuffer(info, if (moved) 0 else WAIT_US)
            if (index < 0) return moved || index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED
            if (info.size > 0 && info.presentationTimeUs in fromUs until toUs) take(decoder.getOutputBuffer(index)!!, info)
            decoder.releaseOutputBuffer(index, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) decoded = true
            return true
        }

        private fun take(data: ByteBuffer, info: MediaCodec.BufferInfo) {
            if (encoder == null) start(decoder.outputFormat)
            data.position(info.offset)
            data.limit(info.offset + info.size)
            val shorts = data.order(ByteOrder.nativeOrder()).asShortBuffer()
            val frames = shorts.remaining() / channels
            val out = outChannels()
            pcm = ByteArray(frames * out * 2)
            at = 0
            for (frame in 0 until frames) {
                for (channel in 0 until out) {
                    var value = shorts.get(frame * channels + channel).toInt()
                    // The middle of surround sound is where people speak.
                    if (channels > 2) value = ((value + .7f * shorts.get(frame * channels + 2)) / 1.7f).toInt()
                    val place = (frame * out + channel) * 2
                    pcm[place] = value.toByte()
                    pcm[place + 1] = (value shr 8).toByte()
                }
            }
        }

        private fun start(decoded: MediaFormat) {
            rate = decoded.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            channels = decoded.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            check(rate in 8000..96000 && channels in 1..8)
            val wanted = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, rate, outChannels())
            wanted.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            wanted.setInteger(MediaFormat.KEY_BIT_RATE, 64_000 * outChannels())
            encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC).apply {
                configure(wanted, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                start()
            }
        }

        override fun close() {
            decoder.release()
            encoder?.release()
            super.close()
        }
    }

    /** A codec that stays silent must not hold the user for ever. */
    private class Idle(private val checkCancelled: () -> Unit) {
        private var since = SystemClock.uptimeMillis()

        fun reset() {
            checkCancelled()
            since = SystemClock.uptimeMillis()
        }

        fun again() {
            checkCancelled()
            check(SystemClock.uptimeMillis() - since < MAX_IDLE_MS)
        }
    }

    private companion object {
        const val MAX_PIXELS = 4096L * 4096
        const val WAIT_US = 5_000L
        const val MAX_IDLE_MS = 10_000L

        fun select(extractor: MediaExtractor, kind: String): MediaFormat? {
            for (track in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(track)
                if (format.getString(MediaFormat.KEY_MIME).orEmpty().startsWith(kind)) {
                    extractor.selectTrack(track)
                    return format
                }
            }
            return null
        }

        /** What an encoder made, without the part that describes the track. */
        fun sampleOf(data: ByteBuffer, info: MediaCodec.BufferInfo): Sample? {
            if (info.size <= 0 || info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) return null
            data.position(info.offset)
            data.limit(info.offset + info.size)
            val bytes = ByteBuffer.allocate(info.size)
            bytes.put(data)
            bytes.position(0)
            val copy = MediaCodec.BufferInfo()
            val flags = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM.inv()
            copy.set(0, info.size, info.presentationTimeUs, flags)
            return Sample(bytes, copy)
        }

        init {
            System.loadLibrary("2pchat_preview")
        }

        @JvmStatic
        external fun memoryFileNative(): Int

        @JvmStatic
        external fun draftNative(file: Int): Long
    }
}
