import 'dart:io';

import 'package:test/test.dart';

/// The core library must stay free of `dart:io` and FFI so the app (also on
/// the web) and a hosted server can use it (ADR-0011).
void main() {
  test('core library files do not import dart:io, dart:ffi or sqlite3', () {
    const core = [
      'lib/spundee_records.dart',
      'lib/src/attachments.dart',
      'lib/src/currencies.dart',
      'lib/src/ids.dart',
      'lib/src/memory_record_store.dart',
      'lib/src/models.dart',
      'lib/src/record_store.dart',
    ];
    final forbidden = RegExp(
      r'''import\s+['"](dart:io|dart:ffi|package:sqlite3)''',
    );
    for (final path in core) {
      final source = File(path).readAsStringSync();
      expect(forbidden.hasMatch(source), isFalse, reason: path);
      for (final match in RegExp(
        r'''(?:import|export)\s+['"]([^'"]+)['"]''',
      ).allMatches(source)) {
        final target = match.group(1)!;
        if (target.startsWith('dart:') || target.startsWith('package:')) {
          continue;
        }
        // Relative imports must stay inside the core file list.
        final resolved = Uri.parse(path).resolve(target).path;
        expect(core, contains(resolved), reason: '$path imports $target');
      }
    }
  });
}
