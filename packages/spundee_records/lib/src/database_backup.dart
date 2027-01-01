/// Consistent copies of the SQLite record store and the checks a backup and
/// its restore need (TREK-91).
library;

import 'package:sqlite3/sqlite3.dart';

import 'record_store.dart';
import 'schema.dart';

/// An attachment row of a record store file.
typedef StoredAttachment = ({String sha256, String mediaType, int sizeBytes});

/// What [inspectDatabase] read from a record store file.
class DatabaseSummary {
  DatabaseSummary({
    required this.schemaVersion,
    required this.rowCounts,
    required this.attachments,
  });

  final int schemaVersion;

  /// Number of rows of every table, deleted rows included.
  final Map<String, int> rowCounts;

  /// Every attachment row, deleted ones included.
  final List<StoredAttachment> attachments;
}

/// Writes a consistent copy of the store at [sourcePath] to [targetPath]
/// (which must not exist) with `VACUUM INTO`. Safe while other processes use
/// the store: the copy holds committed data only. Neither creates nor
/// migrates the source.
void snapshotDatabase(
  String sourcePath,
  String targetPath, {
  Duration busyTimeout = const Duration(seconds: 30),
}) {
  _withDatabase(sourcePath, OpenMode.readWrite, (db) {
    db.execute('PRAGMA busy_timeout = ${busyTimeout.inMilliseconds}');
    db.execute('VACUUM INTO ?', [targetPath]);
  });
}

/// Checks the store at [path] (`integrity_check`, `foreign_key_check`, known
/// schema version) and returns its row counts and attachments. Read-only.
DatabaseSummary inspectDatabase(String path) =>
    _withDatabase(path, OpenMode.readOnly, (db) {
      final integrity = db.select('PRAGMA integrity_check');
      if (integrity.length != 1 || integrity.first.columnAt(0) != 'ok') {
        throw RecordStoreException(
          RecordStoreErrors.storageFailed,
          'The database $path fails its integrity check.',
        );
      }
      if (db.select('PRAGMA foreign_key_check').isNotEmpty) {
        throw RecordStoreException(
          RecordStoreErrors.storageFailed,
          'The database $path has broken references.',
        );
      }
      final version = db.select('PRAGMA user_version').first.columnAt(0) as int;
      if (version > schemaVersion) {
        throw RecordStoreException(
          RecordStoreErrors.schemaTooNew,
          'The database $path has schema version $version; this program '
          'knows only up to $schemaVersion. Update the program.',
        );
      }
      final tables = [
        for (final row in db.select(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' ORDER BY name",
        ))
          row['name'] as String,
      ];
      return DatabaseSummary(
        schemaVersion: version,
        rowCounts: {
          for (final table in tables)
            table:
                db.select('SELECT COUNT(*) FROM "$table"').first.columnAt(0)
                    as int,
        },
        attachments: [
          if (tables.contains('attachments'))
            for (final row in db.select(
              'SELECT sha256, mediaType, sizeBytes FROM attachments '
              'ORDER BY sha256',
            ))
              (
                sha256: row['sha256'] as String,
                mediaType: row['mediaType'] as String,
                sizeBytes: row['sizeBytes'] as int,
              ),
        ],
      );
    });

T _withDatabase<T>(String path, OpenMode mode, T Function(Database) action) {
  Database? db;
  try {
    db = sqlite3.open(path, mode: mode);
    return action(db);
  } on SqliteException catch (e) {
    // 5 = SQLITE_BUSY, 6 = SQLITE_LOCKED.
    final busy = e.resultCode == 5 || e.resultCode == 6;
    throw RecordStoreException(
      busy ? RecordStoreErrors.storeBusy : RecordStoreErrors.storageFailed,
      'Cannot read the database $path: ${e.message}',
    );
  } finally {
    db?.close();
  }
}
