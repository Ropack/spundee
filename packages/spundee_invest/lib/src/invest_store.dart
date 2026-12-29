/// SQLite store of the Trading 212 history (ADR-0020).
library;

import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'errors.dart';
import 'models.dart';
import 'schema.dart';
import 'values.dart';

/// What happened to one row put into the store.
enum PutOutcome {
  /// A new normalised row.
  added,

  /// The row describes one the other source already stored; the two are
  /// now one row (API data wins).
  matched,

  /// An API row whose content changed since the last sync.
  updated,

  /// An API row already stored with the same content.
  unchanged,

  /// A CSV row imported before.
  already,
}

/// Where the store lives: `<home>\invest\trading212.db`, next to the
/// credentials file `<home>\invest\trading212-key.dpapi`. `<home>` is
/// `SPUNDEE_LEDGER_HOME` or `%APPDATA%\spundee`, the home of the ledger CLI
/// and the entry record store (ADR-0011).
class InvestLocation {
  InvestLocation(this.home);

  factory InvestLocation.fromEnvironment(Map<String, String> env) =>
      InvestLocation(defaultHome(env));

  static String defaultHome(Map<String, String> env) {
    final override = env['SPUNDEE_LEDGER_HOME'];
    if (override != null && override.isNotEmpty) return override;
    final appData = env['APPDATA'];
    if (appData != null && appData.isNotEmpty) return '$appData${_sep}spundee';
    final home = env['HOME'] ?? '.';
    return '$home$_sep.config${_sep}spundee';
  }

  static String get _sep => Platform.pathSeparator;

  final String home;

  String get directory => '$home${_sep}invest';

  String get databasePath => '$directory${_sep}trading212.db';

  String get credentialsPath => '$directory${_sep}trading212-key.dpapi';

  /// Cache of the ČNB daily rates (gains report, ADR-0022).
  String get cnbRatesDirectory => '$directory${_sep}cnb';

  /// Gains reports and position check details (ADR-0022).
  String get reportsDirectory => '$directory${_sep}reports';

  /// The owner's splits that the broker history lacks (ADR-0022).
  String get splitsFile => '$directory${_sep}splits.csv';
}

class InvestStore {
  InvestStore._(this._db, this._clock);

  /// Opens (and creates or migrates) the database file at [path].
  factory InvestStore.open(String path, {DateTime Function()? clock}) {
    try {
      File(path).parent.createSync(recursive: true);
      return _init(sqlite3.open(path), clock);
    } on SqliteException catch (e) {
      throw InvestException(
        'store_open_failed',
        'Cannot open $path: ${e.message}',
      );
    }
  }

  /// An in-memory database, for tests.
  factory InvestStore.memory({DateTime Function()? clock}) =>
      _init(sqlite3.openInMemory(), clock);

  static InvestStore _init(Database db, DateTime Function()? clock) {
    try {
      db.execute('PRAGMA busy_timeout = 5000');
      db.execute('PRAGMA foreign_keys = ON');
      _migrate(db);
    } on Object {
      db.close();
      rethrow;
    }
    return InvestStore._(db, clock ?? DateTime.now);
  }

  static void _migrate(Database db) {
    while (true) {
      db.execute('BEGIN IMMEDIATE');
      try {
        final version = db.userVersion;
        if (version > investMigrations.length) {
          throw InvestException(
            'schema_too_new',
            'The store has schema version $version; this CLI knows up to '
                '${investMigrations.length}. Update the repository.',
          );
        }
        if (version == investMigrations.length) {
          db.execute('COMMIT');
          return;
        }
        db.execute(investMigrations[version]);
        db.userVersion = version + 1;
        db.execute('COMMIT');
      } on Object {
        db.execute('ROLLBACK');
        rethrow;
      }
    }
  }

  final Database _db;
  final DateTime Function() _clock;

  int get schemaVersion => _db.userVersion;

  String _now() => utcText(_clock());

  void close() => _db.close();

