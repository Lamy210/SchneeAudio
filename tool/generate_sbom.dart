/// Generates an SPDX-JSON SBOM from the two packages' pubspec.lock files.
///
/// Usage: `dart tool/generate_sbom.dart [output]`
/// (default output: docs/validation/sbom.spdx.json, from repo root)
///
/// License conclusions are conservative:
/// - `lints` and `test` are BSD-3-Clause (verified from the local pub
///   cache LICENSE texts on 2026-12-10: 3 clauses including the
///   neither-name clause).
/// - All other components are NOASSERTION until their LICENSE texts
///   are individually verified. Generating this file does not prove
///   CVE status (see docs/investigation/cve-audit-2026-12-10.md).
library;

import 'dart:convert';
import 'dart:io';

({String name, String version})? _parsePackageBlock(
  List<String> lines,
  int start,
) {
  final nameMatch = RegExp(r'^  ([\w-]+):$').firstMatch(lines[start]);
  if (nameMatch == null) return null;
  final name = nameMatch.group(1)!;
  for (var i = start + 1; i < lines.length; i++) {
    final line = lines[i];
    if (RegExp(r'^  [\w-]+:$').hasMatch(line)) break;
    final v = RegExp(r'^    version: "([^"]+)"$').firstMatch(line);
    if (v != null) {
      return (name: name, version: v.group(1)!);
    }
  }
  return null;
}

void main(List<String> args) {
  final outputPath = args.isEmpty ? 'docs/validation/sbom.spdx.json' : args[0];
  final lockPaths = [
    'packages/schnee_audio_core/pubspec.lock',
    'packages/schnee_audio_dsp/pubspec.lock',
  ];
  final seen = <String, String>{};
  for (final lockPath in lockPaths) {
    final file = File(lockPath);
    if (!file.existsSync()) {
      stderr.writeln('FAIL: missing $lockPath (run dart pub get first)');
      exit(2);
    }
    final lines = file.readAsStringSync().split('\n');
    var inPackages = false;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i] == 'packages:') {
        inPackages = true;
        continue;
      }
      if (inPackages && lines[i].startsWith('sdks:')) {
        inPackages = false;
      }
      if (!inPackages) continue;
      final parsed = _parsePackageBlock(lines, i);
      if (parsed != null) {
        final prev = seen[parsed.name];
        if (prev != null && prev != parsed.version) {
          stderr.writeln(
            'WARN: ${parsed.name} has versions '
            '$prev and ${parsed.version} across locks',
          );
        }
        seen[parsed.name] = parsed.version;
      }
    }
  }

  const verifiedLicenses = <String, String>{
    'lints': 'BSD-3-Clause',
    'test': 'BSD-3-Clause',
  };

  final names = seen.keys.toList()..sort();
  final packages = [
    for (final name in names)
      {
        'SPDXID': 'SPDXRef-Package-${name.replaceAll('-', '')}',
        'name': name,
        'versionInfo': seen[name],
        'downloadLocation': 'NOASSERTION',
        'filesAnalyzed': false,
        'licenseConcluded': verifiedLicenses[name] ?? 'NOASSERTION',
        'supplier': 'NOASSERTION',
      },
  ];

  final sbom = {
    'spdxVersion': 'SPDX-2.3',
    'dataLicense': 'CC0-1.0',
    'SPDXID': 'SPDXRef-DOCUMENT',
    'name': 'SchneeAudio-dart-dependencies',
    'documentNamespace':
        'https://github.com/Lamy210/SchneeAudio/sbom/dart-dependencies',
    'creationInfo': {
      'created': DateTime.now().toUtc().toIso8601String(),
      'creators': ['Tool: SchneeAudio generate_sbom.dart'],
    },
    'packages': packages,
  };

  final out = File(outputPath);
  out.parent.createSync(recursive: true);
  out.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(sbom));
  stdout.writeln('Wrote $outputPath (${packages.length} packages)');
}
