/// Fixed-capacity PCM ring buffer with explicit loss accounting.
///
/// This is the connection-independent contract for the capture data
/// path (Lane 3): a Native shim owns the realtime callback and writes
/// into an equivalent native ring; the Dart consumer drains it. This
/// pure-Dart implementation is the reference model and PoC harness for
/// that contract — its position/loss semantics must match the native
/// ring exactly (verified in PoC, NOT_RUN today).
///
/// Invariants:
/// - Storage is a fixed Uint8List of capacityFrames * bytesPerFrame.
/// - Absolute positions are monotonic sample-frame indices; unread
///   data overwritten by new writes is LOST and counted, never hidden.
/// - A drain after loss reports lostFramesSinceLastRead exactly once.
library;

import 'dart:typed_data';

/// Cumulative ring-buffer counters.
class RingBufferStats {
  final int writtenFrames;
  final int readFrames;
  final int droppedFrames;
  final int dropEvents;

  const RingBufferStats({
    required this.writtenFrames,
    required this.readFrames,
    required this.droppedFrames,
    required this.dropEvents,
  });

  @override
  String toString() => 'RingBufferStats(written=$writtenFrames, '
      'read=$readFrames, dropped=$droppedFrames, events=$dropEvents)';
}

/// Result of one drain from [PcmRingBuffer].
class RingDrainResult {
  /// Copied PCM bytes (length = frames * bytesPerFrame).
  final Uint8List bytes;

  /// Absolute sample-frame position of the first drained frame.
  final int startPosition;

  /// Frames lost (overwritten unread) since the previous drain.
  final int lostFramesSinceLastRead;

  const RingDrainResult({
    required this.bytes,
    required this.startPosition,
    required this.lostFramesSinceLastRead,
  });
}

/// Fixed-size ring of PCM sample frames stored as raw bytes.
class PcmRingBuffer {
  final int capacityFrames;
  final int bytesPerFrame;

  final Uint8List _storage;

  int _absoluteWritten = 0;
  int _absoluteRead = 0;
  int _pendingLost = 0;

  int _writtenFrames = 0;
  int _readFrames = 0;
  int _droppedFrames = 0;
  int _dropEvents = 0;

  factory PcmRingBuffer({
    required int capacityFrames,
    required int bytesPerFrame,
  }) {
    if (capacityFrames <= 0) {
      throw ArgumentError.value(
          capacityFrames, 'capacityFrames', 'must be positive');
    }
    if (bytesPerFrame <= 0) {
      throw ArgumentError.value(
          bytesPerFrame, 'bytesPerFrame', 'must be positive');
    }
    if (capacityFrames * bytesPerFrame > (1 << 28)) {
      throw ArgumentError.value(capacityFrames, 'capacityFrames',
          'ring storage exceeds the 256 MiB sanity bound');
    }
    return PcmRingBuffer._(capacityFrames, bytesPerFrame);
  }

  PcmRingBuffer._(this.capacityFrames, this.bytesPerFrame)
      : _storage = Uint8List(capacityFrames * bytesPerFrame);

  /// Frames currently buffered and readable.
  int get availableFrames => _absoluteWritten - _absoluteRead;

  /// Absolute write position (ring-local frame index of the next write).
  int get absoluteWrittenFrames => _absoluteWritten;

  /// Absolute read position (ring-local frame index of the next unread frame).
  int get absoluteReadFrames => _absoluteRead;

  bool get isFull => availableFrames >= capacityFrames;

  RingBufferStats get stats => RingBufferStats(
        writtenFrames: _writtenFrames,
        readFrames: _readFrames,
        droppedFrames: _droppedFrames,
        dropEvents: _dropEvents,
      );

  int _indexOf(int absoluteFrame) => absoluteFrame % capacityFrames;

  /// Writes [bytes] (whole frames only). Returns how many frames were
  /// lost by this write (previously unread data overwritten, plus any
  /// oversized tail of this write itself beyond capacity).
  int write(Uint8List bytes) {
    if (bytes.length % bytesPerFrame != 0) {
      throw ArgumentError.value(bytes.length, 'bytes',
          'length must be a multiple of bytesPerFrame ($bytesPerFrame)');
    }
    final frames = bytes.length ~/ bytesPerFrame;
    if (frames == 0) {
      return 0;
    }
    // Only the last capacityFrames of an oversized write can be kept.
    final skip = frames > capacityFrames ? frames - capacityFrames : 0;
    final kept = frames - skip;
    final byteOffset = skip * bytesPerFrame;
    int written = 0;
    while (written < kept) {
      final absPos = _absoluteWritten + skip + written;
      final slot = _indexOf(absPos);
      final chunkFrames = _min(kept - written, capacityFrames - slot);
      _storage.setRange(
        slot * bytesPerFrame,
        (slot + chunkFrames) * bytesPerFrame,
        bytes,
        byteOffset + written * bytesPerFrame,
      );
      written += chunkFrames;
    }
    _absoluteWritten += frames;
    _writtenFrames += frames;
    // Lost = unread beyond capacity. This already includes any
    // skipped head of an oversized write (those absolute positions
    // are jumped over by the read-position advance below), so they
    // must not be counted twice.
    var lost = 0;
    final unread = _absoluteWritten - _absoluteRead;
    if (unread > capacityFrames) {
      lost = unread - capacityFrames;
      _absoluteRead += lost;
    }
    if (lost > 0) {
      _pendingLost += lost;
      _droppedFrames += lost;
      _dropEvents++;
    }
    return lost;
  }

  /// Drains up to [maxFrames] frames in order.
  RingDrainResult drain(int maxFrames) {
    if (maxFrames < 0) {
      throw ArgumentError.value(maxFrames, 'maxFrames', 'must be >= 0');
    }
    final n = _min(maxFrames, availableFrames);
    if (n == 0) {
      // A zero-frame drain reads nothing and must NOT consume the
      // pending loss report; the next non-empty drain reports it.
      return RingDrainResult(
        bytes: Uint8List(0),
        startPosition: _absoluteRead,
        lostFramesSinceLastRead: 0,
      );
    }
    final out = Uint8List(n * bytesPerFrame);
    var done = 0;
    while (done < n) {
      final slot = _indexOf(_absoluteRead + done);
      final chunkFrames = _min(n - done, capacityFrames - slot);
      out.setRange(
        done * bytesPerFrame,
        (done + chunkFrames) * bytesPerFrame,
        _storage,
        slot * bytesPerFrame,
      );
      done += chunkFrames;
    }
    final result = RingDrainResult(
      bytes: out,
      startPosition: _absoluteRead,
      lostFramesSinceLastRead: _pendingLost,
    );
    _absoluteRead += n;
    _readFrames += n;
    _pendingLost = 0;
    return result;
  }

  /// Discards all buffered data and resets absolute positions to 0.
  /// Used on format change (new clock). Returns discarded frames.
  int resetPositions() {
    final discarded = availableFrames;
    if (discarded > 0) {
      _droppedFrames += discarded;
      _dropEvents++;
    }
    // The discard is reported to the caller via the return value, so
    // any unreported pending loss from the old epoch is cleared here:
    // it must not leak into the new epoch's first drain (positions
    // restart at 0 and old-epoch losses would double-report).
    _pendingLost = 0;
    _absoluteWritten = 0;
    _absoluteRead = 0;
    return discarded;
  }

  static int _min(int a, int b) => a < b ? a : b;
}