  /// Runs [action] in one transaction. When [commit] is false the changes
  /// are rolled back (dry run) and the result is still returned.
  T transaction<T>(T Function() action, {bool commit = true}) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = action();
      _db.execute(commit ? 'COMMIT' : 'ROLLBACK');
      return result;
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  static List<String> _columns(HistoryKind kind) => switch (kind) {
    HistoryKind.trade => tradeColumns,
    HistoryKind.dividend => dividendColumns,
    HistoryKind.transaction => transactionColumns,
  };

  /// Whether the raw API item with [key] is stored.
  bool hasRawApiItem(HistoryKind kind, String key) => _db.select(
    "SELECT 1 FROM raw_items WHERE source = 'api' AND kind = ? AND key = ?",
    [kind.name, key],
  ).isNotEmpty;

  /// Keeps a raw item. Returns whether it was new or its JSON changed.
  bool putRaw(Source source, HistoryKind kind, String key, String json) {
    final now = _now();
    final old = _db.select(
      'SELECT json FROM raw_items WHERE source = ? AND kind = ? AND key = ?',
      [source.name, kind.name, key],
    );
    if (old.isEmpty) {
      _db.execute(
        'INSERT INTO raw_items (source, kind, key, json, firstSeenAt, '
        'lastSeenAt) VALUES (?, ?, ?, ?, ?, ?)',
        [source.name, kind.name, key, json, now, now],
      );
      return true;
    }
    final changed = old.first['json'] != json;
    _db.execute(
      'UPDATE raw_items SET json = ?, lastSeenAt = ? WHERE source = ? AND '
      'kind = ? AND key = ?',
      [json, now, source.name, kind.name, key],
    );
    return changed;
  }

  /// Puts a normalised row from the API: updates the row with the same API
  /// id, or completes a CSV row with the same match key, or adds a row.
  PutOutcome putApiRow(HistoryRow row) {
    final table = row.kind.table;
    final columns = _columns(row.kind);
    final apiKey = row.apiKey!;
    final existing = _db.select('SELECT * FROM $table WHERE apiKey = ?', [
      apiKey,
    ]);
    if (existing.isNotEmpty) {
      final current = existing.first;
      final same = columns.every((c) => current[c] == row.fields[c]);
      final sameCharges = _chargesEqual(current['id'] as String, row);
      if (same && sameCharges) return PutOutcome.unchanged;
      _updateFields(row.kind, current['id'] as String, row.fields);
      _replaceCharges(current['id'] as String, row);
      return PutOutcome.updated;
    }
    String? twin;
    if (row.altCsvId != null) {
      final byId = _db.select(
        'SELECT id FROM $table WHERE csvId = ? AND apiKey IS NULL LIMIT 2',
        [row.altCsvId],
      );
      if (byId.length == 1) twin = byId.first['id'] as String;
    }
    twin ??=
        _db.select(
              'SELECT id FROM $table WHERE matchKey = ? AND apiKey IS NULL '
              'ORDER BY createdAt, id LIMIT 1',
              [row.matchKey],
            ).firstOrNull?['id']
            as String?;
    if (twin != null) {
      final id = twin;
      _db.execute('UPDATE $table SET apiKey = ? WHERE id = ?', [apiKey, id]);
      _updateFields(row.kind, id, row.fields, matchKey: row.matchKey);
      _replaceCharges(id, row);
      return PutOutcome.matched;
    }
    _insert(row, 'api:$apiKey');
    return PutOutcome.added;
  }

