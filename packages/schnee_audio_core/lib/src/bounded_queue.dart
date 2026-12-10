/// In-memory implementations of the core execution contracts.
///
/// Pure Dart only: no I/O, no third-party dependencies.
library;

import 'dart:async';
import 'dart:collection';

import 'contracts.dart';

/// Simple cooperative [CancellationToken] backed by a boolean flag.
///
/// Processors check [isCancelled] before each step; [cancel] prevents
/// subsequent steps but does not interrupt an atomic operation in flight.
class SimpleCancellationToken implements CancellationToken {
  bool _isCancelled = false;
  final String? _streamId;
  final int? _formatRevision;

  SimpleCancellationToken({String? streamId, int? formatRevision})
      : _streamId = streamId,
        _formatRevision = formatRevision;

  /// Requests cancellation. Idempotent.
  void cancel() {
    _isCancelled = true;
  }

  @override
  bool get isCancelled => _isCancelled;

  @override
  void throwIfCancelled() {
    if (_isCancelled) {
      throw CancellationError(
          streamId: _streamId, formatRevision: _formatRevision);
    }
  }
}

/// FIFO bounded queue implementing the [BoundedQueue] contract.
///
/// Semantics (core-contracts.md Section 7.1):
/// - Capacity is fixed at construction; unbounded queues are forbidden.
/// - [DropPolicy.reject] (default): enqueue on a full queue throws
///   [BufferOverflowError].
/// - [DropPolicy.dropOldest]: the oldest item is evicted to make room.
/// - [DropPolicy.dropNewest]: the incoming item is dropped and enqueue
///   returns false.
/// - Drops are never silent: evicted/dropped items are reported to the
///   optional [onDrop] callback (and dropNewest is also signalled by the
///   false return value). The reject case is signalled by the exception.
///
/// After [dispose], enqueue/dequeue throw [StateError]. Dispose is
/// idempotent.
class InMemoryBoundedQueue<T> implements BoundedQueue<T> {
  final int _capacity;
  final DropPolicy _dropPolicy;

  /// Optional callback invoked with each dropped item (evicted oldest
  /// item for dropOldest, rejected incoming item for dropNewest).
  final void Function(T item)? onDrop;

  final String? _streamId;
  final int? _formatRevision;

  final Queue<T> _items = ListQueue<T>();
  final StreamController<T> _dropController = StreamController<T>.broadcast();
  bool _disposed = false;

  void _notifyDrop(T item) {
    if (!_dropController.isClosed) {
      _dropController.add(item);
    }
    // Callback runs AFTER the queue state transition has settled, so
    // a throwing callback cannot corrupt queue state. Callbacks must
    // not throw; if they do, the exception propagates to the enqueue
    // caller after the drop has been applied and streamed.
    onDrop?.call(item);
  }

  factory InMemoryBoundedQueue({
    required int capacity,
    DropPolicy dropPolicy = DropPolicy.reject,
    void Function(T item)? onDrop,
    String? streamId,
    int? formatRevision,
  }) {
    if (capacity <= 0) {
      throw ArgumentError.value(
          capacity, 'capacity', 'must be a positive integer');
    }
    return InMemoryBoundedQueue<T>._(
      capacity: capacity,
      dropPolicy: dropPolicy,
      onDrop: onDrop,
      streamId: streamId,
      formatRevision: formatRevision,
    );
  }

  InMemoryBoundedQueue._({
    required int capacity,
    required DropPolicy dropPolicy,
    this.onDrop,
    String? streamId,
    int? formatRevision,
  })  : _capacity = capacity,
        _dropPolicy = dropPolicy,
        _streamId = streamId,
        _formatRevision = formatRevision;

  /// Drop policy this queue was constructed with.
  DropPolicy get dropPolicy => _dropPolicy;

  /// Whether [dispose] has been called.
  bool get isDisposed => _disposed;

  @override
  int get capacity => _capacity;

  @override
  int get length => _items.length;

  @override
  bool get isFull => _items.length >= _capacity;

  @override
  Stream<T> get droppedItems => _dropController.stream;

  void _throwIfDisposed() {
    if (_disposed) {
      throw StateError('InMemoryBoundedQueue has been disposed');
    }
  }

  @override
  Future<bool> enqueue(T item) async {
    _throwIfDisposed();
    if (!isFull) {
      _items.add(item);
      return true;
    }
    switch (_dropPolicy) {
      case DropPolicy.reject:
        throw BufferOverflowError(
          message: 'Bounded queue is full (capacity=$_capacity)',
          streamId: _streamId,
          formatRevision: _formatRevision,
        );
      case DropPolicy.dropOldest:
        final evicted = _items.removeFirst();
        _items.add(item);
        _notifyDrop(evicted);
        return true;
      case DropPolicy.dropNewest:
        _notifyDrop(item);
        return false;
    }
  }

  @override
  Future<T?> dequeue() async {
    _throwIfDisposed();
    if (_items.isEmpty) {
      return null;
    }
    return _items.removeFirst();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    // Remaining items are discards: report each as a drop before
    // clearing so disposal can never silently lose queued audio.
    final remaining = _items.toList();
    _items.clear();
    for (final item in remaining) {
      _notifyDrop(item);
    }
    await _dropController.close();
  }
}
