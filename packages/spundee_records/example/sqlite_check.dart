// Checks that a compiled program finds the native SQLite library.
// Writes one made-up record to a temporary database and reads it back.
//
//   dart compile exe example/sqlite_check.dart -o build/sqlite_check.exe
//   build/sqlite_check.exe
//
// See README.md for the result on Windows.

import 'dart:io';

import 'package:spundee_records/sqlite.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> main() async {
  final temp = Directory.systemTemp.createTempSync('spundee_records_check_');
  try {
    final store = SqliteRecordStore.open(
      '${temp.path}${Platform.pathSeparator}entries.db',
    );
    final now = DateTime.now().toUtc();
    final source = PaymentSource(
      id: newRecordId(),
      createdAt: now,
      updatedAt: now,
      nickname: 'check-card',
      kind: PaymentSourceKind.card,
      joint: true,
    );
    await store.addPaymentSource(source);
    final read = await store.paymentSourceByNickname('check-card');
    await store.close();
    if (read != source) {
      stderr.writeln('FAILED: the record did not round-trip.');
      exitCode = 1;
      return;
    }
    stdout.writeln(
      'OK: SQLite ${sqlite3.version.libVersion}, schema $schemaVersion',
    );
  } finally {
    temp.deleteSync(recursive: true);
  }
}
