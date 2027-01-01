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

  test('ledger permissions: create runs, other writes ask, no login', () {
    // Ask rules keep the tool-permission prompt as a second safeguard even
    // after a "don't ask again" click (docs/entry-workspace.md, ADR-0012).
    final permissions =
        (_entrySettings()['permissions'] as Map<String, Object?>?) ?? {};
    List<Object?> rules(String kind) =>
        (permissions[kind] as List<Object?>?) ?? const [];

    const writes = [
      // Confirms an account for create (ADR-0026).
      'confirm-account',
      'delete',
      'undo-batch',
      // Local writes to the record store and the payment source registry
      // (ADR-0018, ADR-0019): the chat yes plus the prompt, like Spendee writes.
      'record attach',
      'record detach',
      'record update',
      'record delete',
      'record repair',
      'source add',
      'source update',
      'source retire',
      // Copy personal data to a folder, or write a home folder (TREK-91).
      'backup run',
      'backup restore',
    ];
    for (final command in writes) {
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
    // Commands without a prompt: read-only ones and create.
    for (final command in [
      'wallets',
      'categories',
      'labels',
      'source list',
      // Refused by the CLI on an account that is not confirmed (ADR-0026).
      'create',
      'record list',
      'record show',
    ]) {
      expect(
        rules('allow'),
        contains('PowerShell(..\\tool\\ledger.cmd $command:*)'),
      );
      expect(rules('allow'), contains('Bash(../tool/ledger.cmd $command:*)'));
    }
    for (final rule in rules('allow').cast<String>()) {
      for (final command in [...writes, 'login', 'logout']) {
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

  test('account preferences stay local, the template generic (ADR-0015)', () {
    expect(
      File('entry/mapping.md').existsSync(),
      isFalse,
      reason: 'Hints moved to the gitignored entry/preferences.md',
    );
    final ignored = Process.runSync('git', [
      'check-ignore',
      '-q',
      'entry/preferences.md',
    ]);
    expect(
      ignored.exitCode,
      0,
      reason: 'entry/preferences.md must stay gitignored',
    );

    // Every wallet, category or label cell of the template is a <placeholder>, so
    // no account's names end up in the public repository.
    final template = File('entry/preferences.example.md')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');
    final rows = template
        .split('\n')
        .where((line) => line.startsWith('|') && !line.startsWith('|---'))
        .map((line) => line.split('|').map((cell) => cell.trim()).toList())
        .where((cells) => cells.length >= 3)
        .toList();
    expect(rows, isNotEmpty);
    for (final cells in rows) {
      final value = cells[2];
      if (value == 'Wallet' ||
          value == 'Category' ||
          value == 'Labels' ||
          value == 'Payment source') {
        continue;
      }
      expect(
        value,
        startsWith('`<'),
        reason: 'Use a <placeholder> in preferences.example.md: $cells',
      );
    }
  });

  test('committed entry/ files contain no real email addresses', () {
    final tracked = Process.runSync('git', ['ls-files', 'entry']);
    expect(tracked.exitCode, 0);
    final email = RegExp(r'[\w.+-]+@[\w-]+\.[\w.]+');
    for (final path in (tracked.stdout as String).split('\n')) {
      if (path.trim().isEmpty || !File(path.trim()).existsSync()) continue;
      final text = File(path.trim()).readAsStringSync();
      for (final match in email.allMatches(text)) {
        expect(
          match.group(0),
          endsWith('@example.com'),
          reason: '$path must not contain account emails',
        );
      }
    }
  });

  test('entry/ has its own CLAUDE.md and the spendee-entry skill', () {
    expect(File('entry/CLAUDE.md').existsSync(), isTrue);
    final skill = File('entry/.claude/skills/spendee-entry/SKILL.md');
    final text = skill.readAsStringSync().replaceAll('\r\n', '\n');
    expect(text, startsWith('---\nname: spendee-entry\n'));
  });

  test('entry/ knows transfers between own wallets (ADR-0017)', () {
    final skill = File('entry/.claude/skills/spendee-entry/SKILL.md')
        .readAsStringSync();
    expect(skill, contains('### Transfers (ADR-0017)'));
    expect(skill, contains('"type": "transfer"'));
    expect(skill, contains('unpaired_transfer'));
    expect(
      File('entry/preferences.example.md').readAsStringSync(),
      contains('ATM withdrawal'),
      reason: 'The template names the wallet ATM withdrawals come from',
    );
  });

  test('entry/ captures the entry record (ADR-0018, ADR-0019)', () {
    final skill = File('entry/.claude/skills/spendee-entry/SKILL.md')
        .readAsStringSync();
    for (final text in [
      '## Entry records (ADR-0011, ADR-0018, ADR-0019)',
      'source list',
      '"record": {',
      'jointOverride',
      'attachments',
      'originalCurrency',
      'paidAmount',
      'settlementSource',
      'Never read session transcripts',
      'record_write_failed',
    ]) {
      expect(skill, contains(text));
    }
    final template = File('entry/preferences.example.md').readAsStringSync();
    expect(
      template,
      contains('## Words and shops to payment sources'),
      reason: 'Sources live in the registry; preferences keep only hints',
    );
  });
}
