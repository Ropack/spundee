// Backup and restore on made-up stores in temporary folders.
import 'dart:convert';
import 'dart:io';

import 'package:spundee_ledger/cli.dart';
import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:spundee_records/sqlite.dart';
import 'package:test/test.dart';

final _s = Platform.pathSeparator;

Matcher _throwsCode(String code) =>
    throwsA(isA<LedgerException>().having((e) => e.code, 'code', code));

void main() {
  late Directory temp;
  late String home;
  late String target;
  late SqliteRecordStore store;
  late Attachment attachment;
  var now = DateTime.utc(2030, 3, 1, 2, 30);

  FileLedgerBackup backup({Map<String, String> environment = const {}}) =>
      FileLedgerBackup(home: home, environment: environment, clock: () => now);

  File file(String root, String relative) =>
      File('$root$_s${relative.replaceAll('/', _s)}');

  void write(String path, String content) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  List<String> filesUnder(String root) => [
    for (final e in Directory(root).listSync(recursive: true))
      if (e is File) e.path.substring(root.length + 1).replaceAll(_s, '/'),
  ]..sort();

  List<String> snapshots() => [
    for (final e in Directory('$target${_s}snapshots').listSync())
      e.uri.pathSegments.where((s) => s.isNotEmpty).last,
  ]..sort();

  String attachmentFile() =>
      'attachments/${attachment.sha256.substring(0, 2)}/'
      '${attachment.sha256}.jpg';

  Future<void> saveBatch(String id) =>
      FileBatchJournal(Directory('$home${_s}batches')).save(
        BatchRecord(
          batch: id,
          createdAt: DateTime.utc(2030, 2, 1),
          userId: 'user-test-1',
          transactions: const [
            {'id': 'tx-test-1', 'wallet': 'wallet-test-1'},
          ],
        ),
      );

  setUp(() async {
    now = DateTime.utc(2030, 3, 1, 2, 30);
    temp = await Directory.systemTemp.createTemp('spundee-backup-');
    home = '${temp.path}${_s}home';
    target = '${temp.path}${_s}target';
    final records = RecordsLocation(home);
    store = SqliteRecordStore.open(records.databasePath);
    final entry = EntryRecord(
      id: newRecordId(),
      createdAt: DateTime.utc(2030, 2, 1),
      updatedAt: DateTime.utc(2030, 2, 1),
      status: EntryStatus.committed,
      spendeeUserId: 'user-test-1',
      batchId: 'b-test-1',
      spendeeWalletId: 'wallet-test-1',
      spendeeTransactionId: 'tx-test-1',
      type: EntryType.expense,
      amount: -100,
      currency: 'CZK',
      date: '2030-02-01',
      spendeeCategoryId: 'category-test-1',
    );
    await store.addEntries([entry]);
    final photo = File('${temp.path}${_s}photo.jpg')
      ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);
    final imported = await importAttachment(
      store,
      DirectoryAttachmentFiles(records),
      photo.path,
    );
    attachment = imported.attachment;
    await store.linkAttachment(entry.id, attachment.id);
    await saveBatch('b-test-1');
  });

  tearDown(() async {
    await store.close();
    await temp.delete(recursive: true);
  });

  test('backs up an open store and restores it', () async {
    final result = await backup().run(target);
    expect(result['batches'], 1);
    expect(result['attachments'], {'total': 1, 'copied': 1});
    expect(snapshots(), ['20300301T023000Z']);

    final restored = '${temp.path}${_s}restored';
    await backup().restore(from: target, into: restored);

    expect(filesUnder(restored), [
      'batches/b-test-1.json',
      'records/${attachmentFile()}',
      'records/entries.db',
    ]);
    expect(
      file(restored, 'records/${attachmentFile()}').readAsBytesSync(),
      file(home, 'records/${attachmentFile()}').readAsBytesSync(),
    );
    final copy = SqliteRecordStore.open(RecordsLocation(restored).databasePath);
    final entries = await copy.entries(const EntryQuery());
    expect(entries.single.spendeeTransactionId, 'tx-test-1');
    expect(await copy.attachmentsOf(entries.single.id), [attachment]);
    await copy.close();
  });

  test('copies only new attachment files on the next run', () async {
    await backup().run(target);
    now = now.add(const Duration(days: 1));
    final result = await backup().run(target);
    expect(result['attachments'], {'total': 1, 'copied': 0});
    expect(snapshots(), hasLength(2));
  });

  test('never copies the login or other files of the home folder', () async {
    const secret = 'made-up-secret-value';
    for (final name in [
      'spendee-auth.json',
      'confirmed-account.json',
      'other-credentials.json',
      'batches/spendee-auth.json',
      'records/spendee-auth.json',
      'records/attachments/spendee-auth.json',
    ]) {
      write(file(home, name).path, jsonEncode({'refreshToken': secret}));
    }

    // The stray file in the journal folder is reported, not copied.
    await expectLater(backup().run(target), _throwsCode('backup_incomplete'));

    final copied = filesUnder(target);
    expect(copied.where((f) => f.contains('auth')), isEmpty);
    expect(copied.where((f) => f.contains('credentials')), isEmpty);
    for (final name in copied) {
      expect(
        latin1.decode(file(target, name).readAsBytesSync()),
        isNot(contains(secret)),
        reason: name,
      );
    }
  });

  test('reports a missing attachment and keeps old snapshots', () async {
    for (var i = 0; i < 3; i++) {
      now = DateTime.utc(2028, 1 + i, 1);
      await backup().run(target);
    }
    await file(target, attachmentFile()).delete();
    await file(home, 'records/${attachmentFile()}').delete();
    now = DateTime.utc(2030, 3, 1);

    await expectLater(backup().run(target), _throwsCode('backup_incomplete'));
    expect(snapshots(), hasLength(4));

    final result = await backup().restore(
      from: target,
      into: '${temp.path}${_s}restored',
    );
    expect(result['attachments'], 0);
    expect(result['warnings'], isNotEmpty);
  });

  test('rotates old snapshots out', () async {
    for (var day = 0; day < 40; day++) {
      now = DateTime.utc(2030, 1, 1 + day, 2, 30);
      await backup().run(target);
    }
    final names = snapshots();
    expect(names.length, lessThan(25));
    expect(names.last, '20300209T023000Z');
    expect(names, contains('20300131T023000Z'), reason: 'monthly');
    expect(names, isNot(contains('20300102T023000Z')));
  });

  test('two runs in one second do not collide', () async {
    await backup().run(target);
    await backup().run(target);
    expect(snapshots(), ['20300301T023000Z', '20300301T023000Z-2']);
  });

  test('restore does not overwrite records', () async {
    await backup().run(target);
    await expectLater(
      backup().restore(from: target, into: home),
      _throwsCode('restore_target_not_empty'),
    );
  });

  test('restore keeps the login of the destination', () async {
    await backup().run(target);
    final restored = '${temp.path}${_s}restored';
    write('$restored${_s}spendee-auth.json', 'made-up');
    await backup().restore(from: target, into: restored);
    expect(file(restored, 'spendee-auth.json').readAsStringSync(), 'made-up');
  });

  test('a dry run checks the backup and writes nothing', () async {
    await backup().run(target);
    final restored = '${temp.path}${_s}restored';
    final result = await backup().restore(
      from: '$target${_s}snapshots$_s${snapshots().single}',
      into: restored,
      dryRun: true,
    );
    expect(result['batches'], 1);
    expect(Directory(restored).existsSync(), isFalse);
  });

  for (final damaged in ['entries.db', 'batches/b-test-1.json']) {
    test('restore refuses a changed $damaged', () async {
      await backup().run(target);
      file(
        '$target${_s}snapshots$_s${snapshots().single}',
        damaged,
      ).writeAsStringSync('x', mode: FileMode.append);
      final restored = '${temp.path}${_s}restored';
      await expectLater(
        backup().restore(from: target, into: restored),
        _throwsCode('backup_damaged'),
      );
      expect(Directory(restored).existsSync(), isFalse);
    });
  }

  test('restore refuses a changed attachment', () async {
    await backup().run(target);
    file(target, attachmentFile()).writeAsBytesSync([1]);
    await expectLater(
      backup().restore(from: target, into: '${temp.path}${_s}restored'),
      _throwsCode('backup_damaged'),
    );
  });

  test('refuses a target inside or around the home folder', () async {
    await expectLater(
      backup().run('$home${_s}backup'),
      _throwsCode('invalid_backup_target'),
    );
    await expectLater(
      backup().run(temp.path),
      _throwsCode('invalid_backup_target'),
    );
  });

  test('refuses cloud-synced folders', () async {
    for (final folder in ['OneDrive', 'Dropbox', 'My Drive']) {
      await expectLater(
        backup().run('${temp.path}$_s$folder${_s}backup'),
        _throwsCode('unencrypted_cloud_target'),
      );
    }
    await expectLater(
      backup(environment: {'OneDrive': '${temp.path}${_s}synced'})
          .run('${temp.path}${_s}synced${_s}backup'),
      _throwsCode('unencrypted_cloud_target'),
    );
  });

  test('refuses a folder with snapshots it did not make', () async {
    Directory('$target${_s}snapshots').createSync(recursive: true);
    await expectLater(
      backup().run(target),
      _throwsCode('invalid_backup_target'),
    );
  });

  test(
    'refuses to run while another run holds the folder',
    () async {
      await backup().run(target);
      final held = await File('$target$_s.lock').open(mode: FileMode.write);
      await held.lock(FileLock.exclusive);
      await expectLater(backup().run(target), _throwsCode('backup_busy'));
      await held.close();
    },
    // Elsewhere file locks do not conflict within one process.
    skip: Platform.isWindows ? false : 'Windows file locking only',
  );

  test('includes the journal of a batch written before the copy', () async {
    // `create` saves the journal, then the records. A batch that gets into
    // the database copy must also be in the copied journal.
    final late = FileLedgerBackup(
      home: home,
      clock: () => now,
      snapshot: (source, copy) {
        write(
          file(home, 'batches/b-late.json').path,
          file(
            home,
            'batches/b-test-1.json',
          ).readAsStringSync().replaceAll('b-test-1', 'b-late'),
        );
        snapshotDatabase(source, copy);
      },
    );
    final result = await late.run(target);
    expect(result['batches'], 2);
  });

  test('copies a damaged attachment again', () async {
    await backup().run(target);
    final copy = file(target, attachmentFile());
    final bytes = copy.readAsBytesSync();
    copy.writeAsBytesSync([...bytes.take(bytes.length - 1), 0]);
    now = now.add(const Duration(days: 1));

    final result = await backup().run(target);

    expect(result['attachments'], {'total': 1, 'copied': 1});
    expect(copy.readAsBytesSync(), bytes);
  });

  test('restore warns about an attachment the manifest lacks', () async {
    await backup().run(target);
    final manifest = file(
      '$target${_s}snapshots$_s${snapshots().single}',
      'manifest.json',
    );
    final json = jsonDecode(manifest.readAsStringSync()) as Map;
    (json['attachments'] as List).clear();
    manifest.writeAsStringSync(jsonEncode(json));

    final result = await backup().restore(
      from: target,
      into: '${temp.path}${_s}restored',
    );

    expect(
      jsonEncode(result['warnings']),
      allOf(contains('attachments_missing'), contains(attachment.sha256)),
    );
  });

  test('restore warns about a batch record that was skipped', () async {
    write(file(home, 'batches/b-broken.json').path, '{');
    await expectLater(backup().run(target), _throwsCode('backup_incomplete'));

    final result = await backup().restore(
      from: target,
      into: '${temp.path}${_s}restored',
    );

    expect(
      jsonEncode(result['warnings']),
      allOf(contains('batches_missing'), contains('b-broken.json')),
    );
  });

  test('refuses Dropbox folders of linked accounts', () async {
    for (final folder in ['Dropbox (Personal)', 'Dropbox (Made Up Ltd)']) {
      await expectLater(
        backup().run('${temp.path}$_s$folder${_s}backup'),
        _throwsCode('unencrypted_cloud_target'),
      );
    }
  });

  Future<void> link(String path, String to) async {
    // A junction needs no special right on Windows, a symbolic link does.
    if (Platform.isWindows) {
      final result = await Process.run('cmd', ['/c', 'mklink', '/J', path, to]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    } else {
      await Link(path).create(to);
    }
    // Removed before the folder around it, never through it.
    addTearDown(
      () => Process.runSync(
        Platform.isWindows ? 'cmd' : 'rm',
        Platform.isWindows ? ['/c', 'rmdir', path] : [path],
      ),
    );
  }

  test('refuses a link that leads into a cloud folder', () async {
    final synced = Directory('${temp.path}${_s}OneDrive')..createSync();
    await link('${temp.path}${_s}plain', synced.path);
    await expectLater(
      backup().run('${temp.path}${_s}plain${_s}backup'),
      _throwsCode('unencrypted_cloud_target'),
    );
    expect(synced.listSync(), isEmpty);
  });

  test('refuses a link that leads into the home folder', () async {
    await link('${temp.path}${_s}elsewhere', home);
    await expectLater(
      backup().run('${temp.path}${_s}elsewhere${_s}backup'),
      _throwsCode('invalid_backup_target'),
    );
  });

  test('removes the database copy a killed run left', () async {
    write(file(home, 'records/.backup-killed/entries.db').path, 'made-up');
    await backup().run(target);
    expect(
      Directory('$home${_s}records$_s.backup-killed').existsSync(),
      isFalse,
    );
  });

  test('removes only its own unfinished snapshots', () async {
    await backup().run(target);
    write(file(target, 'snapshots/.mine/note.txt').path, 'made-up');
    write(file(target, 'snapshots/.partial-old/entries.db').path, 'made-up');
    now = now.add(const Duration(days: 1));

    await backup().run(target);

    expect(snapshots(), contains('.mine'));
    expect(snapshots(), isNot(contains('.partial-old')));
  });

  test('fails without a store or journal', () async {
    final empty = FileLedgerBackup(home: '${temp.path}${_s}empty');
    await expectLater(empty.run(target), _throwsCode('nothing_to_back_up'));
    expect(Directory('${temp.path}${_s}empty').existsSync(), isFalse);
  });

  test('keeps the newest of each day, week and month', () {
    final times = [
      for (var day = 0; day < 400; day++) DateTime.utc(2030, 1, 1 + day, 2, 30),
      DateTime.utc(2030, 1, 1 + 399, 1),
    ];
    final keep = snapshotsToKeep(times);
    expect(keep, contains(DateTime.utc(2030, 1, 400, 2, 30)));
    expect(keep, isNot(contains(DateTime.utc(2030, 1, 400, 1))));
    expect(keep, contains(DateTime.utc(2030, 12, 31, 2, 30)));
    expect(keep.length, inInclusiveRange(14 + 8 + 12 - 8, 14 + 8 + 12));
  });
}
