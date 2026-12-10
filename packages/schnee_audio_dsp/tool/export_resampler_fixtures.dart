/// Exports deterministic resampler fixtures + Dart outputs as raw
/// Float32 binary files for external comparison (e.g. SciPy).
///
/// Usage: `dart run tool/export_resampler_fixtures.dart [outDir]`
/// (default /tmp/schnee_cmp)
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

void writeF32(String path, Float32List data) {
  final bytes = Uint8List(data.length * 4);
  final view = ByteData.view(bytes.buffer);
  for (var i = 0; i < data.length; i++) {
    view.setFloat32(i * 4, data[i], Endian.little);
  }
  File(path).writeAsBytesSync(bytes);
}

Float32List sine(int rate, double freq, int n) => Float32List.fromList([
      for (var i = 0; i < n; i++) math.sin(2 * math.pi * freq * i / rate),
    ]);

void main(List<String> args) {
  final dir = Directory(args.isEmpty ? '/tmp/schnee_cmp' : args[0])
    ..createSync(recursive: true);
  final cases = <String, (Float32List, int, int)>{
    'sine440_48k': (sine(48000, 440, 24000), 48000, 16000),
    'sine7000_48k': (sine(48000, 7000, 24000), 48000, 16000),
    'sine9000_48k': (sine(48000, 9000, 24000), 48000, 16000),
    'sine19000_48k': (sine(48000, 19000, 24000), 48000, 16000),
    'sine440_44100': (sine(44100, 440, 22050), 44100, 48000),
    'impulse_48k': (
      Float32List.fromList([
        for (var i = 0; i < 4800; i++) i == 1000 ? 1.0 : 0.0,
      ]),
      48000,
      16000,
    ),
  };
  for (final entry in cases.entries) {
    final (input, inRate, outRate) = entry.value;
    writeF32('${dir.path}/${entry.key}_in.f32', input);
    writeF32('${dir.path}/${entry.key}_dart.f32',
        resampleFloat32WindowedSinc(input, inRate, outRate));
    File('${dir.path}/${entry.key}_meta.txt')
        .writeAsStringSync('$inRate $outRate ${input.length}\n');
  }
  stdout.writeln('wrote ${cases.length} fixtures to ${dir.path}');
}
