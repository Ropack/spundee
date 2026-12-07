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

    test('migrates a version 1 database and keeps its sources', () async {
      final db = sqlite3.openInMemory();
      for (final statement in schemaMigrations.first) {
        db.execute(statement);
      }
      db.execute('PRAGMA user_version = 1');
      db.execute(
        "INSERT INTO payment_sources VALUES (?, ?, ?, NULL, 'test-old', "
        "'bank_account', NULL, 0, 'wallet-test-1', NULL)",
        [
          fakeId(1),
          '2030-01-01T08:00:00.000000Z',
          '2030-01-01T08:00:00.000000Z',
        ],
      );
      SqliteRecordStore.migrate(db);
      expect(db.select('PRAGMA user_version').first.columnAt(0), schemaVersion);
      final row = db.select('SELECT * FROM payment_sources').single;
      expect(row['walletDefault'], 0);
      expect(row['currency'], isNull);
      db.close();
    });

    test('migrates a version 2 database and keeps entries and links', () async {
      final path = dbPath();
      final db = sqlite3.open(path);
      db.execute('PRAGMA foreign_keys = ON');
      for (final step in schemaMigrations.take(2)) {
        for (final statement in step) {
          db.execute(statement);
        }
      }
      db.execute('PRAGMA user_version = 2');
      const ts = '2030-01-01T08:00:00.000000Z';
      db.execute(
        "INSERT INTO payment_sources VALUES (?, ?, ?, NULL, 'test-old', "
        "'card', NULL, 1, 'wallet-test-1', NULL, NULL, 0)",
        [fakeId(1), ts, ts],
      );
      db.execute(
        'INSERT INTO entries VALUES (?, ?, ?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, '
        '?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          fakeId(1001),
          ts,
          ts,
          'committed',
          'user-test-1',
          'batch-test-1',
          'wallet-test-1',
          'tx-test-1',
          'expense',
          -12345,
          'CZK',
          '2030-01-15',
          '12:30',
          'Example Shop',
          'test note',
          'category-test-1',
          'Test Category',
          'Test Wallet',
          fakeId(1),
          1,
        ],
      );
      db.execute(
        "INSERT INTO attachments VALUES (?, ?, ?, NULL, ?, 'image/jpeg', 10, "
        'NULL)',
        [fakeId(5001), ts, ts, 'a' * 64],
      );
      db.execute('INSERT INTO entry_attachments VALUES (?, ?, ?, NULL, ?, ?)', [
        fakeId(9001),
        ts,
        ts,
        fakeId(1001),
        fakeId(5001),
      ]);
      db.close();

      final store = SqliteRecordStore.open(path);
      expect(store.userVersion, schemaVersion);
      final entry = (await store.entry(fakeId(1001)))!;
      expect(entry.amount, -12345);
      expect(entry.paymentSourceId, fakeId(1));
      expect(entry.jointOverride, isTrue);
      expect(entry.transferTransactionId, isNull);
      expect(await store.attachmentsOf(fakeId(1001)), hasLength(1));
      // Foreign keys are enforced again after the migration.
      expect(store.database.select('PRAGMA foreign_keys').first.columnAt(0), 1);
      expect(
        () => store.linkAttachment(fakeId(1001), fakeId(5999)),
        throwsStoreError(RecordStoreErrors.notFound),
      );
      expect(
        () => store.database.execute(
          'INSERT INTO entry_attachments VALUES (?, ?, ?, NULL, ?, ?)',
          [fakeId(9002), ts, ts, fakeId(1999), fakeId(5001)],
        ),
        throwsA(isA<SqliteException>()),
      );
      // The rebuilt table takes transfers.
      await store.addEntries([fakeTransfer(2)]);
      await store.close();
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

    test(
      'a locked database reports store_busy, not a rollback error',
      () async {
        final path = dbPath();
        final store = SqliteRecordStore.open(path);
        store.database.execute('PRAGMA busy_timeout = 0');
        final holder = sqlite3.open(path)..execute('BEGIN IMMEDIATE');
        try {
          await expectLater(
            store.addEntries([fakeEntry(1)]),
            throwsStoreError(RecordStoreErrors.storeBusy),
          );
          await expectLater(
            store.entries(),
            completion(isEmpty),
            reason: 'reads still work while another process writes',
          );
        } finally {
          holder.execute('ROLLBACK');
          holder.close();
        }
        // Lock released: the write goes through.
        await store.addEntries([fakeEntry(1)]);
        expect(await store.entries(), hasLength(1));
        await store.close();
      },
    );

    test('migrate on a locked new database reports store_busy', () {
      final path = dbPath();
      final holder = sqlite3.open(path)..execute('BEGIN IMMEDIATE');
      final db = sqlite3.open(path)..execute('PRAGMA busy_timeout = 0');
      try {
        expect(
          () => SqliteRecordStore.migrate(db),
          throwsStoreError(RecordStoreErrors.storeBusy),
        );
      } finally {
        holder.execute('ROLLBACK');
        holder.close();
      }
      SqliteRecordStore.migrate(db);
      expect(db.select('PRAGMA user_version').first.columnAt(0), schemaVersion);
      db.close();
    });

    test('migrate skips steps another process already applied', () {
      final path = dbPath();
      final first = sqlite3.open(path);
      final second = sqlite3.open(path);
      SqliteRecordStore.migrate(first);
      // The second connection opened before the first migrated; it must
      // see the new version and not run CREATE TABLE again.
      SqliteRecordStore.migrate(second);
      expect(
        second.select('PRAGMA user_version').first.columnAt(0),
        schemaVersion,
      );
      first.close();
      second.close();
    });

    test('a constraint violation reports constraint_failed', () async {
      // Simulates a race: another writer adds the same Spendee transaction
      // between the store's own check and its insert. A trigger makes the
      // insert hit the unique index after the check passed.
      final store = SqliteRecordStore.openInMemory();
      await store.addEntries([fakeEntry(1)]);
      store.database.execute('''
CREATE TEMP TRIGGER race BEFORE INSERT ON entries
BEGIN
  SELECT RAISE(ABORT, 'simulated constraint') WHERE 1;
END''');
      expect(
        () => store.addEntries([fakeEntry(2)]),
        throwsStoreError(RecordStoreErrors.constraintFailed),
      );
      expect(await store.entries(), hasLength(1));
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
