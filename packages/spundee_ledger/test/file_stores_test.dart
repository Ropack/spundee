import 'dart:io';

import 'package:spundee_ledger/cli.dart';
import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('ledger_test_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Matcher throwsCode(String code) =>
      throwsA(isA<LedgerException>().having((e) => e.code, 'code', code));

  group('FileConfirmedAccountStore', () {
    test('round-trips the account; unreadable means not confirmed', () async {
      final file = File('${dir.path}/home/confirmed-account.json');
      final store = FileConfirmedAccountStore(file);
      expect(await store.read(), isNull);
      final account = ConfirmedAccount(
        userId: 'user-1',
        email: 'test@example.com',
        mode: 'real',
        confirmedAt: DateTime.utc(2026, 12, 22),
      );
      await store.write(account);
      expect((await store.read())!.toJson(), account.toJson());
      for (final broken in ['{', '[]', '{"userId": "user-1"}']) {
        file.writeAsStringSync(broken);
        expect(await store.read(), isNull, reason: broken);
      }
    });
  });

  group('FileBatchJournal', () {
    BatchRecord record(String batch) => BatchRecord(
      batch: batch,
      createdAt: DateTime.utc(2026, 11, 30, 20),
      userId: 'user-1',
      transactions: [
        {'id': 'tx-1', 'wallet': 'w1', 'amount': '-1'},
      ],
    );

    test('round-trips records with their status', () async {
      final journal = FileBatchJournal(Directory('${dir.path}/batches'));
      final r = record('b1')..status = BatchStatus.committed;
      await journal.save(r);
      final loaded = (await journal.load('b1'))!;
      expect(loaded.status, BatchStatus.committed);
      expect(loaded.refs.single.id, 'tx-1');
      expect(await journal.exists('b1'), isTrue);
      expect((await journal.list()).single.batch, 'b1');
      expect(
        Directory('${dir.path}/batches').listSync().map((e) => e.path),
        everyElement(endsWith('.json')),
        reason: 'no temporary files left',
      );
    });

    test('rejects batch ids that could leave the directory', () async {
      final journal = FileBatchJournal(Directory('${dir.path}/batches'));
      File('${dir.path}/secret.json').writeAsStringSync('{}');
      for (final id in [r'..\secret', '../secret', '..', '.x', 'a/b', '']) {
        await expectLater(journal.load(id), throwsCode('invalid_batch'));
        await expectLater(journal.exists(id), throwsCode('invalid_batch'));
      }
      await expectLater(
        journal.save(record('../secret')),
        throwsCode('invalid_batch'),
      );
    });

    test('reports a corrupt record', () async {
      final batches = Directory('${dir.path}/batches')..createSync();
      File('${batches.path}/b1.json').writeAsStringSync('{"batch": 1');
      final journal = FileBatchJournal(batches);
      await expectLater(journal.load('b1'), throwsCode('journal_corrupt'));
      await expectLater(journal.list(), throwsCode('journal_corrupt'));
    });

    test('records without status are treated as committed', () async {
      final batches = Directory('${dir.path}/batches')..createSync();
      File('${batches.path}/old.json').writeAsStringSync(
        '{"batch": "old", "createdAt": "2026-11-30T20:00:00Z", '
        '"userId": "u", "transactions": []}',
      );
      final loaded = await FileBatchJournal(batches).load('old');
      expect(loaded!.status, BatchStatus.committed);
    });
  });

  group('FileTokenStore', () {
    test('stores only the refresh token', () async {
      final store = FileTokenStore(File('${dir.path}/auth.json'));
      expect(await store.read(), isNull);
      await store.write('refresh-1');
      expect(
        File(store.location).readAsStringSync(),
        '{"refreshToken":"refresh-1"}',
      );
      expect(await store.read(), 'refresh-1');
      await store.delete();
      expect(await store.read(), isNull);
    });

    test('reports a corrupt token file', () async {
      final file = File('${dir.path}/auth.json')..writeAsStringSync('not json');
      await expectLater(
        FileTokenStore(file).read(),
        throwsCode('token_store_corrupt'),
      );
    });
  });
}
