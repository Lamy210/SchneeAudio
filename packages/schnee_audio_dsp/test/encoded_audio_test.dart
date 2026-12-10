import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

void main() {
  group('opusSamples48kToSource', () {
    test('exact rational conversions with round-half-up', () {
      expect(opusSamples48kToSource(312, 16000), 104); // measured pre-skip
      expect(opusSamples48kToSource(48000, 16000), 16000);
      expect(opusSamples48kToSource(0, 16000), 0);
      expect(opusSamples48kToSource(1, 16000), 0); // 0.333 -> 0
      expect(opusSamples48kToSource(2, 16000), 1); // 0.666 -> 1
      expect(opusSamples48kToSource(3, 16000), 1); // 1.0 -> 1
      expect(opusSamples48kToSource(5, 16000), 2); // 1.666 -> 2
      expect(opusSamples48kToSource(100, 44100), 92); // 91.875 -> 92
    });

    test('invalid inputs rejected', () {
      expect(() => opusSamples48kToSource(-1, 16000), throwsArgumentError);
      expect(() => opusSamples48kToSource(10, 0), throwsArgumentError);
      expect(() => opusSamples48kToSource(47999, 1000000000000000),
          throwsArgumentError);
      // Extreme layout values must not wrap int64 into a wrong
      // positive position.
      const extreme = EncodedStreamLayout(codec: EncodedCodec.opus);
      expect(() => opusDecodedPosition(extreme, -9223372036854775808, 16000),
          throwsArgumentError);
      expect(
          () => const EncodedStreamLayout(
                  codec: EncodedCodec.opus, preSkipSamples48k: 65536)
              .validate(),
          throwsArgumentError);
      // Remainder term pushes the result over 2^62 even though the
      // quotient term alone fits: must be rejected, not wrapped.
      final q = (1 << 62) ~/ 384000;
      expect(() => opusSamples48kToSource(q * 48000 + 47999, 384000),
          throwsArgumentError);
      expect(() => opusSamples48kToSource(9223372036854775807, 384000),
          throwsArgumentError);
    });

    test('result exactly 2^62 is accepted (boundary)', () {
      // Identity rate: result == input exactly, so 2^62 is accepted
      // and 2^62 + 1 rejected (guard is `> 2^62`, not `>=`).
      expect(opusSamples48kToSource(1 << 62, 48000), 1 << 62);
      expect(() => opusSamples48kToSource((1 << 62) + 1, 48000),
          throwsArgumentError);
    });

    test('44100 tie rounds half away from zero (documented)', () {
      // 80 @48k -> 73.5 @44100 -> 74 (half-up on magnitude).
      expect(opusSamples48kToSource(80, 44100), 74);
      const layout =
          EncodedStreamLayout(codec: EncodedCodec.opus, preSkipSamples48k: 80);
      // shifted = -80 -> magnitude 73.5 -> -74 (half-away).
      expect(opusDecodedPosition(layout, 0, 44100), -74);
      expect(
          flacDecodedPosition(const EncodedStreamLayout.flac(), 12345), 12345);
      expect(
          () => opusDecodedPosition(
              const EncodedStreamLayout.flac(), 48000, 16000),
          throwsArgumentError);
    });
  });

  group('EncodedStreamLayout / opusDecodedPosition', () {
    test('flac layout is zero-priming and validates', () {
      const EncodedStreamLayout.flac().validate();
      expect(
          () => const EncodedStreamLayout(
                  codec: EncodedCodec.flac, preSkipSamples48k: 5)
              .validate(),
          throwsArgumentError);
    });

    test('decoded position subtracts pre-skip in source clock', () {
      const layout =
          EncodedStreamLayout(codec: EncodedCodec.opus, preSkipSamples48k: 312);
      expect(opusDecodedPosition(layout, 312, 16000), 0);
      expect(opusDecodedPosition(layout, 312 + 48000, 16000), 16000);
      // Priming samples map to negative source positions.
      expect(opusDecodedPosition(layout, 0, 16000), -104);
      expect(opusDecodedPosition(layout, -1, 16000), -104);
    });
  });
}
