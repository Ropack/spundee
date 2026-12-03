// Claude usage cost per Trekker task (TREK-78, ADR-0014).
//
//   dart tool/task_cost.dart record              Stop hook: reads the hook JSON
//                                                on stdin, updates the ledger.
//                                                Prints nothing, always exits 0.
//   dart tool/task_cost.dart mark TREK-12        Attributes the current session
//                                                (CLAUDE_CODE_SESSION_ID) to a task.
//   dart tool/task_cost.dart report TREK-12 [-v] Prints the task's cost line.
//
// Runs with plain `dart`, no `pub get` needed (only `dart:` imports).

import 'dart:convert';
import 'dart:io';

import 'task_cost/usage.dart';

Future<void> main(List<String> args) async {
  final command = args.isEmpty ? '' : args.first;
  switch (command) {
    case 'record':
      await _record();
    case 'mark':
      _mark(args.skip(1).toList());
    case 'report':
      _report(args.skip(1).toList());
    default:
      stderr.writeln(
        'Usage: dart tool/task_cost.dart record | mark TREK-<n> | '
        'report TREK-<n> [-v]',
      );
      exitCode = 64;
  }
}

/// The Stop hook. Any failure is swallowed: it must never disturb a session.
Future<void> _record() async {
  try {
    final input = await stdin.transform(utf8.decoder).join();
    final hook = jsonDecode(input) as Map<String, dynamic>;
    final sessionId = hook['session_id'] as String?;
    final transcript = hook['transcript_path'] as String?;
    if (sessionId == null || transcript == null) return;
    _refresh(Ledger.fromEnvironment(), sessionId, File(transcript));
  } on Object {
    // Silent by design (ADR-0014).
  }
  exitCode = 0;
}

void _refresh(Ledger ledger, String sessionId, File transcript) {
  final record = ledger.readSession(sessionId);
  updateRecord(record, transcript);
  ledger.writeSession(record);
}

void _mark(List<String> args) {
  final task = args.isEmpty ? null : normalizeTaskId(args.first);
  final sessionId = Platform.environment['CLAUDE_CODE_SESSION_ID'];
  if (task == null) {
    stderr.writeln('mark: give a task id such as TREK-12.');
    exitCode = 64;
    return;
  }
  if (sessionId == null || sessionId.isEmpty) {
    stderr.writeln(
      'mark: CLAUDE_CODE_SESSION_ID is not set; run it from a Claude session.',
    );
    exitCode = 1;
    return;
  }
  Ledger.fromEnvironment().writeMarker(sessionId, task);
  stdout.writeln('Session counted for $task.');
}

void _report(List<String> args) {
  final verbose = args.contains('-v') || args.contains('--verbose');
  final ids = args.where((a) => !a.startsWith('-')).toList();
  final task = ids.isEmpty ? null : normalizeTaskId(ids.first);
  if (task == null) {
    stderr.writeln('report: give a task id such as TREK-12.');
    exitCode = 64;
    return;
  }
  final ledger = Ledger.fromEnvironment();
  _refreshCurrentSession(ledger);
  final pricingFile = File.fromUri(
    Platform.script.resolve('task_cost/pricing.json'),
  );
  final pricing = parsePricing(pricingFile.readAsStringSync());
  final sessions = ledger.sessionsOf(task);
  final report = CostReport.of(sessions, pricing);
  if (verbose) {
    for (final record in sessions) {
      final cost = CostReport.of([record], pricing);
      stdout.writeln(
        '${record.sessionId}  ${record.branch ?? '-'}  ${money(cost.total)}',
      );
      record.models.forEach((model, u) {
        stdout.writeln(
          '  $model: in ${u.input}, out ${u.output}, cache write 5m '
          '${u.cacheWrite5m} / 1h ${u.cacheWrite1h}, cache read ${u.cacheRead}, '
          '${u.messages} responses',
        );
      });
    }
  }
  stdout.writeln(report.summaryLine());
}

/// Counts the current session up to now, so a report run from inside a session
/// includes its own latest turns (the Stop hook has not run for this turn yet).
void _refreshCurrentSession(Ledger ledger) {
  final env = Platform.environment;
  final sessionId = env['CLAUDE_CODE_SESSION_ID'];
  if (sessionId == null || sessionId.isEmpty) return;
  final projects = Directory('${claudeDir(env)}/projects');
  if (!projects.existsSync()) return;
  try {
    for (final dir in projects.listSync().whereType<Directory>()) {
      final transcript = File('${dir.path}/$sessionId.jsonl');
      if (transcript.existsSync()) {
        _refresh(ledger, sessionId, transcript);
        return;
      }
    }
  } on Object {
    // The stored totals are still reported.
  }
}
