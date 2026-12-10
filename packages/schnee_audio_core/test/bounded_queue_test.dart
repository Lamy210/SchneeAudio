import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

void main() {
  group('SimpleCancellationToken', () {
    test('starts uncancelled; cancel() is idempotent and throws afterwards',
        () {
      final token = SimpleCancellationToken();
      expect(token.isCancelled, isFalse);
      token.throwIfCancelled(); // must not throw

      token.cancel();
      token.cancel();
      expect(token.isCancelled, isTrue);
      expect(token.throwIfCancelled, throwsA(isA<CancellationError>()));
    });
  });

  group('InMemoryBoundedQueue', () {
    test('capacity must be positive (unbounded queues are forbidden)', () {
      expect(() => InMemoryBoundedQueue<int>(capacity: 0), throwsArgumentError);
      expect(
          () => InMemoryBoundedQueue<int>(capacity: -3), throwsArgumentError);
    });

    test('FIFO order, length and isFull', () async {
      final q = InMemoryBoundedQueue<int>(capacity: 2);
      expect(await q.enqueue(1), isTrue);
      expect(q.isFull, isFalse);
      expect(await q.enqueue(2), isTrue);
      expect(q.length, 2);
      expect(q.isFull, isTrue);
      expect(await q.dequeue(), 1);
      expect(await q.dequeue(), 2);
      expect(await q.dequeue(), isNull);
    });

    test('reject policy (default) throws BufferOverflowError when full',
        () async {
      final q = InMemoryBoundedQueue<int>(
        capacity: 1,
        streamId: 'mic',
        formatRevision: 4,
      );
      await q.enqueue(1);
      await expectLater(
        q.enqueue(2),
        throwsA(isA<BufferOverflowError>()
            .having((e) => e.streamId, 'streamId', 'mic')
            .having((e) => e.formatRevision, 'formatRevision', 4)),
      );
      expect(await q.dequeue(), 1, reason: 'queued item must be preserved');
    });

    test('dropOldest evicts oldest, notifies onDrop, accepts new item',
        () async {
      final dropped = <int>[];
      final q = InMemoryBoundedQueue<int>(
        capacity: 2,
        dropPolicy: DropPolicy.dropOldest,
        onDrop: dropped.add,
      );
      await q.enqueue(1);
      await q.enqueue(2);
      expect(await q.enqueue(3), isTrue);
      expect(dropped, [1]);
      expect(await q.dequeue(), 2);
      expect(await q.dequeue(), 3);
    });

    test('dropNewest rejects incoming item, notifies, returns false', () async {
      final dropped = <int>[];
      final q = InMemoryBoundedQueue<int>(
        capacity: 1,
        dropPolicy: DropPolicy.dropNewest,
        onDrop: dropped.add,
      );
      await q.enqueue(1);
      expect(await q.enqueue(2), isFalse);
      expect(dropped, [2]);
      expect(await q.dequeue(), 1);
    });

    test('dispose is idempotent; use after dispose throws StateError',
        () async {
      final q = InMemoryBoundedQueue<int>(capacity: 2);
      await q.enqueue(1);
      await q.dispose();
      await q.dispose();
      expect(q.isDisposed, isTrue);
      expect(q.length, 0);
      await expectLater(q.enqueue(2), throwsStateError);
      await expectLater(q.dequeue(), throwsStateError);
    });
  });
}
