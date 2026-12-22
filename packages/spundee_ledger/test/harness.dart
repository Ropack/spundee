/// Test harness for the `ledger` CLI. Made-up data only.
library;

import 'dart:convert';
import 'dart:math';

import 'package:spundee_ledger/cli.dart';
import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:spundee_records/spundee_records.dart';
import 'package:test/test.dart';

import 'fake_spendee.dart';

/// Runs the CLI against the fake Spendee backend.
class Harness {
  Harness({
    Map<String, String> env = const {},
    String? token = 'refresh-0',
    AttachmentFiles? attachments,
  }) : store = MemoryTokenStore(token) {
    cli = LedgerCli(
      backend: SpendeeBackend(fake.client, store),
      journal: journal,
      confirmedAccount: confirmedAccount,
      io: CliIo(
        environment: env,
        readFile: (path) async => files[path] ?? (throw StateError(path)),
        readStdin: () async => stdinText,
        prompt: (_) => promptAnswer,
        promptSecret: (_) => secretAnswer,
      ),
      out: lines.add,
      openRecords: () {
        recordsOpened++;
        if (recordsError != null) throw recordsError!;
        return recordsOverride ?? records;
      },
      recordsLocation: 'memory:records',
      attachments: attachments ?? _NoAttachmentFiles(),
      clock: () => now,
      random: Random(1),
    );
  }

  final fake = FakeSpendee();
  DateTime now = DateTime.utc(2026, 11, 30, 19, 5, 7);
  final journal = MemoryBatchJournal();

  /// The fake email account is confirmed, so `create` may write.
  final confirmedAccount = MemoryConfirmedAccountStore(
    ConfirmedAccount(
      userId: 'user-1',
      email: 'test@example.com',
      mode: 'test',
      confirmedAt: DateTime.utc(2026, 11),
    ),
  );
  final records = MemoryRecordStore(clock: () => DateTime.utc(2030, 2, 1, 10));
  var recordsOpened = 0;

  /// Thrown by the record store opener when set.
  Object? recordsError;

  /// Returned by the record store opener instead of [records] when set.
  RecordStore? recordsOverride;
  final MemoryTokenStore store;
  late final LedgerCli cli;
  final lines = <String>[];
  final files = <String, String>{};
  String stdinText = '';
  String? promptAnswer;
  String? secretAnswer;

  Future<(int, Map<String, Object?>)> run(List<String> args) async {
    lines.clear();
    final code = await cli.run(args);
    expect(lines, hasLength(1), reason: 'exactly one JSON line on stdout');
    expect(lines.single.codeUnits.every((c) => c < 128), isTrue);
    return (code, (jsonDecode(lines.single) as Map).cast<String, Object?>());
  }
}

/// Used when a test gives no attachment folder; fails on file access.
class _NoAttachmentFiles implements AttachmentFiles {
  @override
  Future<AttachmentFile> inspect(String sourcePath) =>
      throw StateError('No attachment folder in this test.');

  @override
  Future<CopiedAttachmentFile> copyIn(String sourcePath) =>
      throw StateError('No attachment folder in this test.');

  @override
  String pathOf(String sha256, String mediaType) => 'test:$sha256';
}

Map<String, Object?> errorOf(Map<String, Object?> out) =>
    (out['error']! as Map).cast<String, Object?>();

List<Map<String, Object?>> listOf(Map<String, Object?> out, String key) => [
  for (final item in out[key]! as List) (item as Map).cast<String, Object?>(),
];
