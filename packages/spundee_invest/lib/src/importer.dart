/// API sync and CSV import into the store (ADR-0020).
library;

import 'dart:convert';

import 'api_mapping.dart';
import 'csv_import.dart';
import 'errors.dart';
import 'invest_store.dart';
import 'models.dart';
import 't212_client.dart';

/// Counts of one import, per kind.
class ImportCounts {
  int pages = 0;
  int items = 0;
  final outcomes = <PutOutcome, int>{};

  /// Orders without a fill: kept raw, no trade row.
  int notFilled = 0;

  /// Items that could not be mapped (kept raw); [problems] says why.
  int unmapped = 0;
  final problems = <String>{};
  bool full = false;
  bool complete = false;

  void count(PutOutcome o) => outcomes[o] = (outcomes[o] ?? 0) + 1;

  Map<String, Object?> toJson() => {
    'pages': pages,
    'items': items,
    for (final o in PutOutcome.values) o.name: outcomes[o] ?? 0,
    'notFilled': notFilled,
    'unmapped': unmapped,
    if (problems.isNotEmpty) 'problems': problems.toList()..sort(),
    'fullWalk': full,
    'complete': complete,
  };
}

const _endpoints = {
  HistoryKind.trade: HistoryEndpoint.orders,
  HistoryKind.dividend: HistoryEndpoint.dividends,
  HistoryKind.transaction: HistoryEndpoint.transactions,
};

/// The raw key of an API item: the order and fill ids for orders (an order
/// without a fill is kept too), `reference` otherwise.
String rawApiKey(HistoryKind kind, Map<String, Object?> item) {
  String? id(Object? m, String key) {
    if (m is! Map) return null;
    final v = m[key];
    return v is int || (v is String && v.isNotEmpty) ? '$v' : null;
  }

  final key = switch (kind) {
    HistoryKind.trade =>
      id(item['order'], 'id') == null
          ? null
          : '${id(item['order'], 'id')}/${id(item['fill'], 'id') ?? '-'}',
    _ => id(item, 'reference'),
  };
  if (key == null) {
    throw InvestException(
      'unexpected_item',
      'A Trading 212 ${kind.name} item has no id. The API may have changed.',
    );
  }
  return key;
}

HistoryRow? _map(HistoryKind kind, Map<String, Object?> item) => switch (kind) {
  HistoryKind.trade => tradeFromApi(item),
  HistoryKind.dividend => dividendFromApi(item),
  HistoryKind.transaction => transactionFromApi(item),
};

/// Pulls the history of every kind. The first sync of a kind (or [full])
/// walks all pages; later syncs stop after the first page whose items are
/// all stored already, since the API returns the newest items first.
/// Each page is stored in one transaction, so an interrupted sync keeps
/// what it read. A sync marks its start in the store before the first page
/// and clears the mark when it finishes; when the next run finds the mark
/// still set, it walks all pages, so the items of the pages that were never
/// read are fetched (an early stop would miss them).
Future<Map<HistoryKind, ImportCounts>> syncHistory(
  T212Client client,
  InvestStore store, {
  bool full = false,
  Iterable<HistoryKind> kinds = HistoryKind.values,
}) async {
  final result = <HistoryKind, ImportCounts>{};
  for (final kind in kinds) {
    final counts = result[kind] = ImportCounts();
    final state = store.syncState(kind);
    counts.full =
        full || state.lastFullSyncAt == null || state.syncStartedAt != null;
    store.markSyncStarted(kind);
    var stoppedEarly = false;
    await for (final page in client.pages(_endpoints[kind]!)) {
      counts.pages++;
      counts.items += page.items.length;
      final keys = [for (final item in page.items) rawApiKey(kind, item)];
      final allKnown =
          keys.isNotEmpty && keys.every((k) => store.hasRawApiItem(kind, k));
      store.transaction(() {
        for (var i = 0; i < page.items.length; i++) {
          final item = page.items[i];
          store.putRaw(Source.api, kind, keys[i], jsonEncode(item));
          final HistoryRow? row;
          try {
            row = _map(kind, item);
          } on InvestException catch (e) {
            counts.unmapped++;
            // Field names only: other messages may quote a value.
            counts.problems.add(
              e.code == 'unexpected_item' ? e.message : e.code,
            );
            continue;
          }
          if (row == null) {
            counts.notFilled++;
            continue;
          }
          counts.count(store.putApiRow(row));
        }
      });
      if (!counts.full && allKnown) {
        stoppedEarly = true;
        break;
      }
    }
    counts.complete = true;
    store.markSynced(kind, full: counts.full && !stoppedEarly);
  }
  return result;
}

/// Result of a CSV import.
class CsvImportResult {
  CsvImportResult(this.parse, this.counts);

  final CsvParseResult parse;
  final Map<HistoryKind, ImportCounts> counts;

  Map<String, Object?> toJson() => {
    'rows': parse.rowCount,
    for (final e in counts.entries)
      e.key.name: {
        for (final o in [
          PutOutcome.added,
          PutOutcome.matched,
          PutOutcome.already,
        ])
          o.name: e.value.outcomes[o] ?? 0,
      },
    'skippedActions': parse.skippedActions,
    'columns': parse.columns,
    'unusedColumns': parse.unusedColumns,
  };
}

/// Imports an activity statement CSV. With [dryRun] nothing is kept, but
/// the counts say what an import would add and match.
CsvImportResult importCsv(
  InvestStore store,
  String text, {
  required String fileName,
  bool dryRun = false,
}) {
  final parse = parseActivityCsv(text);
  final counts = {for (final k in HistoryKind.values) k: ImportCounts()};
  store.transaction(() {
    for (var i = 0; i < parse.rows.length; i++) {
      final row = parse.rows[i];
      final c = counts[row.kind]!;
      c.items++;
      store.putRaw(Source.csv, row.kind, row.csvKey!, jsonEncode(parse.raw[i]));
      c.count(store.putCsvRow(row));
    }
    if (!dryRun) {
      int total(PutOutcome o) =>
          counts.values.fold(0, (a, c) => a + (c.outcomes[o] ?? 0));
      store.recordCsvImport(
        fileName: fileName,
        rows: parse.rowCount,
        imported: total(PutOutcome.added),
        matched: total(PutOutcome.matched),
        skipped: parse.skippedActions.values.fold(0, (a, b) => a + b),
      );
    }
  }, commit: !dryRun);
  return CsvImportResult(parse, counts);
}
