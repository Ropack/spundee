// Made-up data only.
import 'dart:io';
import 'dart:isolate';

import 'package:spundee_records/sqlite.dart';
import 'package:test/test.dart';

import 'fixtures.dart';
import 'store_contract.dart';

const _batchSize = 5;

void main() {
  late Directory temp;
  late String source;
  late SqliteRecordStore store;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('spundee-snapshot-');
    source = '${temp.path}${Platform.pathSeparator}entries.db';
    store = SqliteRecordStore.open(source);
    await store.addEntries([fakeEntry(1), fakeEntry(2)]);
  });

  tearDown(() async {
    await store.close();
    await temp.delete(recursive: true);
  });

  String target(String name) => '${temp.path}${Platform.pathSeparator}$name';

  test('copies an open store without its uncommitted changes', () async {
    store.database.execute('BEGIN IMMEDIATE');
    store.database.execute('DELETE FROM entries');
    snapshotDatabase(source, target('copy.db'));
    store.database.execute('ROLLBACK');

    final summary = inspectDatabase(target('copy.db'));
    expect(summary.rowCounts['entries'], 2);
    expect(summary.schemaVersion, schemaVersion);
  });

  test('never splits a batch written by another connection', () async {
    final writer = _writeInIsolate(source, 40);
    for (var i = 0; i < 10; i++) {
      snapshotDatabase(source, target('copy-$i.db'));
      final count = inspectDatabase(target('copy-$i.db')).rowCounts['entries']!;
      expect((count - 2) % _batchSize, 0, reason: '$count entries');
    }
    await writer;
  });

  test('reports a store locked for too long as busy', () {
    store.database.execute('BEGIN EXCLUSIVE');
    expect(
      () => snapshotDatabase(
        source,
        target('copy.db'),
        busyTimeout: const Duration(milliseconds: 50),
      ),
      throwsStoreError(RecordStoreErrors.storeBusy),
    );
    store.database.execute('ROLLBACK');
  });

  test('does not create a missing source', () {
    expect(
      () => snapshotDatabase(target('none.db'), target('copy.db')),
      throwsA(isA<RecordStoreException>()),
    );
    expect(File(target('none.db')).existsSync(), isFalse);
  });

  test('refuses a file that is not a database', () {
    File(target('junk.db')).writeAsStringSync('not a database ' * 100);
    expect(
      () => inspectDatabase(target('junk.db')),
      throwsA(isA<RecordStoreException>()),
    );
  });
}

// A top-level function, so the closure captures nothing unsendable.
Future<void> _writeInIsolate(String path, int batches) =>
    Isolate.run(() => _writeBatches(path, batches));

Future<void> _writeBatches(String path, int batches) async {
  final store = SqliteRecordStore.open(path);
  try {
    for (var b = 0; b < batches; b++) {
      await store.addEntries([
        for (var i = 0; i < _batchSize; i++) fakeEntry(100 + b * 10 + i),
      ]);
    }
  } finally {
    await store.close();
  }
}