  /// Puts a normalised row from the CSV: nothing when the CSV row was
  /// imported before; otherwise links it to the API row it describes (by
  /// [HistoryRow.altApiMatch] when that finds exactly one row, else by the
  /// match key), or adds a row.
  PutOutcome putCsvRow(HistoryRow row) {
    final table = row.kind.table;
    final csvKey = row.csvKey!;
    if (_db.select('SELECT 1 FROM $table WHERE csvKey = ?', [
      csvKey,
    ]).isNotEmpty) {
      return PutOutcome.already;
    }
    String? twin;
    final alt = row.altApiMatch;
    if (alt != null) {
      final byId = _db.select(
        'SELECT id FROM $table WHERE ${_safeColumn(row.kind, alt.$1)} = ? '
        'AND csvKey IS NULL LIMIT 2',
        [alt.$2],
      );
      if (byId.length == 1) twin = byId.first['id'] as String;
    }
    if (twin == null) {
      final byKey = _db.select(
        'SELECT id FROM $table WHERE matchKey = ? AND csvKey IS NULL '
        'ORDER BY createdAt, id LIMIT 1',
        [row.matchKey],
      );
      if (byKey.isNotEmpty) twin = byKey.first['id'] as String;
    }
    if (twin != null) {
      _db.execute(
        'UPDATE $table SET csvKey = ?, csvId = ?, updatedAt = ? WHERE id = ?',
        [csvKey, row.csvId, _now(), twin],
      );
      _replaceCharges(twin, row);
      return PutOutcome.matched;
    }
    _insert(row, 'csv:$csvKey');
    return PutOutcome.added;
  }

  String _safeColumn(HistoryKind kind, String column) {
    if (column == 'apiKey' || _columns(kind).contains(column)) return column;
    throw ArgumentError.value(column, 'column');
  }

  void _insert(HistoryRow row, String id) {
    final columns = _columns(row.kind);
    final now = _now();
    final names = [
      'id',
      'matchKey',
      'apiKey',
      'csvKey',
      'csvId',
      'createdAt',
      'updatedAt',
      ...columns,
    ];
    _db.execute(
      'INSERT INTO ${row.kind.table} (${names.join(', ')}) VALUES '
      '(${List.filled(names.length, '?').join(', ')})',
      [
        id,
        row.matchKey,
        row.apiKey,
        row.csvKey,
        row.csvId,
        now,
        now,
        for (final c in columns) row.fields[c],
      ],
    );
    _replaceCharges(id, row);
  }

  void _updateFields(
    HistoryKind kind,
    String id,
    Map<String, Object?> fields, {
    String? matchKey,
  }) {
    final columns = _columns(kind);
    _db.execute(
      'UPDATE ${kind.table} SET ${[for (final c in columns) '$c = ?'].join(', ')}, '
      'updatedAt = ?${matchKey == null ? '' : ', matchKey = ?'} WHERE id = ?',
      [for (final c in columns) fields[c], _now(), ?matchKey, id],
    );
  }

  bool _chargesEqual(String tradeId, HistoryRow row) {
    if (row.kind != HistoryKind.trade) return true;
    final stored = _charges(tradeId, row.source);
    if (stored.length != row.charges.length) return false;
    for (var i = 0; i < stored.length; i++) {
      final a = stored[i];
      final b = row.charges[i];
      if (a.name != b.name ||
          a.amount != b.amount ||
          a.currency != b.currency) {
        return false;
      }
    }
    return true;
  }

  void _replaceCharges(String tradeId, HistoryRow row) {
    if (row.kind != HistoryKind.trade) return;
    _db.execute('DELETE FROM trade_charges WHERE tradeId = ? AND source = ?', [
      tradeId,
      row.source.name,
    ]);
    for (var i = 0; i < row.charges.length; i++) {
      final c = row.charges[i];
      _db.execute(
        'INSERT INTO trade_charges (tradeId, source, position, name, amount, '
        'currency) VALUES (?, ?, ?, ?, ?, ?)',
        [tradeId, row.source.name, i, c.name, c.amount, c.currency],
      );
    }
  }

  List<Charge> _charges(String tradeId, Source source) => [
    for (final r in _db.select(
      'SELECT name, amount, currency FROM trade_charges WHERE tradeId = ? '
      'AND source = ? ORDER BY position',
      [tradeId, source.name],
    ))
      Charge(
        name: r['name'] as String,
        amount: r['amount'] as String,
        currency: r['currency'] as String?,
      ),
  ];

