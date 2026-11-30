import 'dart:convert';
import 'dart:io';

import 'batch_journal.dart';

/// Keeps one JSON file per batch in a directory, by default
/// `%APPDATA%\spundee\batches` (see `FileTokenStore.defaultHome`).
class FileBatchJournal implements BatchJournal {
  FileBatchJournal(this.directory);

  final Directory directory;

  @override
  String get location => directory.path;

  File _file(String batch) =>
      File('${directory.path}${Platform.pathSeparator}$batch.json');

  @override
  Future<bool> exists(String batch) async => _file(batch).existsSync();

  @override
  Future<void> save(BatchRecord record) async {
    await directory.create(recursive: true);
    await _file(record.batch).writeAsString(
      const JsonEncoder.withIndent('  ').convert(record.toJson()),
    );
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

  static Future<BatchRecord> _read(File file) async => BatchRecord.fromJson(
    (jsonDecode(await file.readAsString()) as Map).cast<String, Object?>(),
  );
}
