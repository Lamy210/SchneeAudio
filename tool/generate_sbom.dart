/// Generates an SPDX-JSON SBOM from the packages' pubspec.lock files
/// (core, dsp, ml, flutter when their locks exist).
///
/// Usage: `dart tool/generate_sbom.dart [output]`
/// (default output: docs/validation/sbom.spdx.json, from repo root)
///
/// Properties:
/// - Multiple versions of one package (across locks) are emitted as
///   distinct components keyed by name@version.
/// - The repository's own packages are included, with DEPENDS_ON
///   relationships dsp -> core and ml -> core, plus DOCUMENT DESCRIBES
///   relationships for every component.
/// - The generator self-validates unique SPDXIDs and required fields
///   before writing; invalid output aborts with exit 1.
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

String _ownVersion(String pubspecPath) {
  final text = File(pubspecPath).readAsStringSync();
  final m = RegExp(r'^version:\s*(.+)$', multiLine: true).firstMatch(text);
  return m?.group(1)?.trim() ?? '0.0.0';
}

String _refId(String name, String version) =>
    'SPDXRef-Package-${name.replaceAll('-', '')}-${version.replaceAll('.', '-')}';

void main(List<String> args) {
  final outputPath = args.isEmpty ? 'docs/validation/sbom.spdx.json' : args[0];
  // Per-package lock + pubspec pairs. Missing packages are skipped
  // (split-stage trees may not have later packages yet); core+dsp
  // must exist for a meaningful SBOM.
  final packageDirs = [
    'packages/schnee_audio_core',
    'packages/schnee_audio_dsp',
    'packages/schnee_audio_ml',
    'packages/schnee_audio_flutter',
  ];
  final lockPaths = [
    for (final d in packageDirs)
      if (File('$d/pubspec.lock').existsSync()) '$d/pubspec.lock',
  ];
  // core+dsp locks are mandatory (the SBOM DEPENDS_ON spine);
  // ml/flutter locks are included when present.
  for (final required in [
    'packages/schnee_audio_core/pubspec.lock',
    'packages/schnee_audio_dsp/pubspec.lock',
  ]) {
    if (!File(required).existsSync()) {
      stderr.writeln(
        'FAIL: required lock missing: $required '
        '(run dart pub get in that package)',
      );
      exit(2);
    }
  }
  if (lockPaths.isEmpty) {
    stderr.writeln('FAIL: no package locks found');
    exit(2);
  }
  // Keyed by name@version so multiple versions stay distinct.
  final seen = <String, String>{};
  for (final lockPath in lockPaths) {
    final file = File(lockPath);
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
        seen['${parsed.name}@${parsed.version}'] = parsed.name;
      }
    }
  }

  const verifiedLicenses = <String, String>{
    'lints': 'BSD-3-Clause',
    'test': 'BSD-3-Clause',
  };

  final ownPackages = <String, String>{
    for (final d in packageDirs)
      if (File('$d/pubspec.yaml').existsSync())
        d.split('/').last: _ownVersion('$d/pubspec.yaml'),
  };

  // Lock entries for this repo's own packages duplicate the
  // ownPackages entries below (same name+version); skip them here.
  final keys = seen.keys.toList()..sort();
  final packages = <Map<String, Object>>[
    for (final key in keys)
      if (!seen[key]!.startsWith('schnee_audio_'))
        {
          'SPDXID': _refId(seen[key]!, key.split('@').last),
          'name': seen[key]!,
          'versionInfo': key.split('@').last,
          'downloadLocation': 'NOASSERTION',
          'filesAnalyzed': false,
          'licenseConcluded': verifiedLicenses[seen[key]] ?? 'NOASSERTION',
          'supplier': 'NOASSERTION',
        },
    for (final entry in ownPackages.entries)
      {
        'SPDXID': _refId(entry.key, entry.value),
        'name': entry.key,
        'versionInfo': entry.value,
        'downloadLocation': 'NOASSERTION',
        'filesAnalyzed': false,
        'licenseConcluded': 'NOASSERTION',
        'supplier': 'Organization: SchneeAudio',
      },
  ];

  // Self-validation: unique SPDXIDs and required fields.
  final ids = packages.map((pkg) => pkg['SPDXID']!).toSet();
  if (ids.length != packages.length) {
    stderr.writeln('FAIL: duplicate SPDXIDs in generated SBOM');
    exit(1);
  }
  for (final pkg in packages) {
    if ((pkg['name'] as String).isEmpty ||
        (pkg['versionInfo'] as String).isEmpty) {
      stderr.writeln('FAIL: SBOM package missing name/version: $pkg');
      exit(1);
    }
  }

  final relationships = <Map<String, String>>[
    for (final pkg in packages)
      {
        'spdxElementId': 'SPDXRef-DOCUMENT',
        'relatedSpdxElement': pkg['SPDXID'] as String,
        'relationshipType': 'DESCRIBES',
      },
    if (ownPackages.containsKey('schnee_audio_dsp'))
      {
        'spdxElementId': _refId(
          'schnee_audio_dsp',
          ownPackages['schnee_audio_dsp']!,
        ),
        'relatedSpdxElement': _refId(
          'schnee_audio_core',
          ownPackages['schnee_audio_core']!,
        ),
        'relationshipType': 'DEPENDS_ON',
      },
    if (ownPackages.containsKey('schnee_audio_ml'))
      {
        'spdxElementId': _refId(
          'schnee_audio_ml',
          ownPackages['schnee_audio_ml']!,
        ),
        'relatedSpdxElement': _refId(
          'schnee_audio_core',
          ownPackages['schnee_audio_core']!,
        ),
        'relationshipType': 'DEPENDS_ON',
      },
    if (ownPackages.containsKey('schnee_audio_flutter'))
      {
        'spdxElementId': _refId(
          'schnee_audio_flutter',
          ownPackages['schnee_audio_flutter']!,
        ),
        'relatedSpdxElement': _refId(
          'schnee_audio_core',
          ownPackages['schnee_audio_core']!,
        ),
        'relationshipType': 'DEPENDS_ON',
      },
  ];

  // Every relationship target must resolve to a package present
  // in this document (or the DOCUMENT itself).
  final knownIds = <String>{
    'SPDXRef-DOCUMENT',
    for (final pkg in packages) pkg['SPDXID'] as String,
  };
  for (final rel in relationships) {
    if (!knownIds.contains(rel['relatedSpdxElement'])) {
      stderr.writeln('FAIL: relationship target missing from SBOM: $rel');
      exit(1);
    }
  }

  final sbom = {
    'spdxVersion': 'SPDX-2.3',
    'dataLicense': 'CC0-1.0',
    'SPDXID': 'SPDXRef-DOCUMENT',
    'name': 'SchneeAudio-dart-dependencies',
    'documentNamespace':
        'https://github.com/Lamy210/SchneeAudio/sbom/dart-dependencies/'
        '${DateTime.now().toUtc().toIso8601String().substring(0, 19)}',
    'creationInfo': {
      'created': DateTime.now().toUtc().toIso8601String(),
      'creators': ['Tool: SchneeAudio generate_sbom.dart'],
    },
    'packages': packages,
    'relationships': relationships,
  };

  final out = File(outputPath);
  out.parent.createSync(recursive: true);
  out.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(sbom));
  stdout.writeln(
    'Wrote $outputPath (${packages.length} packages, '
    '${relationships.length} relationships)',
  );
}
