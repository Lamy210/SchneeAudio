package com.example.flutter_recording_poc

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.content.ComponentCallbacks2
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.PowerManager
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.ArrayDeque

/**
 * ISOLATED PoC plugin (not a product dependency).
 *
 * Two drain modes for ADR-009 comparison (same producer):
 * - "ffi": AudioRecord read loop (Kotlin-owned thread, direct
 *   ByteBuffer) -> JNI -> shared C ring; Dart drains via FFI.
 * - "channel": read loop appends chunks to a BOUNDED queue (oldest
 *   dropped and counted when full); Dart drains via MethodChannel
 *   "drainPcm" which returns {bytes, lostFrames, startPosition}.
 *
 * Loss accounting authority (ADR-009): the drain result (take_lost /
 * lostFrames) is the single source of truth; gap events are
 * notifications only and must not be double-counted with drain loss.
 *
 * Control: MethodChannel "schnee_poc/control".
 * Events: EventChannel "schnee_poc/events" (posted to main thread).
 */
class FlutterRecordingPocPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    private lateinit var control: MethodChannel
    private var events: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private var appContext: Context? = null
    private var trimCallbacks: ComponentCallbacks2? = null

    private var recorder: AudioRecord? = null
    private var thread: Thread? = null
    @Volatile private var running = false
    private var mode: String = "ffi"
    private var channels: Int = 1
    private var actualSampleRate: Int = 0

    // Channel-mode bounded queue (comparison baseline).
    private val chunkQueue = ArrayDeque<ByteArray>()
    private val maxQueuedChunks = 256
    @Volatile private var channelFramesWritten = 0L
    @Volatile private var ffiFramesWritten = 0L
    @Volatile private var channelFramesLost = 0L
    private var channelLostSinceDrain = 0L
    private var channelDeliveredFrames = 0L

    companion object {
        init {
            try {
                System.loadLibrary("schnee_poc_ring")
            } catch (e: UnsatisfiedLinkError) {
                // FFI mode unavailable on this build; channel mode still works.
            }
        }
    }

    private external fun nativeEnqueue(buf: ByteBuffer, len: Int): Int
    private external fun nativeInit(capacityFrames: Int, bytesPerFrame: Int)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        control = MethodChannel(binding.binaryMessenger, "schnee_poc/control")
        control.setMethodCallHandler(this)
        val ec = EventChannel(binding.binaryMessenger, "schnee_poc/events")
        ec.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                eventSink = sink
            }

            override fun onCancel(args: Any?) {
                eventSink = null
            }
        })
        events = ec
        // OS memory-pressure bridge for the device-eval app: posts
        // structured memoryPressure events (host-verifiable only as
        // builds; device delivery is NOT_RUN).
        appContext = binding.applicationContext
        val callbacks = object : ComponentCallbacks2 {
            override fun onTrimMemory(level: Int) {
                val name = when {
                    level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL ->
                        "critical"
                    level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW ->
                        "degraded"
                    else -> return
                }
                postEvent(mapOf("type" to "memoryPressure", "level" to name))
            }
            override fun onLowMemory() {
                postEvent(mapOf("type" to "memoryPressure", "level" to "critical"))
            }
            override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {}
        }
        trimCallbacks = callbacks
        appContext?.registerComponentCallbacks(callbacks)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        trimCallbacks?.let { appContext?.unregisterComponentCallbacks(it) }
        trimCallbacks = null
        appContext = null
        control.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        stopRecording()
    }

    private fun thermalStatusName(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return "unavailable"
        val pm = appContext?.getSystemService(Context.POWER_SERVICE) as? PowerManager
            ?: return "unavailable"
        return when (pm.currentThermalStatus) {
            PowerManager.THERMAL_STATUS_NONE -> "nominal"
            PowerManager.THERMAL_STATUS_LIGHT -> "light"
            PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
            PowerManager.THERMAL_STATUS_SEVERE -> "severe"
            PowerManager.THERMAL_STATUS_CRITICAL -> "critical"
            PowerManager.THERMAL_STATUS_EMERGENCY -> "emergency"
            PowerManager.THERMAL_STATUS_SHUTDOWN -> "shutdown"
            else -> "unavailable"
        }
    }

    private fun postEvent(event: Map<String, Any?>) {
        mainHandler.post { eventSink?.success(event) }
    }

    private fun currentFormatMap(): Map<String, Any> = mapOf(
        "mode" to mode,
        "sampleRate" to actualSampleRate,
        "channels" to channels,
        "encoding" to "pcm16",
    )

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> {
                if (running) {
                    // Already running: report the ACTUAL current format
                    // (never silently claim the requested parameters).
                    result.success(currentFormatMap())
                    return
                }
                val m = call.argument<String>("mode") ?: "ffi"
                val rate = call.argument<Int>("sampleRate") ?: 16000
                val ch = call.argument<Int>("channels") ?: 1
                try {
                    startRecording(m, rate, ch)
                    result.success(currentFormatMap())
                } catch (e: Exception) {
                    result.error("START_FAILED", e.message, null)
                }
            }
            "stop" -> result.success(stopRecording())
            "drainPcm" -> {
                val maxBytes = call.argument<Int>("maxBytes") ?: 0
                result.success(drainChannelQueue(maxBytes))
            }
            "getThermalStatus" -> result.success(thermalStatusName())
            else -> result.notImplemented()
        }
    }

    private fun startRecording(modeArg: String, sampleRate: Int, channelCount: Int) {
        check(thread?.isAlive != true) { "previous recorder thread still exiting" }
        mode = modeArg
        channels = channelCount
        val channelConfig =
            if (channelCount == 2) AudioFormat.CHANNEL_IN_STEREO
            else AudioFormat.CHANNEL_IN_MONO
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate, channelConfig, AudioFormat.ENCODING_PCM_16BIT,
        )
        require(minBuf > 0) { "getMinBufferSize returned $minBuf" }
        val rec = AudioRecord.Builder()
            .setAudioSource(MediaRecorder.AudioSource.MIC)
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(sampleRate)
                    .setChannelMask(channelConfig)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build(),
            )
            .setBufferSizeInBytes(minBuf * 2)
            .build()
        require(rec.state == AudioRecord.STATE_INITIALIZED) {
            "AudioRecord not initialized (permission missing?)"
        }
        recorder = rec
        actualSampleRate = rec.sampleRate
        channels = rec.channelCount
        val frameBytes = channels * 2
        if (mode == "ffi") {
            try {
                nativeInit(96000, frameBytes)
            } catch (e: UnsatisfiedLinkError) {
                // Native ring unavailable; enqueue attempts fail soft.
            } catch (e: Throwable) {
                rec.release()
                recorder = null
                throw IllegalStateException("nativeInit failed", e)
            }
        }
        synchronized(chunkQueue) { chunkQueue.clear() }
        channelFramesWritten = 0
        ffiFramesWritten = 0
        channelFramesLost = 0
        channelLostSinceDrain = 0
        channelDeliveredFrames = 0
        running = true
        val direct = ByteBuffer.allocateDirect(minBuf)
        thread = Thread {
            try {
                rec.startRecording()
            } catch (e: Exception) {
                running = false
                postEvent(mapOf("type" to "error", "reason" to "recorderStartFailed:${e.message}"))
                rec.release()
                return@Thread
            }
            var consecutiveErrors = 0
            while (running) {
                val read = rec.read(direct, direct.capacity())
                if (read <= 0) {
                    consecutiveErrors++
                    if (consecutiveErrors == 10) {
                        postEvent(
                            mapOf(
                                "type" to "error",
                                "reason" to "audioRecordReadError",
                                "code" to read.toLong(),
                            ),
                        )
                    }
                    try {
                        Thread.sleep(5)
                    } catch (e: InterruptedException) {
                        break
                    }
                    continue
                }
                consecutiveErrors = 0
                val frameBytes = channels * 2
                val frames = read / frameBytes
                if (mode == "ffi") {
                    try {
                        val lost = nativeEnqueue(direct, frames * frameBytes)
                        ffiFramesWritten += (if (lost < 0) 0 else frames - lost).toLong()
                        if (lost > 0) {
                            postEvent(
                                mapOf(
                                    "type" to "gap",
                                    "lostFrames" to lost.toLong(),
                                    "reason" to "ringBufferOverflow",
                                ),
                            )
                        }
                    } catch (e: UnsatisfiedLinkError) {
                        channelFramesLost += frames.toLong()
                    }
                } else {
                    val copy = ByteArray(read)
                    val dup = direct.duplicate()
                    dup.get(copy)
                    synchronized(chunkQueue) {
                        if (chunkQueue.size >= maxQueuedChunks) {
                            val dropped = chunkQueue.poll()
                            val droppedFrames = dropped.size / frameBytes
                            channelFramesLost += droppedFrames.toLong()
                            channelLostSinceDrain += droppedFrames.toLong()
                        }
                        chunkQueue.add(copy)
                    }
                    channelFramesWritten += frames.toLong()
                }
            }
            try {
                rec.stop()
            } catch (e: Exception) {
                // already stopped
            }
            rec.release()
        }.apply { name = "schnee-poc-recorder"; start() }
    }

    private fun drainChannelQueue(maxBytes: Int): Map<String, Any> {
        // Entire drain (start position, delivery, loss snapshot+reset)
        // is atomic under the queue lock, mirroring the Swift queue
        // confinement: a producer drop racing this drain is either
        // fully before (counted in startPosition/lost) or fully after.
        synchronized(chunkQueue) {
            val startPosition = channelDeliveredFrames + channelLostSinceDrain
            val out = mutableListOf<Byte>()
            var deliveredFrames = 0L
            while (chunkQueue.size > 0 && out.size < maxBytes) {
                val chunk = chunkQueue.poll()
                val remaining = maxBytes - out.size
                if (chunk.size <= remaining) {
                    chunk.forEach { out.add(it) }
                    deliveredFrames += (chunk.size / (channels * 2)).toLong()
                } else {
                    for (i in 0 until remaining) out.add(chunk[i])
                    deliveredFrames += (remaining / (channels * 2)).toLong()
                    val remFrames = ((chunk.size - remaining) / (channels * 2)).toLong()
                    channelFramesLost += remFrames
                    channelLostSinceDrain += remFrames
                }
            }
            channelDeliveredFrames += deliveredFrames
            val lost = channelLostSinceDrain
            channelLostSinceDrain = 0
            return mapOf<String, Any>(
                "bytes" to ByteArray(out.size) { out[it] },
                "lostFrames" to lost,
                "startPosition" to startPosition,
            )
        }
    }

    private fun stopRecording(): Map<String, Any> {
        running = false
        // Stop the recorder FIRST so the blocking read returns, then
        // join. Clearing fields before the thread exits would race
        // the next start's nativeInit against the old thread.
        try {
            recorder?.stop()
        } catch (e: Exception) {
            // already stopped
        }
        val t = thread
        t?.join(2000)
        if (t?.isAlive == true) {
            postEvent(mapOf("type" to "error", "reason" to "recorderThreadDidNotExit"))
            // Keep thread reference: next start checks isAlive and refuses.
        } else {
            thread = null
            recorder = null
        }
        return mapOf(
            "mode" to mode,
            "framesWritten" to (channelFramesWritten + ffiFramesWritten),
            "framesLost" to channelFramesLost,
        )
    }
}