  // ---- sync state ----

  /// The sync state of [kind]. `syncStartedAt` is set while a sync runs
  /// and left set when it did not finish.
  ({String? lastSyncAt, String? lastFullSyncAt, String? syncStartedAt})
  syncState(HistoryKind kind) {
    final r = _db.select(
      'SELECT lastSyncAt, lastFullSyncAt, syncStartedAt FROM sync_state '
      'WHERE kind = ?',
      [kind.name],
    );
    if (r.isEmpty) {
      return (lastSyncAt: null, lastFullSyncAt: null, syncStartedAt: null);
    }
    return (
      lastSyncAt: r.first['lastSyncAt'] as String?,
      lastFullSyncAt: r.first['lastFullSyncAt'] as String?,
      syncStartedAt: r.first['syncStartedAt'] as String?,
    );
  }

  /// Records that a sync of [kind] starts; [markSynced] clears it. Must be
  /// stored before the first page, so that a sync that fails half way is
  /// seen by the next run.
  void markSyncStarted(HistoryKind kind) {
    _db.execute(
      'INSERT INTO sync_state (kind, syncStartedAt) VALUES (?, ?) '
      'ON CONFLICT(kind) DO UPDATE SET syncStartedAt = excluded.syncStartedAt',
      [kind.name, _now()],
    );
  }

  void markSynced(HistoryKind kind, {required bool full}) {
    final now = _now();
    _db.execute(
      'INSERT INTO sync_state (kind, lastSyncAt, lastFullSyncAt) '
      'VALUES (?, ?, ?) ON CONFLICT(kind) DO UPDATE SET '
      'lastSyncAt = excluded.lastSyncAt, '
      'lastFullSyncAt = COALESCE(excluded.lastFullSyncAt, lastFullSyncAt), '
      'syncStartedAt = NULL',
      [kind.name, now, full ? now : null],
    );
  }

  void recordCsvImport({
    required String fileName,
    required int rows,
    required int imported,
    required int matched,
    required int skipped,
  }) {
    _db.execute(
      'INSERT INTO csv_imports (importedAt, fileName, rows, imported, '
      'matched, skipped) VALUES (?, ?, ?, ?, ?, ?)',
      [_now(), fileName, rows, imported, matched, skipped],
    );
  }

  // ---- queries ----

  /// Rows of [kind], oldest first, filtered by UTC calendar [year], [isin]
  /// and (trades) [side]. Each row carries its source (`api`, `csv` or
  /// `api+csv`) and, for trades, its charges (the API's when there are
  /// both).
  List<Map<String, Object?>> list(
    HistoryKind kind, {
    int? year,
    String? isin,
    String? side,
    String? type,
    int? limit,
  }) {
    final timeColumn = switch (kind) {
      HistoryKind.trade => 'filledAt',
      HistoryKind.dividend => 'paidAt',
      HistoryKind.transaction => 'time',
    };
    final where = <String>[];
    final params = <Object?>[];
    if (year != null) {
      where.add('$timeColumn >= ? AND $timeColumn < ?');
      params.addAll([
        '${year.toString().padLeft(4, '0')}-',
        '${(year + 1).toString().padLeft(4, '0')}-',
      ]);
    }
    if (isin != null && kind != HistoryKind.transaction) {
      where.add('isin = ?');
      params.add(isin);
    }
    if (side != null && kind == HistoryKind.trade) {
      where.add('side = ?');
      params.add(side);
    }
    if (type != null && kind != HistoryKind.trade) {
      where.add('type = ?');
      params.add(type);
    }
    final sql = StringBuffer('SELECT * FROM ${kind.table}');
    if (where.isNotEmpty) sql.write(' WHERE ${where.join(' AND ')}');
    sql.write(' ORDER BY $timeColumn, id');
    if (limit != null) {
      sql.write(' LIMIT ?');
      params.add(limit);
    }
    return [
      for (final r in _db.select(sql.toString(), params))
        {
          'id': r['id'],
          'source': _sourceOf(r),
          for (final c in _columns(kind)) c: r[c],
          if (kind == HistoryKind.trade)
            'charges': [
              for (final c in _preferredCharges(
                r['id'] as String,
                hasApi: r['apiKey'] != null,
              ))
                c.toJson(),
            ],
        },
    ];
  }

