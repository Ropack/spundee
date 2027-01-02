/// The file-based backup of the ledger home (ADR-0030).
///
/// A backup folder holds:
///
/// ```text
/// spundee-ledger-backup.json            marks the folder
/// snapshots/<yyyyMMddTHHmmssZ>/         one per run: manifest.json,
///                                       entries.db, batches/*.json
/// attachments/<2 hex>/<sha256>.<ext>    each file once, shared by snapshots
/// ```
///
/// Only what the code names is copied: the database, the attachment files
/// the database lists and readable journal records. The stored login and any
/// other file of the home folder are never read.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:spundee_records/sqlite.dart';

import 'backup.dart';
import 'backup_rotation.dart';
import 'batch_journal.dart';
import 'ledger.dart';

const _format = 'spundee-ledger-backup';
const _formatVersion = 1;
const _markerName = '$_format.json';
const _manifestName = 'manifest.json';
const _databaseName = 'entries.db';

final _snapshotName = RegExp(
  r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z(?:-\d+)?$',
);
final _hash = RegExp(r'^[0-9a-f]{64}$');

/// Folder names of the usual cloud sync clients.
final _cloudFolder = RegExp(
  r'^(onedrive( - .+)?|dropbox( \(.+\))?|google ?drive|my drive|m\u016fj disk|'
  r'icloud ?drive)$',
  caseSensitive: false,
);

class FileLedgerBackup implements LedgerBackup {
  FileLedgerBackup({
    required this.home,
    this.environment = const {},
    DateTime Function()? clock,
    void Function(String source, String target)? snapshot,
  }) : _clock = clock ?? DateTime.now,
       _snapshotDatabase = snapshot ?? snapshotDatabase;

  /// The ledger home, `%APPDATA%\spundee`.
  final String home;
  final Map<String, String> environment;
  final DateTime Function() _clock;

  /// Copies the database; replaced by tests to write while a run is going on.
  final void Function(String source, String target) _snapshotDatabase;

  static final _s = Platform.pathSeparator;

  // -------------------------------------------------------------------- run

  @override
  Future<Map<String, Object?>> run(String target) async {
    final root = _absolute(target);
    _checkTarget(root);
    final records = RecordsLocation(home);
    final database = File(records.databasePath);
    if (!database.existsSync() && _journalFiles(home).isEmpty) {
      throw LedgerException(
        'nothing_to_back_up',
        'There is no record store and no batch journal in $home.',
      );
    }
    return _guardIo('backup_write_failed', () async {
      await Directory(root).create(recursive: true);
      await _mark(root);
      final lock = await _lock(root, '.lock');
      try {
        return await _snapshot(root, records, database);
      } finally {
        await lock.close();
      }
    });
  }

