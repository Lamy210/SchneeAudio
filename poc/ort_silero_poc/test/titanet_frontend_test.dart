import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_poc_ort_silero/titanet_frontend.dart';
import 'package:test/test.dart';

void main() {
  group('titanet frontend contract', () {
    test('short inputs rejected instead of degenerate mel', () {
      for (final n in [0, 1, 159, 160, 319]) {
        expect(
          () => frontend(Float32List(n)),
          throwsArgumentError,
          reason: 'N=$n must be rejected (< 2 hops)',
        );
      }
    });

    test('320 samples -> exactly 2 valid frames, exact length mel', () {
      final signal = Float32List.fromList(
          [for (var i = 0; i < 320; i++) math.sin(i * 0.1)]);
      final fe = frontend(signal);
      expect(fe.frames, 2);
      expect(fe.mel.length, 80 * 2);
    });

    test('8000 samples -> 50 frames (floor(N/160))', () {
      final signal = Float32List.fromList(
          [for (var i = 0; i < 8000; i++) math.sin(i * 0.05)]);
      final fe = frontend(signal);
      expect(fe.frames, 50);
      expect(fe.mel.length, 80 * 50);
    });
  });
}
