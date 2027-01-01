/// SQLite implementation of the entry record store, its location on disk and
/// the attachment folder (ADR-0011). Needs `dart:io` and the native SQLite library.
library;

export 'spundee_records.dart';
export 'src/database_backup.dart';
export 'src/directory_attachment_files.dart';
export 'src/records_location.dart';
export 'src/schema.dart' show schemaMigrations, schemaVersion;
export 'src/sqlite_record_store.dart';
