/// OpenSpec / docs consistency checker (Lane 6).
///
/// Usage: `dart tool/check_openspec.dart` (from repository root)
///
/// Checks:
/// 1. Every file path referenced in openspec/INDEX.md exists.
/// 2. Each INDEX change row's File column equals
///    openspec/changes/<id>.md, IDs are unique, and the change file
///    has exactly one "- Status:" line whose leading word and gate
///    tokens (blocked / implemented) match the INDEX row.
/// 3. ADR files adr-001..adr-010 (.md) exist and each is mentioned
///    by name in the INDEX.
/// 4. Every change on disk is listed in INDEX: legacy changes are
///    single files (openspec/changes/<id>.md), while standard changes
///    are folders (openspec/changes/<id>/proposal.md ...) whose
///    folder name is the ID, so files inside a standard folder are
///    not indexed individually. openspec/changes/archive/ is out of
///    scope (archived standard changes live there under
///    date-prefixed folder names).
///
/// Exits 2 when INDEX.md is missing, 1 with FAIL lines on
/// inconsistencies, 0 with a PASS line otherwise.
library;

import 'dart:io';

String _leadingWord(String s) {
  final m = RegExp(r'^([A-Za-z]+)').firstMatch(s.trim());
  return m?.group(1)?.toLowerCase() ?? '';
}

Set<String> _gateTokens(String s) {
  final lower = s.toLowerCase();
  return {
    if (lower.contains('blocked')) 'blocked',
    if (lower.contains('implemented')) 'implemented',
  };
}

void main() {
  final errors = <String>[];
  final indexFile = File('openspec/INDEX.md');
  if (!indexFile.existsSync()) {
    stderr.writeln('FAIL: openspec/INDEX.md not found (run from repo root)');
    exit(2);
  }
  final index = indexFile.readAsStringSync();

  // 1. Referenced paths exist (backticked or bare table-cell paths).
  final pathRe = RegExp(r'`?((?:openspec|docs)/[\w./-]+\.md)`?');
  final referenced = <String>{};
  for (final m in pathRe.allMatches(index)) {
    final path = m.group(1)!;
    referenced.add(path);
    if (!File(path).existsSync()) {
      errors.add('INDEX references missing file: $path');
    }
  }

  // 2. Rows: unique IDs, File column, exactly one Status line,
  //    leading word + gate tokens match.
  final rowRe = RegExp(
    r'^\|\s*([\w-]+)\s*\|[^|]*\|\s*([^|]+?)\s*\|[^|]*\|[^|]*\|\s*([^|]+?)\s*\|',
    multiLine: true,
  );
  final changeIds = <String>{};
  for (final m in rowRe.allMatches(index)) {
    final id = m.group(1)!;
    final status = m.group(2)!;
    final fileColumn = m.group(3)!.trim();
    if (id == 'ID' || id == '---' || status.contains('---')) {
      continue;
    }
    if (!changeIds.add(id)) {
      errors.add('duplicate INDEX row for change: $id');
      continue;
    }
    final expectedPath = 'openspec/changes/$id.md';
    if (fileColumn != expectedPath) {
      errors.add(
        '$id: INDEX File column "$fileColumn" '
        '!= expected "$expectedPath"',
      );
    }
    final file = File(expectedPath);
    if (!file.existsSync()) {
      errors.add('INDEX row $id has no change file');
      continue;
    }
    final text = file.readAsStringSync();
    final statusMatches = RegExp(
      r'^- Status:\s*(.+)$',
      multiLine: true,
    ).allMatches(text).toList();
    if (statusMatches.length != 1) {
      errors.add(
        '$id: change file must have exactly one "- Status:" line, '
        'found ${statusMatches.length}',
      );
      continue;
    }
    final fileStatus = statusMatches.single.group(1)!;
    if (_leadingWord(fileStatus) != _leadingWord(status)) {
      errors.add(
        '$id: status word mismatch INDEX="${_leadingWord(status)}" '
        'file="${_leadingWord(fileStatus)}"',
      );
    }
    final indexTokens = _gateTokens(status);
    final fileTokens = _gateTokens(fileStatus);
    if (indexTokens.toString() != fileTokens.toString()) {
      errors.add(
        '$id: gate tokens mismatch INDEX=$indexTokens '
        'file=$fileTokens (status: INDEX="$status" file="$fileStatus")',
      );
    }
  }

  // 3. ADR-001..010 exist as .md and are mentioned in INDEX.
  for (var i = 1; i <= 10; i++) {
    final name = i < 10 ? 'adr-00$i' : 'adr-0$i';
    if (!index.contains(name)) {
      errors.add('INDEX does not mention $name');
    }
    final dir = Directory('docs/adr');
    final found =
        dir.existsSync() &&
        dir
            .listSync(recursive: true)
            .whereType<File>()
            .any(
              (f) =>
                  f.uri.pathSegments.last.startsWith(name) &&
                  f.uri.pathSegments.last.endsWith('.md'),
            );
    if (!found) {
      errors.add('missing ADR file: docs/adr/$name-*.md');
    }
  }

  // 4. Every change on disk is indexed.
  // Legacy: openspec/changes/<id>.md single file, checked per file.
  // Standard: openspec/changes/<id>/ folder containing proposal.md;
  //   the folder name is the ID and files inside the folder are not
  //   indexed individually. archive/ is skipped entirely.
  final changesDir = Directory('openspec/changes');
  if (changesDir.existsSync()) {
    for (final entry in changesDir.listSync()) {
      final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (entry is Directory) {
        if (name == 'archive') {
          continue;
        }
        if (File('${entry.path}/proposal.md').existsSync()) {
          if (!changeIds.contains(name)) {
            errors.add('change folder not listed in INDEX: $name');
          }
          continue;
        }
        // Non-standard directory: fall back to checking each .md
        // file inside it individually (previous behaviour).
        for (final f
            in entry
                .listSync(recursive: true)
                .whereType<File>()
                .where((f) => f.uri.pathSegments.last.endsWith('.md'))) {
          final id = f.uri.pathSegments.last.replaceAll('.md', '');
          if (!changeIds.contains(id)) {
            errors.add('change file not listed in INDEX: $id');
          }
        }
        continue;
      }
      if (entry is File && name.endsWith('.md')) {
        final id = name.replaceAll('.md', '');
        if (!changeIds.contains(id)) {
          errors.add('change file not listed in INDEX: $id');
        }
      }
    }
  }

  if (errors.isEmpty) {
    stdout.writeln(
      'PASS: OpenSpec INDEX/status/ADR consistency '
      '(${referenced.length} referenced paths, '
      '${changeIds.length} changes; status leading-word + gate tokens compared)',
    );
  } else {
    for (final e in errors) {
      stderr.writeln('FAIL: $e');
    }
    exit(1);
  }
}
