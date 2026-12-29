package org.twopchat.twopchat_preview

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import kotlin.concurrent.thread
import kotlin.math.abs
import kotlin.math.max

/** Plays and records for the conversation. Nothing is written to the disk. */
internal class MediaChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val textures: TextureRegistry,
) : AutoCloseable {
    private val channel = MethodChannel(messenger, "2pchat/media")
    private val worker = Executors.newSingleThreadExecutor()
    private val packs = SpeechPacks(activity)
    private val recognition = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val players = mutableMapOf<Int, Player>()
    private var last = 0
    private var recorder: Recorder? = null
    private var permission: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (_: Exception) {
                result.error("media", "Media operation failed", null)
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val player = players[call.argument<Int>("id")]
        when (call.method) {
            "open" -> {
                val id = ++last
                players[id] = Player(id, call, result)
            }
            "state" -> result.success(player?.state())
            "play" -> { player?.play(); result.success(null) }
            "pause" -> { player?.pause(); result.success(null) }
            "seek" -> { player?.seek(call.argument<Number>("at")!!.toInt()); result.success(null) }
            "speed" -> { player?.speed(call.argument<Double>("speed")!!.toFloat()); result.success(null) }
            "volume" -> { player?.volume(call.argument<Double>("volume")!!.toFloat()); result.success(null) }
            "close" -> {
                players.remove(call.argument<Int>("id"))?.close()
                keepScreen()
                result.success(null)
            }
            "speechLanguages" -> background(result) { packs.languages() }
            "speechReady" -> background(result) { packs.ready() }
            "speechPacks" -> background(result) {
                packs.list(call.argument<String>("locale")!!)
            }
            "speechDelete" -> background(result) {
                packs.delete(call.argument<String>("name")!!)
                null
            }
            "transcribe" -> {
                val language = call.argument<String>("language")
                val media = SealedMedia(call.argument<Number>("handle")!!.toLong())
                val assets = activity.assets
                recognition.execute {
                    val value = runCatching {
                        TinyAsr(assets, packs, language).use { asr ->
                            levels(media, asr)
                            asr.finish()
                        }
                    }
                    main.post {
                        value.fold({ result.success(it) }, { speechFailure(result, it) })
                    }
                }
            }
            "levels" -> {
                val media = SealedMedia(call.argument<Number>("handle")!!.toLong())
                background(result) { levels(media) }
            }
            "microphone" -> microphone(result)
            "recordStart" -> {
                recorder?.cancel()
                recorder = Recorder().also { it.start() }
                result.success(null)
            }
            "recordState" -> result.success(recorder?.state())
            "recordStop" -> {
                val current = recorder
                recorder = null
                background(result) { current?.stop() }
            }
            "recordCancel" -> {
                recorder?.cancel()
                recorder = null
                keepScreen()
                result.success(null)
            }
            "dictate" -> {
                val current = checkNotNull(recorder)
                val next = Dictation(activity.assets, packs, call.argument<String>("language")!!, current.speech)
                // Answered when the model is loaded, or when that failed.
                var answered = false
                current.dictate(next)
                keepScreen()
                next.start({ main.post { if (!answered) { answered = true; result.success(null) } } }) { end ->
                    main.post {
                        if (!answered) {
                            answered = true
                            end.fold({ result.success(null) }, { speechFailure(result, it) })
                        }
                        current.dictated(next, end)
                    }
                }
            }
            "recordHold" -> {
                recorder?.hold()
                keepScreen()
                result.success(null)
            }
            "dictateStop" -> {
                val current = checkNotNull(recorder)
                recorder = null
                keepScreen()
                current.finishDictation { end ->
                    // What was said is still there for when the model is.
                    if (end.exceptionOrNull() is MissingPack && recorder == null) recorder = current
                    end.fold({ result.success(it) }, { speechFailure(result, it) })
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun speechFailure(result: MethodChannel.Result, error: Throwable) {
        if (error is MissingPack) result.error("asrPack", "Missing language pack", error.details)
        else result.error("asr", "Transcription failed", null)
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) = worker.execute {
        val value = runCatching(work)
        main.post {
            value.fold({ result.success(it) }, { result.error("media", "Media operation failed", null) })
        }
    }

    private fun microphone(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || granted()) {
            result.success(true)
            return
        }
        if (permission != null) {
            result.success(false)
            return
        }
        permission = result
        activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), MICROPHONE)
    }

    private fun granted() = activity.checkCallingOrSelfPermission(Manifest.permission.RECORD_AUDIO) ==
        PackageManager.PERMISSION_GRANTED

    fun onRequestPermissionsResult(code: Int) {
        if (code != MICROPHONE) return
        permission?.success(granted())
        permission = null
    }

    /** A playing video keeps the screen on, and so does dictation. */
    private fun keepScreen() {
        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
        val needed = players.values.any { it.showing } || recorder?.dictating == true
        if (needed) activity.window.addFlags(flag) else activity.window.clearFlags(flag)
    }

    override fun close() {
        channel.setMethodCallHandler(null)
        players.values.forEach { it.close() }
        players.clear()
        recorder?.cancel()
        recorder = null
        keepScreen()
        permission = null
        worker.shutdown()
        recognition.shutdown()
    }

    private inner class Player(id: Int, call: MethodCall, opened: MethodChannel.Result) : AutoCloseable {
        private val video = call.argument<Boolean>("video") == true
        private val texture = if (video) textures.createSurfaceProducer() else null
        private val player = MediaPlayer()
        private var waiting: MethodChannel.Result? = opened
        private var prepared = false
        private var ended = false
        private var failed = false
        private var rate = 1f
        private var lastPosition = 0

        val showing get() = video && prepared && !failed && player.isPlaying

        init {
            try {
                val path = call.argument<String>("path")
                val handle = call.argument<Number>("handle")?.toLong() ?: 0
                if (path != null) player.setDataSource(path) else player.setDataSource(SealedMedia(handle))
                player.setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(if (video) AudioAttributes.CONTENT_TYPE_MOVIE else AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                player.setOnPreparedListener {
                    prepared = true
                    val width = max(1, player.videoWidth)
                    val height = max(1, player.videoHeight)
                    val turn = if (texture == null || texture.handlesCropAndRotation()) 0 else rotation(path, handle)
                    // The decoder fills it before the picture is turned.
                    if (turn % 180 == 0) texture?.setSize(width, height) else texture?.setSize(height, width)
                    texture?.let { player.setSurface(it.surface) }
                    texture?.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                        override fun onSurfaceAvailable() {
                            if (prepared && !failed) player.setSurface(texture.surface)
                        }

                        override fun onSurfaceCleanup() {
                            if (prepared && !failed) player.setSurface(null)
                        }
                    })
                    waiting?.success(
                        mapOf(
                            "id" to id, "texture" to texture?.id(), "duration" to player.duration,
                            "width" to player.videoWidth, "height" to player.videoHeight, "rotation" to turn,
                        ),
                    )
                    waiting = null
                }
                player.setOnCompletionListener {
                    ended = true
                    keepScreen()
                }
                player.setOnErrorListener { _, _, _ ->
                    // Before open returns an id, Dart cannot close this player.
                    val opening = waiting != null
                    fail()
                    if (opening && players.remove(id) === this) release()
                    keepScreen()
                    true
                }
                player.prepareAsync()
            } catch (error: Exception) {
                release()
                players.remove(id)
                waiting = null
                throw error
            }
        }

        private fun rotation(path: String?, handle: Long): Int {
            val extractor = MediaExtractor()
            return try {
                if (path != null) extractor.setDataSource(path) else extractor.setDataSource(SealedMedia(handle))
                (0 until extractor.trackCount).map(extractor::getTrackFormat)
                    .firstOrNull { it.getString(MediaFormat.KEY_MIME).orEmpty().startsWith("video/") }
                    ?.takeIf { it.containsKey(MediaFormat.KEY_ROTATION) }
                    ?.getInteger(MediaFormat.KEY_ROTATION) ?: 0
            } catch (_: Exception) {
                0
            } finally {
                extractor.release()
            }
        }

        private fun fail() {
            failed = true
            waiting?.error("media", "The file cannot be played", null)
            waiting = null
        }

        fun state(): Map<String, Any> {
            if (prepared && !failed) lastPosition = player.currentPosition
            return mapOf(
                "position" to lastPosition,
                "playing" to (prepared && !failed && player.isPlaying),
                "ended" to ended,
                "failed" to failed,
            )
        }

        fun play() {
            if (!prepared || failed) return
            ended = false
            player.start()
            applySpeed()
            keepScreen()
        }

        fun pause() {
            if (prepared && !failed && player.isPlaying) player.pause()
            keepScreen()
        }

        fun seek(at: Int) {
            if (!prepared || failed) return
            ended = false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                player.seekTo(at.toLong(), MediaPlayer.SEEK_CLOSEST)
            } else {
                player.seekTo(at)
            }
        }

        fun speed(value: Float) {
            rate = value
            if (prepared && !failed && player.isPlaying) applySpeed()
        }

        // Setting it starts a paused player, so only while it plays.
        private fun applySpeed() {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                runCatching { player.playbackParams = player.playbackParams.setSpeed(rate) }
            }
        }

        fun volume(value: Float) = player.setVolume(value, value)

        private fun release() {
            texture?.setCallback(null)
            player.release()
            texture?.release()
        }

        override fun close() {
            waiting?.error("media", "Closed", null)
            waiting = null
            failed = true
            release()
        }
    }

    /**
     * Records speech as AAC frames in memory. Capturing never waits for encoding, or a slow device
     * would lose sound.
     */
    private class Recorder {
        private val data = ByteArrayOutputStream()
        private val sizes = mutableListOf<Int>()
        private val levels = ByteArrayOutputStream()
        private val captured = LinkedBlockingQueue<ShortArray>()
        private var config = ByteArray(0)

        @Volatile private var running = true
        @Volatile private var dropped = false
        @Volatile private var failed = false
        @Volatile private var samples = 0L
        @Volatile private var level = 0
        private val workers = mutableListOf<Thread>()

        /** For dictation, which may begin at any time while recording. */
        val speech = Speech(RATE)
        private var dictation: Dictation? = null
        private var finished: Result<String>? = null
        private var waiting: ((Result<String>) -> Unit)? = null

        val dictating get() = running && dictation != null

        /** Turns the microphone off and keeps what was said, for a later [dictate]. */
        fun hold() {
            running = false
        }

        /** Goes on listening for words only. Called again, it hears everything in another language. */
        fun dictate(next: Dictation) {
            dictation?.cancel()
            dictation = next
            finished = null
            dropped = true
            captured.put(ShortArray(0)) // the encoder is not needed any more
        }

        fun dictated(by: Dictation, end: Result<String>) {
            if (by !== dictation) return
            finished = end
            waiting?.let {
                waiting = null
                if (end.exceptionOrNull() !is MissingPack) speech.clear()
                it(end)
            }
        }

        /** Stops the microphone and waits for the last words. */
        fun finishDictation(then: (Result<String>) -> Unit) {
            check(dictation != null)
            running = false
            waiting = then
            finished?.let { dictated(dictation!!, it) }
        }

        @SuppressLint("MissingPermission") // Dart asks first; without it the recorder does not start.
        fun start() {
            val size = max(AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), 2 * RATE)
            val input = AudioRecord(
                MediaRecorder.AudioSource.MIC, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size,
            )
            check(input.state == AudioRecord.STATE_INITIALIZED)
            workers += thread(name = "2PChat-Recorder") {
                Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
                guarded { capture(input) }
                input.release()
                speech.end()
                captured.put(ShortArray(0)) // the end
            }
            workers += thread(name = "2PChat-Encoder") { guarded(::encode) }
        }

        private fun guarded(work: () -> Unit) {
            try {
                work()
            } catch (_: Exception) {
                failed = true
                running = false
            }
        }

        private fun capture(input: AudioRecord) {
            input.startRecording()
            var window = 0
            var counted = 0
            while (running && samples < MAX_SAMPLES) {
                val pcm = ShortArray(FRAME)
                var filled = 0
                while (filled < FRAME) {
                    val got = input.read(pcm, filled, FRAME - filled)
                    check(got > 0)
                    filled += got
                }
                var peak = 0
                for (value in pcm) peak = max(peak, abs(value.toInt()))
                level = peak shr 7
                window = max(window, peak)
                counted += FRAME
                if (counted >= WINDOW) {
                    levels.write(min255(window shr 7))
                    window = 0
                    counted -= WINDOW
                }
                samples += FRAME
                speech.add(pcm)
                if (!dropped) captured.put(pcm)
            }
            input.stop()
        }

        private fun encode() {
            val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, RATE, 1).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, 48_000)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 2 * FRAME)
            }
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            try {
                codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                codec.start()
                val bytes = ByteArray(2 * FRAME)
                var done = 0L
                while (!dropped) {
                    val pcm = captured.take()
                    if (pcm.isEmpty()) break
                    for (i in pcm.indices) {
                        val value = pcm[i].toInt()
                        bytes[2 * i] = value.toByte()
                        bytes[2 * i + 1] = (value shr 8).toByte()
                    }
                    pcm.fill(0)
                    feed(codec, bytes, done)
                    done += FRAME
                    drain(codec, false)
                }
                bytes.fill(0)
                if (!dropped) {
                    feed(codec, null, done)
                    drain(codec, true)
                }
            } finally {
                codec.release()
            }
        }

        private fun feed(codec: MediaCodec, pcm: ByteArray?, at: Long) {
            val index = codec.dequeueInputBuffer(5_000_000)
            check(index >= 0)
            val time = at * 1_000_000 / RATE
            if (pcm == null) {
                codec.queueInputBuffer(index, 0, 0, time, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                return
            }
            codec.getInputBuffer(index)!!.put(pcm)
            codec.queueInputBuffer(index, 0, pcm.size, time, 0)
        }

        private fun drain(codec: MediaCodec, all: Boolean) {
            val info = MediaCodec.BufferInfo()
            while (true) {
                val index = codec.dequeueOutputBuffer(info, if (all) 5_000_000 else 0)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) continue
                if (index < 0) return
                val frame = ByteArray(info.size)
                codec.getOutputBuffer(index)!!.apply { position(info.offset) }.get(frame)
                codec.releaseOutputBuffer(index, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                    config = frame
                } else if (frame.isNotEmpty()) {
                    data.write(frame)
                    sizes += frame.size
                }
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
            }
        }

        fun state(): Map<String, Any?> = mapOf(
            "millis" to samples * 1000 / RATE, "level" to min255(level), "failed" to (failed || finished?.isFailure == true),
            "text" to dictation?.text,
        )

        fun stop(): Map<String, Any>? {
            running = false
            workers.forEach { it.join(60_000) }
            speech.clear()
            if (workers.any { it.isAlive } || failed || sizes.isEmpty() || config.isEmpty()) return null
            return mapOf(
                "config" to config, "data" to data.toByteArray(), "sizes" to sizes.toIntArray(), "rate" to RATE,
                "levels" to levels.toByteArray(), "millis" to samples * 1000 / RATE,
            )
        }

        fun cancel() {
            dropped = true
            running = false
            dictation?.cancel()
            speech.clear()
        }
    }

    private companion object {
        const val MICROPHONE = 10426
        const val RATE = 44_100
        const val FRAME = 1024
        const val WINDOW = RATE / 20
        const val MAX_SAMPLES = 10L * 60 * RATE
        const val MAX_LEVELS = 20 * 60 * 20 // twenty minutes

        fun min255(value: Int) = if (value > 255) 255 else value

        /** The loudness of each 50 ms and the length, decoded from a recording. */
        fun levels(media: SealedMedia, asr: TinyAsr? = null): Map<String, Any> {
            val extractor = MediaExtractor()
            var codec: MediaCodec? = null
            try {
                extractor.setDataSource(media)
                val track = (0 until extractor.trackCount).first {
                    extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME).orEmpty().startsWith("audio/")
                }
                extractor.selectTrack(track)
                val format = extractor.getTrackFormat(track)
                val decoder = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
                codec = decoder
                decoder.configure(format, null, null, 0)
                decoder.start()
                var output = format
                var complete = false
                var window = decoderWindow(format)
                val out = ByteArrayOutputStream()
                val info = MediaCodec.BufferInfo()
                var peak = 0
                var counted = 0
                var fed = false
                var idle = 0
                var total = 0L
                var perSecond = window * 20
                var seconds = 0.0
                while (out.size() < MAX_LEVELS && idle < 300) {
                    if (!fed) {
                        val input = decoder.dequeueInputBuffer(0)
                        if (input >= 0) {
                            val size = extractor.readSampleData(decoder.getInputBuffer(input)!!, 0)
                            if (size < 0) {
                                decoder.queueInputBuffer(input, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                fed = true
                            } else {
                                decoder.queueInputBuffer(input, 0, size, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }
                    val index = decoder.dequeueOutputBuffer(info, 10_000)
                    if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        output = decoder.outputFormat
                        window = decoderWindow(output)
                        perSecond = window * 20
                        continue
                    }
                    if (index < 0) {
                        idle++
                        continue
                    }
                    idle = 0
                    val pcm = decoder.getOutputBuffer(index)!!.order(java.nio.ByteOrder.LITTLE_ENDIAN)
                    pcm.position(info.offset)
                    pcm.limit(info.offset + info.size)
                    val shorts = pcm.asShortBuffer()
                    if (asr != null) {
                        seconds += shorts.remaining().toDouble() / perSecond
                        require(seconds <= 605)
                        if (shorts.hasRemaining()) asr.accept(output, shorts)
                    } else while (shorts.hasRemaining()) {
                        peak = max(peak, abs(shorts.get().toInt()))
                        total++
                        if (++counted >= window) {
                            out.write(min255(peak shr 7))
                            peak = 0
                            counted = 0
                        }
                    }
                    decoder.releaseOutputBuffer(index, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                        complete = true
                        break
                    }
                }
                check(asr == null || complete)
                if (counted > 0) out.write(min255(peak shr 7))
                return mapOf("levels" to out.toByteArray(), "millis" to total * 1000 / perSecond)
            } finally {
                codec?.release()
                extractor.release()
            }
        }

        private fun decoderWindow(format: MediaFormat): Int {
            val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            require(rate in 4000..192_000 && channels in 1..8)
            return rate * channels / 20
        }
    }
}