  List<Charge> _preferredCharges(String tradeId, {required bool hasApi}) =>
      hasApi ? _charges(tradeId, Source.api) : _charges(tradeId, Source.csv);

  static String _sourceOf(Row r) =>
      switch ((r['apiKey'] != null, r['csvKey'] != null)) {
        (true, true) => 'api+csv',
        (true, false) => 'api',
        _ => 'csv',
      };

  /// Counts for `status`: rows per kind and source, per type, the sync
  /// state, the CSV imports, and the field names seen in raw API items
  /// (names only, no values), by kind.
  Map<String, Object?> status() {
    Map<String, int> bySource(String table) => {
      for (final r in _db.select(
        'SELECT CASE WHEN apiKey IS NOT NULL AND csvKey IS NOT NULL '
        "THEN 'api+csv' WHEN apiKey IS NOT NULL THEN 'api' ELSE 'csv' END "
        'AS s, COUNT(*) AS n FROM $table GROUP BY s ORDER BY s',
      ))
        r['s'] as String: r['n'] as int,
    };
    Map<String, int> byColumn(String table, String column) => {
      for (final r in _db.select(
        'SELECT $column AS k, COUNT(*) AS n FROM $table GROUP BY k ORDER BY k',
      ))
        '${r['k']}': r['n'] as int,
    };
    final rawFields = <String, Set<String>>{};
    for (final r in _db.select(
      "SELECT kind, json FROM raw_items WHERE source = 'api'",
    )) {
      final names = rawFields.putIfAbsent(r['kind'] as String, () => {});
      _collectFieldNames(r['json'] as String, names);
    }
    return {
      'trades': {
        'bySource': bySource('trades'),
        'bySide': byColumn('trades', 'side'),
        'byFillType': byColumn('trades', 'fillType'),
      },
      'dividends': {
        'bySource': bySource('dividends'),
        'byType': byColumn('dividends', 'type'),
      },
      'transactions': {
        'bySource': bySource('cash_transactions'),
        'byType': byColumn('cash_transactions', 'type'),
      },
      'rawItems': {
        for (final r in _db.select(
          'SELECT source, kind, COUNT(*) AS n FROM raw_items '
          'GROUP BY source, kind ORDER BY source, kind',
        ))
          '${r['source']}.${r['kind']}': r['n'] as int,
      },
      'apiFieldNames': {
        for (final e in rawFields.entries) e.key: (e.value.toList()..sort()),
      },
      'sync': {
        for (final kind in HistoryKind.values)
          kind.name: {
            'lastSyncAt': syncState(kind).lastSyncAt,
            'lastFullSyncAt': syncState(kind).lastFullSyncAt,
            'unfinished': syncState(kind).syncStartedAt != null,
          },
      },
      'csvImports': _db
          .select('SELECT COUNT(*) AS n FROM csv_imports')
          .first['n'],
    };
  }
}

/// Adds the dotted field paths of a JSON object (`order.instrument.isin`)
/// to [names]. Values are never collected.
void _collectFieldNames(String json, Set<String> names) {
  void walk(Object? value, String prefix) {
    if (value is Map) {
      for (final e in value.entries) {
        final path = prefix.isEmpty ? '${e.key}' : '$prefix.${e.key}';
        names.add(path);
        walk(e.value, path);
      }
    } else if (value is List) {
      for (final v in value) {
        walk(v, '$prefix[]');
      }
    }
  }

  walk(_decode(json), '');
}

Object? _decode(String json) {
  try {
    return jsonDecode(json);
  } on FormatException {
    return null;
  }
}
