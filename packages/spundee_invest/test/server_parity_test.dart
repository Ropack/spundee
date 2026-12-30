/// The C# import on the server (ADR-0027) must store the same rows as this
/// package. This test writes down what the CLI stores for a made-up history,
/// as SQL dumps in `fixtures/server/`; the server tests load the same files
/// (`server/tests/Spundee.Server.Tests/Trading212ImportTests.cs`).
///
/// After an intended change, regenerate the dumps with the environment
/// variable `UPDATE_FIXTURES=1` and run the server tests.
library;

import 'dart:convert';
import 'dart:io';

import 'package:spundee_invest/spundee_invest.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'fake_t212.dart';

const _dir = 'test/fixtures/server';

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('invest_parity'));
  tearDown(() => temp.deleteSync(recursive: true));

  Future<void> check(
    String fixture, {
    required bool csv,
    required bool api,
  }) async {
    final path = '${temp.path}${Platform.pathSeparator}t.db';
    final store = InvestStore.open(path, clock: () => DateTime.utc(2030, 6));
    if (csv) {
      final text = File('test/fixtures/activity_statement.csv');
      importCsv(store, text.readAsStringSync(), fileName: 'a.csv');
    }
    if (api) {
      final history =
          jsonDecode(File('$_dir/api_history.json').readAsStringSync()) as Map;
      List<Map<String, Object?>> items(String name) =>
          (history[name] as List).cast<Map<String, Object?>>();
      final fake = FakeT212(
        orders: items('orders'),
        dividends: items('dividends'),
        transactions: items('transactions'),
      );
      await syncHistory(
        T212Client(fake.client, T212Credentials('k', 's')),
        store,
      );
    }
    store.close();

    final dump = _dump(path);
    final file = File('$_dir/$fixture');
    if (Platform.environment['UPDATE_FIXTURES'] == '1') {
      file.writeAsStringSync(dump);
    }
    expect(file.readAsStringSync(), dump);
  }

  test(
    'store after an API sync',
    () => check('api.sql', csv: false, api: true),
  );
  test(
    'store after a CSV import',
    () => check('csv.sql', csv: true, api: false),
  );
  test(
    'store after a CSV import and an API sync',
    () => check('csv_then_api.sql', csv: true, api: true),
  );
}

/// The whole database as SQL: schema, schema version and rows.
String _dump(String path) {
  final db = sqlite3.open(path);
  try {
    final out = StringBuffer();
    for (final r in db.select(
      'SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY rowid',
    )) {
      out.writeln('${r['sql']};');
    }
    out.writeln('PRAGMA user_version = ${db.userVersion};');
    for (final t in db.select(
      "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY rowid",
    )) {
      final table = t['name'] as String;
      final columns = [
        for (final c in db.select('PRAGMA table_info($table)'))
          c['name'] as String,
      ];
      final values = columns.map((c) => 'quote($c)').join(" || ', ' || ");
      for (final r in db.select('SELECT $values AS v FROM $table ORDER BY 1')) {
        out.writeln(
          'INSERT INTO $table (${columns.join(', ')}) VALUES (${r['v']});',
        );
      }
    }
    return out.toString();
  } finally {
    db.close();
  }
}
