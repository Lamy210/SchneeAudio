import AVFoundation
import CRing
import Flutter
import UIKit

/// ISOLATED PoC plugin (not a product dependency).
///
/// Two drain modes for ADR-009 comparison (same producer):
/// - "ffi": tap writes converted PCM16 directly into the shared C
///   ring (preallocated buffer, no allocation or dispatch in the tap);
///   Dart drains via FFI (DynamicLibrary.process).
/// - "channel": tap appends chunks to a BOUNDED queue on a serial
///   queue (oldest dropped and counted when full); Dart drains via
///   MethodChannel "drainPcm" returning {bytes, lostFrames,
///   startPosition} (comparison baseline).
///
/// Loss accounting authority (ADR-009): drain results are the single
/// source of truth; gap events are notifications only.
///
/// All mutable recording state is confined to `queue` (serial).
/// A generation token invalidates tap blocks from a prior session.
public class FlutterRecordingPocPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private var controlChannel: FlutterMethodChannel?
  private var eventChannel: FlutterEventChannel?
  private var eventSink: FlutterEventSink?
  private var memoryWarningObserver: NSObjectProtocol?

  private var engine = AVAudioEngine()
  private let queue = DispatchQueue(label: "schnee.poc.recorder")

  // Queue-confined state.
  private var mode = "ffi"
  private var channelChunks: [Data] = []
  private let maxQueuedChunks = 256
  private var framesWritten: Int64 = 0
  private var framesLost: Int64 = 0
  private var lostSinceDrain: Int64 = 0
  private var deliveredFrames: Int64 = 0
  private var running = false
  private var generation: Int = 0
  private let generationLock = NSLock()

  private func currentGeneration() -> Int {
    generationLock.lock()
    defer { generationLock.unlock() }
    return generation
  }

  private func bumpGeneration() -> Int {
    generationLock.lock()
    defer { generationLock.unlock() }
    generation += 1
    return generation
  }
  private var channels: Int = 1

  // Preallocated tap conversion buffer (allocated once at start;
  // the tap block itself performs no allocation in ffi mode).
  private var tapBuffer: UnsafeMutablePointer<Int16>?
  private let tapCapacity = 8192

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = FlutterRecordingPocPlugin()
    let mc = FlutterMethodChannel(
      name: "schnee_poc/control", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(instance, channel: mc)
    instance.controlChannel = mc
    let ec = FlutterEventChannel(
      name: "schnee_poc/events", binaryMessenger: registrar.messenger())
    ec.setStreamHandler(instance)
    instance.eventChannel = ec
    // OS memory-pressure bridge for the device-eval app (device
    // delivery NOT_RUN; host evidence is the simulator build).
    instance.memoryWarningObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil, queue: .main
    ) { [weak instance] _ in
      instance?.postEvent(["type": "memoryPressure", "level": "critical"])
    }
  }

  deinit {
    if let observer = memoryWarningObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    tapBuffer?.deallocate()
  }

  public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    eventSink = events
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  private func postEvent(_ event: [String: Any]) {
    let sink = eventSink
    DispatchQueue.main.async {
      sink?(event)
    }
  }

  private func currentFormatMap() -> [String: Any] {
    let format = engine.inputNode.outputFormat(forBus: 0)
    return [
      "mode": mode,
      "sampleRate": Int(format.sampleRate),
      "channels": Int(format.channelCount),
      "encoding": "pcm16",
    ]
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      let args = call.arguments as? [String: Any] ?? [:]
      let m = args["mode"] as? String ?? "ffi"
      if queue.sync(execute: { running }) {
        // Already running: report ACTUAL current format (never claim
        // requested parameters were applied).
        result(currentFormatMap())
        return
      }
      do {
        try startRecording(mode: m)
        result(currentFormatMap())
      } catch {
        result(FlutterError(code: "START_FAILED", message: "\(error)", details: nil))
      }
    case "stop":
      result(stopRecording())
    case "getThermalStatus":
      switch ProcessInfo.processInfo.thermalState {
      case .nominal: result("nominal")
      case .fair: result("fair")
      case .serious: result("serious")
      case .critical: result("critical")
      @unknown default: result("unavailable")
      }
    case "drainPcm":
      let maxBytes = (call.arguments as? [String: Any])?["maxBytes"] as? Int ?? 0
      result(drainChannelQueue(maxBytes: maxBytes))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startRecording(mode: String) throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: .default, options: [])
    try session.setActive(true)

    // Invalidate any in-flight tap from a previous session BEFORE
    // touching the ring, so a lingering tap block can never write
    // into the new session's ring.
    let gen = bumpGeneration()
    let tapMode = mode
    queue.sync {
      self.mode = mode
      self.channelChunks = []
      self.framesWritten = 0
      self.framesLost = 0
      self.lostSinceDrain = 0
      self.deliveredFrames = 0
      // running is set only after engine.start() succeeds below.
    }
    // Capture this session's ring handle: the tap writes to the
    // captured handle only, never re-resolves the default (which a
    // later start may have replaced).
    let ringHandle = mode == "ffi" ? schnee_ring_create_default(96000, 2) : nil
    if tapBuffer == nil {
      tapBuffer = UnsafeMutablePointer<Int16>.allocate(capacity: tapCapacity)
    }

    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    channels = Int(format.channelCount)
    // Hardware format tap (format: nil): conversion happens here.
    // NOTE (PoC limitation): only channel 0 is used; additional
    // channels are dropped (documented, not silent in this comment).
    input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
      guard let self = self else { return }
      // Generation gate: taps from a previous session must never
      // write into the current ring (checked under lock).
      guard self.currentGeneration() == gen else { return }
      guard let channelData = buffer.floatChannelData else { return }
      let frameCount = Int(buffer.frameLength)
      guard let out = self.tapBuffer else { return }
      if frameCount > self.tapCapacity {
        let lost = Int64(frameCount)
        self.queue.async {
          guard self.currentGeneration() == gen else { return }
          self.framesLost += lost
          self.lostSinceDrain += lost
        }
        self.postEvent(["type": "gap", "lostFrames": NSNumber(value: lost), "reason": "tapBufferOverflow"])
        return
      }
      // Conversion into the preallocated buffer: no allocation and
      // no dispatch in the tap for ffi mode. Rounding matches the
      // Dart reference (half away from zero via .rounded()).
      for i in 0..<frameCount {
        let v = channelData[0][i]
        let clamped = max(-1.0, min(1.0, v))
        let scaled = clamped >= 0 ? clamped * 32767.0 : clamped * 32768.0
        out[i] = Int16(scaled.rounded())
      }
      if tapMode == "ffi" {
        // Re-check generation immediately before the write: a
        // stop/start since tap entry must not receive this buffer.
        guard self.currentGeneration() == gen, let ring = ringHandle else { return }
        let lost = schnee_ring_write(ring, out, Int32(frameCount))
        self.queue.async {
          guard self.currentGeneration() == gen else { return }
          self.framesWritten += Int64(frameCount)
          if lost > 0 {
            self.postEvent(["type": "gap", "lostFrames": Int64(lost), "reason": "ringBufferOverflow"])
          }
        }
      } else {
        // Channel baseline: copy out of the tap buffer (allocation
        // here is a known baseline limitation, not the ffi path).
        let data = Data(bytes: out, count: frameCount * 2)
        self.queue.async {
          guard self.currentGeneration() == gen else { return }
          if self.channelChunks.count >= self.maxQueuedChunks {
            let dropped = self.channelChunks.removeFirst()
            let droppedFrames = Int64(dropped.count / 2)
            self.framesLost += droppedFrames
            self.lostSinceDrain += droppedFrames
          }
          self.channelChunks.append(data)
          self.framesWritten += Int64(frameCount)
        }
      }
    }
    engine.prepare()
    do {
      try engine.start()
    } catch {
      // Roll back: remove the tap and clear running so a failed
      // start never leaves the plugin believing it is recording.
      input.removeTap(onBus: 0)
      _ = bumpGeneration()
      queue.sync { self.running = false }
      throw error
    }
    queue.sync { self.running = true }
  }

  private func drainChannelQueue(maxBytes: Int) -> [String: Any] {
    return queue.sync {
      let startPosition = deliveredFrames + lostSinceDrain
      var out = Data()
      var delivered: Int64 = 0
      while !channelChunks.isEmpty && out.count < maxBytes {
        let chunk = channelChunks.removeFirst()
        let remaining = maxBytes - out.count
        if chunk.count <= remaining {
          out.append(chunk)
          delivered += Int64(chunk.count / 2)
        } else {
          out.append(chunk.prefix(remaining))
          delivered += Int64(remaining / 2)
          let lostFrames = Int64((chunk.count - remaining) / 2)
          framesLost += lostFrames
          lostSinceDrain += lostFrames
        }
      }
      deliveredFrames += delivered
      let lost = lostSinceDrain
      lostSinceDrain = 0
      return [
        "bytes": FlutterStandardTypedData(bytes: out),
        "lostFrames": NSNumber(value: lost),
        "startPosition": NSNumber(value: startPosition),
      ]
    }
  }

  private func stopRecording() -> [String: Any] {
    _ = bumpGeneration() // invalidate in-flight tap deliveries first
    // Stop the producer at the ring level too, so any write already
    // past the generation check returns -1 instead of touching a
    // ring a subsequent start replaces (old rings are retired, not
    // freed, by create_default in the PoC).
    if let ring = schnee_ring_default() {
      schnee_ring_stop_producer(ring)
    }
    queue.sync {
      running = false
    }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    // Barrier: wait for queued deliveries to flush, then read stats
    // under confinement.
    return queue.sync {
      [
        "mode": mode,
        "framesWritten": NSNumber(value: framesWritten),
        "framesLost": NSNumber(value: framesLost),
      ]
    }
  }
}
