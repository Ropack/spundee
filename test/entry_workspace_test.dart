// Guards the isolation of the entry/ workspace (TREK-73, ADR-0006): a Claude
// Code session started in entry/ must not see the repository's development
// skills, CLAUDE.md or auto-memory. See docs/entry-workspace.md.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _entrySettings() {
  final file = File('entry/.claude/settings.json');
  return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
}

void main() {
  test('every root project skill is turned off in entry/', () {
    final rootSkills = Directory('.claude/skills')
        .listSync()
        .whereType<Directory>()
        .where((dir) => File('${dir.path}/SKILL.md').existsSync())
        .map((dir) => dir.uri.pathSegments.where((s) => s.isNotEmpty).last)
        .toList();
    expect(rootSkills, isNotEmpty);

    final overrides =
        (_entrySettings()['skillOverrides'] as Map<String, Object?>?) ?? {};
    for (final skill in rootSkills) {
      expect(
        overrides[skill],
        'off',
        reason:
            'Add "$skill": "off" to skillOverrides in '
            'entry/.claude/settings.json',
      );
    }
  });

  test('entry/ excludes ancestor CLAUDE.md files and auto-memory', () {
    final settings = _entrySettings();
    final excludes = (settings['claudeMdExcludes'] as List<Object?>?) ?? [];
    expect(excludes, contains('**/!(entry|.claude)/CLAUDE.md'));
    expect(excludes, contains('**/!(entry|.claude)/CLAUDE.local.md'));
    expect(settings['autoMemoryEnabled'], isFalse);
  });

  test('entry/ has its own CLAUDE.md and the spendee-entry skill', () {
    expect(File('entry/CLAUDE.md').existsSync(), isTrue);
    final skill = File('entry/.claude/skills/spendee-entry/SKILL.md');
    final text = skill.readAsStringSync().replaceAll('\r\n', '\n');
    expect(text, startsWith('---\nname: spendee-entry\n'));
  });
}
