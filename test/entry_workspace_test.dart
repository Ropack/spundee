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

  test('ledger writes always ask and login/logout are denied in entry/', () {
    // Ask rules keep the tool-permission prompt as a second safeguard even
    // after a "don't ask again" click (docs/entry-workspace.md, ADR-0012).
    final permissions =
        (_entrySettings()['permissions'] as Map<String, Object?>?) ?? {};
    List<Object?> rules(String kind) =>
        (permissions[kind] as List<Object?>?) ?? const [];

    for (final command in ['create', 'delete', 'undo-batch']) {
      expect(
        rules('ask'),
        contains('PowerShell(..\\tool\\ledger.cmd $command:*)'),
      );
      expect(rules('ask'), contains('Bash(../tool/ledger.cmd $command:*)'));
    }
    for (final command in ['login', 'logout']) {
      expect(
        rules('deny'),
        contains('PowerShell(..\\tool\\ledger.cmd $command:*)'),
      );
      expect(rules('deny'), contains('Bash(../tool/ledger.cmd $command:*)'));
    }
    for (final rule in rules('allow').cast<String>()) {
      for (final command in [
        'create',
        'delete',
        'undo-batch',
        'login',
        'logout',
      ]) {
        expect(
          rule,
          isNot(contains('ledger.cmd $command')),
          reason: '$rule must not allow a ledger write or login',
        );
      }
    }
  });

  test('entry/ declares the account mode (ADR-0012)', () {
    final claudeMd = File('entry/CLAUDE.md').readAsBytesSync();
    expect(
      claudeMd.take(3).toList(),
      isNot([0xEF, 0xBB, 0xBF]),
      reason: 'entry/CLAUDE.md must not start with a UTF-8 BOM',
    );
    final text = utf8.decode(claudeMd);
    final lockLines = RegExp(
      r'^Real account: (locked|unlocked)\s*$',
      multiLine: true,
    ).allMatches(text);
    expect(
      lockLines,
      hasLength(1),
      reason: 'entry/CLAUDE.md needs exactly one "Real account:" line',
    );

    expect(File('entry/CLAUDE.local.example.md').existsSync(), isTrue);
    final ignored = Process.runSync('git', [
      'check-ignore',
      '-q',
      'entry/CLAUDE.local.md',
    ]);
    expect(
      ignored.exitCode,
      0,
      reason: 'entry/CLAUDE.local.md must stay gitignored',
    );
  });

  test('entry/ has its own CLAUDE.md and the spendee-entry skill', () {
    expect(File('entry/CLAUDE.md').existsSync(), isTrue);
    final skill = File('entry/.claude/skills/spendee-entry/SKILL.md');
    final text = skill.readAsStringSync().replaceAll('\r\n', '\n');
    expect(text, startsWith('---\nname: spendee-entry\n'));
  });
}
