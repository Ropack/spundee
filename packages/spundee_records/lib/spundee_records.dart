/// Entry record store core (ADR-0011): models, the `RecordStore` interface,
/// an in-memory implementation and the attachment rules. Pure Dart without `dart:io` or FFI, so the
/// app and a hosted server can use it.
///
/// The SQLite implementation and the on-disk location are in
/// `package:spundee_records/sqlite.dart`.
library;

export 'src/attachments.dart';
export 'src/currencies.dart';
export 'src/ids.dart';
export 'src/memory_record_store.dart';
export 'src/models.dart';
export 'src/record_store.dart';
