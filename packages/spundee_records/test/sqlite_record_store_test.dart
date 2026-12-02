import 'dart:io';

import 'package:spundee_records/sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'fixtures.dart';
import 'store_contract.dart';

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('spundee_records_'));
  tearDown(() => temp.deleteSync(recursive: true));

  String dbPath() => '${temp.path}${Platform.pathSeparator}entries.db';

  group('SqliteRecordStore in memory', () {
    runStoreContract(
      (clock, newId) async =>
          SqliteRecordStore.openInMemory(clock: clock, newId: newId),
    );
  });

  group('SqliteRecordStore on a temp file', () {
    runStoreContract(
      (clock, newId) async =>
          SqliteRecordStore.open(dbPath(), clock: clock, newId: newId),
    );
  });

  group('file and schema', () {
    test('creates folders, sets user_version and keeps data', () async {
      final path =
          '${temp.path}${Platform.pathSeparator}nested'
          '${Platform.pathSeparator}entries.db';
      final store = SqliteRecordStore.open(path);
      expect(store.userVersion, schemaVersion);
      final source = fakeSource(1, joint: true);
      final entry = fakeEntry(1, paymentSourceId: source.id);
      await store.addPaymentSource(source);
      await store.addEntries([entry]);
      await store.close();

      final reopened = SqliteRecordStore.open(path);
      expect(await reopened.entry(entry.id), entry);
      expect(await reopened.isJoint(entry.id), isTrue);
      await reopened.close();
    });

    test('uses only TEXT and INTEGER column types', () async {
      final store = SqliteRecordStore.openInMemory();
      final types = <String>{};
      for (final table in [
        'entries',
        'payment_sources',
        'attachments',
        'entry_attachments',
      ]) {
        final columns = store.database.select('PRAGMA table_info($table)');
        expect(
          columns.map((c) => c['name']),
          containsAll(['id', 'createdAt', 'updatedAt', 'deletedAt']),
        );
        types.addAll(columns.map((c) => c['type'] as String));
      }
      expect(types, {'TEXT', 'INTEGER'});
      await store.close();
    });

    test('stores timestamps as fixed-width UTC text', () async {
      final store = SqliteRecordStore.openInMemory();
      final entry = fakeEntry(1);
      await store.addEntries([entry]);
      final row = store.database.select('SELECT createdAt FROM entries').first;
      expect(row['createdAt'], '2030-01-01T08:01:00.000000Z');
      expect(await store.entry(entry.id), entry);
      await store.close();
    });

    test('stores money as signed integer minor units', () async {
      final store = SqliteRecordStore.openInMemory();
      await store.addEntries([fakeEntry(1, amount: -4990)]);
      final row = store.database.select('SELECT amount FROM entries').first;
      expect(row['amount'], -4990);
      await store.close();
    });

    test('migrates an empty database from version 0', () {
      final db = sqlite3.openInMemory();
      expect(db.select('PRAGMA user_version').first.columnAt(0), 0);
      SqliteRecordStore.migrate(db);
      expect(db.select('PRAGMA user_version').first.columnAt(0), schemaVersion);
      // Running again is a no-op.
      SqliteRecordStore.migrate(db);
      db.close();
    });

    test('refuses a database from a newer schema', () {
      final path = dbPath();
      final db = sqlite3.open(path);
      db.execute('PRAGMA user_version = ${schemaVersion + 1}');
      db.close();

      expect(
        () => SqliteRecordStore.open(path),
        throwsStoreError(RecordStoreErrors.schemaTooNew),
      );
    });

    test('enforces foreign keys in SQL too', () async {
      final store = SqliteRecordStore.openInMemory();
      expect(
        () => store.database.execute(
          'INSERT INTO entry_attachments VALUES (?, ?, ?, NULL, ?, ?)',
          [fakeId(1), 'x', 'x', fakeId(2), fakeId(3)],
        ),
        throwsA(isA<SqliteException>()),
      );
      await store.close();
    });

    test('open failure reports store_open_failed', () {
      final blocker = File('${temp.path}${Platform.pathSeparator}file')
        ..writeAsStringSync('not a folder');
      expect(
        () => SqliteRecordStore.open(
          '${blocker.path}${Platform.pathSeparator}entries.db',
        ),
        throwsStoreError(RecordStoreErrors.openFailed),
      );
    });
  });

  group('RecordsLocation', () {
    final sep = Platform.pathSeparator;

    test('SPUNDEE_LEDGER_HOME wins over APPDATA', () {
      final location = RecordsLocation.fromEnvironment({
        'SPUNDEE_LEDGER_HOME': 'H',
        'APPDATA': 'A',
      });
      expect(location.databasePath, 'H${sep}records${sep}entries.db');
      expect(location.attachmentsDirectory, 'H${sep}records${sep}attachments');
    });

    test('defaults to APPDATA, then HOME', () {
      expect(
        RecordsLocation.fromEnvironment({'APPDATA': 'A'}).databasePath,
        'A${sep}spundee${sep}records${sep}entries.db',
      );
      expect(
        RecordsLocation.fromEnvironment({'HOME': 'U'}).home,
        'U$sep.config${sep}spundee',
      );
    });

    test('attachment path uses the first two hex characters', () {
      final sha = 'ab${'0' * 62}';
      expect(
        RecordsLocation('H').attachmentPath(sha, 'jpg'),
        'H${sep}records${sep}attachments${sep}ab$sep$sha.jpg',
      );
      expect(
        () => RecordsLocation('H').attachmentPath('..', 'jpg'),
        throwsArgumentError,
      );
      expect(
        () => RecordsLocation('H').attachmentPath(sha, '../x'),
        throwsArgumentError,
      );
    });
  });
}