  Future<Map<String, Object?>> _snapshot(
    String root,
    RecordsLocation records,
    File database,
  ) async {
    final snapshots = Directory('$root${_s}snapshots');
    await snapshots.create(recursive: true);
    // Leftovers of interrupted runs; the lock says none is running.
    await _removeLeftovers(snapshots, '.partial-');

    final now = _clock().toUtc();
    var name = _stamp(now);
    for (var i = 2; Directory('${snapshots.path}$_s$name').existsSync(); i++) {
      name = '${_stamp(now)}-$i';
    }
    final partial = Directory('${snapshots.path}$_s.partial-$name');
    await partial.create();

    final problems = <String>[];
    Map<String, Object?>? databaseEntry;
    DatabaseSummary? summary;
    // The database first: a journal or an attachment newer than it does no
    // harm (`record repair` adds missing records), the reverse would.
    if (database.existsSync()) {
      (databaseEntry, summary) = await _copyDatabase(
        records,
        database,
        File('${partial.path}$_s$_databaseName'),
      );
    }
    // Listed only now: `create` saves the journal before the records, so
    // every batch of the copied database has its file by this time.
    final journal = _journalFiles(home);

    final batches = <Map<String, Object?>>[];
    final skippedBatches = <String>[];
    final batchDirectory = Directory('${partial.path}${_s}batches');
    await batchDirectory.create();
    for (final file in journal) {
      final fileName = _baseName(file.path);
      final bytes = await file.readAsBytes();
      if (!_isBatchRecord(fileName, bytes)) {
        skippedBatches.add(fileName);
        problems.add('batches/$fileName is not a readable batch record.');
        continue;
      }
      await File('${batchDirectory.path}$_s$fileName')
          .writeAsBytes(bytes, flush: true);
      batches.add({
        'name': fileName,
        'sha256': sha256.convert(bytes).toString(),
      });
    }

    final attachments = <Map<String, Object?>>[];
    final missing = <String>[];
    var copied = 0;
    for (final a in summary?.attachments ?? const <StoredAttachment>[]) {
      final relative = _attachmentName(a.sha256, a.mediaType);
      if (relative == null) {
        missing.add(a.sha256);
        problems.add('Attachment ${a.sha256} has an unknown hash or type.');
        continue;
      }
      final destination = File('$root$_s$relative');
      // Every snapshot shares this file, so a damaged copy is replaced: the
      // hash is checked, not only the size.
      if (!destination.existsSync() ||
          await destination.length() != a.sizeBytes ||
          await _sha256(destination) != a.sha256) {
        final source = File('${records.directory}$_s$relative');
        final bytes = source.existsSync() ? await source.readAsBytes() : null;
        if (bytes == null || sha256.convert(bytes).toString() != a.sha256) {
          missing.add(a.sha256);
          problems.add(
            'Attachment ${a.sha256} is ${bytes == null ? 'missing' : 'damaged'} '
            'in the record store.',
          );
          continue;
        }
        await _writeAtomically(destination, bytes);
        copied++;
      }
      attachments.add({
        'sha256': a.sha256,
        'mediaType': a.mediaType,
        'sizeBytes': a.sizeBytes,
      });
    }

    await File('${partial.path}$_s$_manifestName').writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'format': _format,
        'formatVersion': _formatVersion,
        'createdAt': now.toIso8601String(),
        'database': databaseEntry,
        'batches': batches,
        'attachments': attachments,
        'missingAttachments': missing,
        'skippedBatches': skippedBatches,
      }),
      flush: true,
    );
    final snapshot = await partial.rename('${snapshots.path}$_s$name');

    final result = <String, Object?>{
      'snapshot': snapshot.path,
      'database': summary?.rowCounts,
      'batches': batches.length,
      'attachments': {'total': attachments.length, 'copied': copied},
    };
    if (problems.isNotEmpty) {
      // No rotation: older snapshots may still hold what this one lacks.
      throw LedgerException(
        'backup_incomplete',
        'The snapshot was written, but not everything could be copied. No '
            'old snapshot was removed.',
        details: {...result, 'problems': problems},
      );
    }
    return {...result, 'removedSnapshots': await _rotate(snapshots)};
  }

  /// Copies the store with `VACUUM INTO` into a private file first, so
  /// writers are not held up by a slow backup folder, then into [target].
  Future<(Map<String, Object?>, DatabaseSummary)> _copyDatabase(
    RecordsLocation records,
    File database,
    File target,
  ) async {
    // The copy is in the home folder, so the lock is too: runs with other
    // backup folders share it.
    final lock = await _lock(records.directory, '.backup.lock');
    try {
      // A killed run leaves a full copy of the database behind.
      await _removeLeftovers(Directory(records.directory), '.backup-');
      final private = await Directory(records.directory).createTemp('.backup-');
      try {
        final copy = File('${private.path}$_s$_databaseName');
        final DatabaseSummary summary;
        try {
          _snapshotDatabase(database.path, copy.path);
          summary = inspectDatabase(copy.path);
        } on RecordStoreException catch (e) {
          if (e.code == RecordStoreErrors.storeBusy ||
              e.code == RecordStoreErrors.schemaTooNew) {
            rethrow;
          }
          throw LedgerException('backup_source_damaged', e.message);
        }
        // Hashed before it is copied, so a bad copy does not get a matching
        // hash.
        final hash = await _sha256(copy);
        await _writeAtomically(target, await copy.readAsBytes());
        if (await _sha256(target) != hash) {
          throw LedgerException(
            'backup_write_failed',
            'The copy of the database in the backup folder is damaged.',
          );
        }
        return (
          <String, Object?>{
            'sha256': hash,
            'schemaVersion': summary.schemaVersion,
            'rowCounts': summary.rowCounts,
          },
          summary,
        );
      } finally {
        await private.delete(recursive: true);
      }
    } finally {
      await lock.close();
    }
  }

  static Future<void> _removeLeftovers(
    Directory directory,
    String prefix,
  ) async {
    for (final entity in directory.listSync(followLinks: false)) {
      if (entity is Directory && _baseName(entity.path).startsWith(prefix)) {
        await entity.delete(recursive: true);
      }
    }
  }

  /// Deletes the finished snapshots the rotation does not keep. Attachment
  /// files stay: the record store never removes an attachment row.
  Future<List<String>> _rotate(Directory snapshots) async {
    final finished = _finishedSnapshots(snapshots);
    final keep = snapshotsToKeep(finished.map((s) => s.time));
    final removed = <String>[];
    // Two snapshots of one second share a time; keep both.
    for (final snapshot in finished) {
      if (keep.contains(snapshot.time)) continue;
      await snapshot.directory.delete(recursive: true);
      removed.add(_baseName(snapshot.directory.path));
    }
    return removed..sort();
  }

  static List<({Directory directory, DateTime time})> _finishedSnapshots(
    Directory snapshots,
  ) {
    if (!snapshots.existsSync()) return [];
    final result = <({Directory directory, DateTime time})>[];
    for (final entity in snapshots.listSync(followLinks: false)) {
      if (entity is! Directory) continue;
      final match = _snapshotName.firstMatch(_baseName(entity.path));
      if (match == null ||
          !File('${entity.path}$_s$_manifestName').existsSync()) {
        continue;
      }
      final p = [for (var i = 1; i <= 6; i++) int.parse(match[i]!)];
      result.add((
        directory: entity,
        time: DateTime.utc(p[0], p[1], p[2], p[3], p[4], p[5]),
      ));
    }
    return result..sort((a, b) {
      final byTime = a.time.compareTo(b.time);
      return byTime != 0
          ? byTime
          : a.directory.path.compareTo(b.directory.path);
    });
  }

  // ---------------------------------------------------------------- restore

  @override
  Future<Map<String, Object?>> restore({
    required String from,
    required String into,
    bool dryRun = false,
  }) => _guardIo('restore_failed', () async {
    final (root, snapshot) = _resolve(_absolute(from));
    final destination = _absolute(into);
    final plan = await _verify(root, snapshot);
    _checkDestination(destination);
    final result = <String, Object?>{
      'snapshot': snapshot,
      'into': destination,
      'dryRun': dryRun,
      'createdAt': plan.createdAt,
      'database': plan.rowCounts,
      'batches': plan.batches.length,
      'attachments': plan.attachments.length,
      if (plan.missing.isNotEmpty || plan.skippedBatches.isNotEmpty)
        'warnings': [
          if (plan.missing.isNotEmpty)
            {
              'code': 'attachments_missing',
              'message':
                  'The backup does not hold these attachments: '
                  '${plan.missing.join(', ')}',
            },
          if (plan.skippedBatches.isNotEmpty)
            {
              'code': 'batches_missing',
              'message':
                  'The backup was made without these batch records: '
                  '${plan.skippedBatches.join(', ')}',
            },
        ],
    };
    if (!dryRun) await _write(plan, destination);
    return result;
  });

  (String root, String snapshot) _resolve(String from) {
    if (File('$from$_s$_manifestName').existsSync()) {
      return (File(from).parent.parent.path, from);
    }
    final finished = _finishedSnapshots(Directory('$from${_s}snapshots'));
    if (finished.isEmpty) {
      throw LedgerException(
        'no_backup_found',
        '$from holds no finished snapshot.',
      );
    }
    return (from, finished.last.directory.path);
  }

  /// Checks every file of the snapshot against its manifest before anything
  /// is written.
  Future<_RestorePlan> _verify(String root, String snapshot) async {
    LedgerException damaged(String what) =>
        LedgerException('backup_damaged', 'The backup $snapshot: $what');

    final Map<String, Object?> manifest;
    try {
      manifest = (jsonDecode(
        await File('$snapshot$_s$_manifestName').readAsString(),
      ) as Map).cast<String, Object?>();
    } on Object catch (e) {
      throw damaged('the manifest cannot be read ($e).');
    }
    if (manifest['format'] != _format ||
        manifest['formatVersion'] != _formatVersion) {
      throw damaged('the manifest has an unknown format or version.');
    }

    try {
      final plan = _RestorePlan(manifest['createdAt']! as String);
      var listedByDatabase = const <StoredAttachment>[];
      final database = manifest['database'] as Map<String, Object?>?;
      if (database != null) {
        final file = File('$snapshot$_s$_databaseName');
        if (!file.existsSync() ||
            await _sha256(file) != database['sha256'] as String) {
          throw damaged('the database is missing or changed.');
        }
        final DatabaseSummary summary;
        try {
          summary = inspectDatabase(file.path);
        } on RecordStoreException catch (e) {
          throw damaged(e.message);
        }
        final expected = (database['rowCounts']! as Map).cast<String, int>();
        if (expected.length != summary.rowCounts.length ||
            expected.entries.any((e) => summary.rowCounts[e.key] != e.value)) {
          throw damaged('the row counts differ from the manifest.');
        }
        listedByDatabase = summary.attachments;
        plan.database = file;
        plan.rowCounts = summary.rowCounts;
      }
      for (final item in manifest['batches']! as List<Object?>) {
        final entry = (item! as Map).cast<String, Object?>();
        final name = entry['name']! as String;
        // The name becomes a path: accept only a batch file name.
        if (!name.endsWith('.json')) throw damaged('bad batch name "$name".');
        validateBatchId(name.substring(0, name.length - 5));
        final file = File('$snapshot${_s}batches$_s$name');
        if (!file.existsSync() || await _sha256(file) != entry['sha256']) {
          throw damaged('the batch record $name is missing or changed.');
        }
        plan.batches.add(file);
      }
      for (final item in manifest['attachments']! as List<Object?>) {
        final entry = (item! as Map).cast<String, Object?>();
        final hash = entry['sha256']! as String;
        final relative = _attachmentName(hash, entry['mediaType']! as String);
        if (relative == null) throw damaged('bad attachment entry "$hash".');
        final file = File('$root$_s$relative');
        if (!file.existsSync() || await _sha256(file) != hash) {
          throw damaged('the attachment $hash is missing or changed.');
        }
        plan.attachments.add((file: file, relative: relative));
      }
      // Whatever the database lists and the backup does not hold is missing,
      // whether the manifest says so or not.
      final held = {for (final a in plan.attachments) _baseName(a.relative)};
      plan.missing.addAll({
        ...(manifest['missingAttachments']! as List<Object?>).cast<String>(),
        for (final a in listedByDatabase)
          if (!held.any((name) => name.startsWith('${a.sha256}.'))) a.sha256,
      });
      plan.skippedBatches.addAll(
        (manifest['skippedBatches']! as List<Object?>).cast<String>(),
      );
      return plan;
    } on TypeError {
      throw damaged('the manifest is incomplete.');
    }
  }

  /// A restore never overwrites records: the destination must hold no record
  /// store (nor a journal SQLite would apply to the restored one) and no
  /// batch records. Other files, such as the stored login, are left alone.
  void _checkDestination(String into) {
    final database = RecordsLocation(into).databasePath;
    final taken = [
      for (final suffix in const ['', '-journal', '-wal', '-shm'])
        if (File('$database$suffix').existsSync()) '$database$suffix',
      if (_journalFiles(into).isNotEmpty) '$into${_s}batches',
    ];
    if (taken.isNotEmpty) {
      throw LedgerException(
        'restore_target_not_empty',
        'Restore does not overwrite. Move these away first, or restore into '
            'an empty folder.',
        details: taken,
      );
    }
  }

  Future<void> _write(_RestorePlan plan, String into) async {
    final records = RecordsLocation(into);
    await Directory(records.directory).create(recursive: true);
    for (final a in plan.attachments) {
      final target = File('${records.directory}$_s${a.relative}');
      await _writeAtomically(target, await a.file.readAsBytes());
    }
    for (final file in plan.batches) {
      final target = File('$into${_s}batches$_s${_baseName(file.path)}');
      await _writeAtomically(target, await file.readAsBytes());
    }
    // The database last: a restore that stops earlier can simply be removed
    // and repeated, and never looks complete.
    if (plan.database case final database?) {
      await _writeAtomically(
        File(records.databasePath),
        await database.readAsBytes(),
      );
    }
  }

  // ---------------------------------------------------------------- helpers

  void _checkTarget(String folder) {
    // Compared with links resolved, so a junction cannot lead around a check.
    final root = _resolveLinks(folder);
    final source = _resolveLinks(_absolute(home));
    if (_isInside(root, source) || _isInside(source, root)) {
      throw LedgerException(
        'invalid_backup_target',
        'The backup folder and $source must not contain each other.',
      );
    }
    final synced = [
      for (final key in const [
        'OneDrive',
        'OneDriveConsumer',
        'OneDriveCommercial',
      ])
        if (environment[key] case final value? when value.isNotEmpty)
          _resolveLinks(_absolute(value)),
    ];
    if (synced.any((folder) => _isInside(root, folder)) ||
        // The given names too: a link named like a cloud folder counts.
        [...folder.split(_s), ...root.split(_s)].any(_cloudFolder.hasMatch)) {
      throw LedgerException(
        'unencrypted_cloud_target',
        'The backup is not encrypted, so it must not go to a cloud-synced '
            'folder. Use a local or external disk, or a drive that encrypts '
            'before syncing (see the README, Backup).',
      );
    }
    final marked = File('$root$_s$_markerName').existsSync();
    if (!marked &&
        (Directory('$root${_s}snapshots').existsSync() ||
            Directory('$root${_s}attachments').existsSync())) {
      throw LedgerException(
        'invalid_backup_target',
        '$root has "snapshots" or "attachments" folders that this command did '
            'not make. Choose another folder.',
      );
    }
  }

  static Future<void> _mark(String root) async {
    final marker = File('$root$_s$_markerName');
    if (marker.existsSync()) return;
    await marker.writeAsString(
      jsonEncode({'format': _format, 'formatVersion': _formatVersion}),
      flush: true,
    );
  }

  /// Held for one run; the operating system frees it if the process dies.
  static Future<RandomAccessFile> _lock(String folder, String name) async {
    final file = await File('$folder$_s$name').open(mode: FileMode.write);
    try {
      return await file.lock(FileLock.exclusive);
    } on FileSystemException {
      await file.close();
      throw LedgerException('backup_busy', 'Another backup is using $folder.');
    }
  }

  static List<File> _journalFiles(String home) {
    final directory = Directory('$home${_s}batches');
    if (!directory.existsSync()) return [];
    return [
      for (final entity in directory.listSync(followLinks: false))
        if (entity is File && entity.path.endsWith('.json')) entity,
    ]..sort((a, b) => a.path.compareTo(b.path));
  }

  /// Whether the file is the journal record its name says. Anything else in
  /// the journal folder is not copied.
  static bool _isBatchRecord(String fileName, List<int> bytes) {
    try {
      final json = (jsonDecode(utf8.decode(bytes)) as Map)
          .cast<String, Object?>();
      final record = BatchRecord.fromJson(json);
      return '${validateBatchId(record.batch)}.json' == fileName;
    } on Object catch (e) {
      if (e is FormatException ||
          e is TypeError ||
          e is ArgumentError ||
          e is LedgerException) {
        return false;
      }
      rethrow;
    }
  }

  /// `attachments/ab/<sha256>.<ext>` with the platform separator, `null` for
  /// a hash or type the store does not write.
  static String? _attachmentName(String hash, String mediaType) {
    final type = AttachmentType.byMediaType(mediaType);
    if (type == null || !_hash.hasMatch(hash)) return null;
    return 'attachments$_s${hash.substring(0, 2)}$_s$hash.${type.extension}';
  }

  static Future<void> _writeAtomically(File target, List<int> bytes) async {
    await target.parent.create(recursive: true);
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(target.path);
  }

  static Future<String> _sha256(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  static Future<T> _guardIo<T>(String code, Future<T> Function() action) async {
    try {
      return await action();
    } on FileSystemException catch (e) {
      throw LedgerException(
        code,
        '${e.message}: ${e.path}${e.osError == null ? '' : ' '
                  '(${e.osError!.message})'}',
      );
    }
  }

  static String _absolute(String path) {
    final normalized = Directory(path).absolute.uri
        .normalizePath()
        .toFilePath();
    return normalized.length > 1 && normalized.endsWith(_s)
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
  }

  /// [path] with the links of its nearest existing folder resolved.
  static String _resolveLinks(String path) {
    var existing = Directory(path);
    while (!existing.existsSync() && existing.parent.path != existing.path) {
      existing = existing.parent;
    }
    try {
      final resolved = _absolute(existing.resolveSymbolicLinksSync());
      final rest = path.substring(existing.path.length);
      if (rest.isEmpty) return resolved;
      return _absolute('$resolved$_s$rest');
    } on FileSystemException {
      // Some virtual drives cannot resolve; the path is then taken as given.
      return path;
    }
  }

  static bool _isInside(String path, String folder) {
    // Windows paths ignore case.
    final a = Platform.isWindows ? path.toLowerCase() : path;
    final b = Platform.isWindows ? folder.toLowerCase() : folder;
    return a == b || a.startsWith(b.endsWith(_s) ? b : '$b$_s');
  }

  static String _baseName(String path) =>
      path.substring(path.lastIndexOf(_s) + 1);

  static String _stamp(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}T'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}Z';
  }
}

class _RestorePlan {
  _RestorePlan(this.createdAt);

  final String createdAt;
  File? database;
  Map<String, int>? rowCounts;
  final batches = <File>[];
  final attachments = <({File file, String relative})>[];
  final missing = <String>[];
  final skippedBatches = <String>[];
}
