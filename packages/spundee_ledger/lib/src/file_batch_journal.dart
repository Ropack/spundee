import 'dart:convert';
import 'dart:io';

import 'batch_journal.dart';
import 'ledger.dart';

/// Keeps one JSON file per batch in a directory, by default
/// `%APPDATA%\spundee\batches` (see `FileTokenStore.defaultHome`).
class FileBatchJournal implements BatchJournal {
  FileBatchJournal(this.directory);

  final Directory directory;

  @override
  String get location => directory.path;

  File _file(String batch) => File(
    '${directory.path}${Platform.pathSeparator}${validateBatchId(batch)}.json',
  );

  @override
  Future<bool> exists(String batch) async => _file(batch).existsSync();

  @override
  Future<void> save(BatchRecord record) async {
    final file = _file(record.batch);
    try {
      await directory.create(recursive: true);
      // Write a temporary file and rename it, so a crash never leaves a
      // half-written record.
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(record.toJson()),
        flush: true,
      );
      await tmp.rename(file.path);
    } on FileSystemException catch (e) {
      throw LedgerException(
        'journal_write_failed',
        'Could not write the batch journal ${file.path}: ${e.message}',
      );
    }
  }

  @override
  Future<BatchRecord?> load(String batch) async {
    final file = _file(batch);
    if (!file.existsSync()) return null;
    return _read(file);
  }

  @override
  Future<List<BatchRecord>> list() async {
    if (!directory.existsSync()) return const [];
    final records = <BatchRecord>[];
    for (final entity in directory.listSync()) {
      if (entity is File && entity.path.endsWith('.json')) {
        records.add(await _read(entity));
      }
    }
    return records..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  static Future<BatchRecord> _read(File file) async {
    try {
      return BatchRecord.fromJson(
        (jsonDecode(await file.readAsString()) as Map).cast<String, Object?>(),
      );
    } on Object catch (e) {
      if (e is! FormatException &&
          e is! TypeError &&
          e is! ArgumentError &&
          e is! FileSystemException) {
        rethrow;
      }
      throw LedgerException(
        'journal_corrupt',
        'The batch journal file ${file.path} cannot be read: $e',
      );
    }
  }
}
