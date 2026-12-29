/// The `invest` command line (ADR-0020): one JSON line on stdout per call.
/// The command contract is in the package README.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'cnb_rates.dart';
import 'credentials.dart';
import 'csv_import.dart';
import 'decimal.dart';
import 'errors.dart';
import 'gains.dart';
import 'gains_report.dart';
import 'importer.dart';
import 'invest_store.dart';
import 'manual_splits.dart';
import 'models.dart';
import 't212_client.dart';
import 'tax_calendar.dart';

const investUsage = '''
invest key set            Owner only, in a terminal: asks for the Trading 212 API key and secret without showing them, stores them with Windows DPAPI.
invest key status         Whether a key is stored.
invest key check          Reads one item from each history endpoint to check the key and its scopes.
invest key delete         Forgets the stored key.
invest sync [--full]      Pulls orders, dividends and cash transactions; the first sync (or --full) reads the whole history.
invest import-csv <file> [--dry-run]
                          Imports an activity statement CSV; rows already stored from the API are matched, not added.
invest list trades|dividends|transactions [--year YYYY] [--isin ISIN] [--side BUY|SELL] [--type TYPE] [--limit N]
invest status             Counts per kind, source and type; last sync; API field names (no values).
invest gains --year YYYY [--include-fx-fee] [--us-lag N] [--uk-lag N] [--eu-lag N] [--borderline-days N]
                          Realised gains of the tax year's sales (FIFO, ČNB daily and uniform rates); writes the report
                          as text, CSV and JSON outside the repository and prints only counts and file paths. Not tax advice.
invest positions-check [--details]
                          Compares the open lots after matching with the current Trading 212 positions per ISIN
                          (needs the key's portfolio scope); prints only counts. --details writes the differences to a file.
Add --pretty for indented JSON.''';

/// Terminal and file access, injectable for tests.
class InvestIo {
  const InvestIo({required this.readFile, required this.promptSecret});

  /// Reads a file's bytes; throws [InvestException] `file_not_found` or
  /// `file_read_failed`.
  final Future<List<int>> Function(String path) readFile;

  /// Asks on the terminal without echo; `null` when there is no
  /// interactive terminal (for example when Claude runs the command).
  final String? Function(String question) promptSecret;
}

class InvestCli {
  InvestCli({
    required this.credentials,
    required this.openStore,
    required this.httpClient,
    required this.io,
    required this.out,
    this.buildClient,
    this.rateLoader,
    this.reportsDirectory,
    this.writeFile,
    this.readSplits,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final CredentialStore credentials;

  /// Opens the store; called once per command that needs it. The caller
  /// closes it.
  final InvestStore Function() openStore;
  final http.Client httpClient;
  final InvestIo io;
  final void Function(String line) out;

  /// Builds the API client; tests pass one with a fake clock and sleep.
  final T212Client Function(http.Client, T212Credentials)? buildClient;

  /// Loads ČNB rates (gains report); `null` uses api.cnb.cz without a
  /// cache.
  final CnbRateLoader Function()? rateLoader;

  /// Where `gains` and `positions-check --details` write their files
  /// (outside the repository).
  final String? reportsDirectory;

  /// Writes a report file; `null` writes nothing (the paths are still
  /// reported).
  final void Function(String path, String content)? writeFile;

  /// Reads the owner's splits file (`ISIN,YYYY-MM-DD,NEW:OLD` per line);
  /// returns `null` when there is none. `null` means no splits file.
  final Future<String?> Function()? readSplits;

  Future<List<ManualSplit>> _manualSplits() async {
    final text = await readSplits?.call();
    return text == null ? const [] : parseManualSplits(text);
  }

  final DateTime Function() clock;

  bool _pretty = false;

  Future<int> run(List<String> arguments) async {
    final args = [...arguments];
    _pretty = args.remove('--pretty');
    if (args.isEmpty || args.first == 'help' || args.first == '--help') {
      _emit({'ok': true, 'usage': investUsage});
      return 0;
    }
    final command = args.removeAt(0);
    try {
      final result = await switch (command) {
        'key' => _key(args),
        'sync' => _sync(args),
        'import-csv' => _importCsv(args),
        'list' => _list(args),
        'status' => _status(args),
        'gains' => _gains(args),
        'positions-check' => _positionsCheck(args),
        _ => throw _UsageError('Unknown command "$command".'),
      };
      _emit({'ok': true, ...result});
      return 0;
    } on _UsageError catch (e) {
      _emit({
        'ok': false,
        'error': {'code': 'usage', 'message': e.message},
        'usage': investUsage,
      });
      return 2;
    } on InvestException catch (e) {
      _emit({'ok': false, 'error': e.toJson()});
      return 1;
    } on Object catch (e) {
      final network = e is http.ClientException || e is TimeoutException;
      _emit({
        'ok': false,
        'error': {
          'code': network ? 'network_error' : 'internal',
          // The type only: a message could quote request details.
          'message': network
              ? 'Could not reach Trading 212.'
              : 'Unexpected error (${e.runtimeType}).',
        },
      });
      return 1;
    }
  }

  // ---- key ----

  Future<Map<String, Object?>> _key(List<String> args) async {
    if (args.length != 1) {
      throw _UsageError(
        'Use `key set`, `key status`, `key check` or '
        '`key delete`. The key is never passed as an argument.',
      );
    }
    switch (args.single) {
      case 'set':
        return _keySet();
      case 'status':
        return {
          'stored': await credentials.exists(),
          'location': credentials.location,
        };
      case 'delete':
        await credentials.delete();
        return {'stored': false, 'location': credentials.location};
      case 'check':
        return _keyCheck();
      default:
        throw _UsageError('Unknown key command "${args.single}".');
    }
  }

  Future<Map<String, Object?>> _keySet() async {
    const intro =
        'Trading 212 API key (input hidden; create it in the Trading 212 app '
        'with the history scopes and portfolio, no trading scopes): ';
    final key = io.promptSecret(intro);
    if (key == null) {
      throw InvestException(
        'no_terminal',
        'The key can only be entered in an interactive terminal. The owner '
            'runs `tool\\invest.cmd key set` in their own terminal.',
      );
    }
    final secret = io.promptSecret('Trading 212 API secret (input hidden): ');
    if (key.trim().isEmpty || secret == null || secret.trim().isEmpty) {
      throw InvestException(
        'key_empty',
        'The API key and secret must not be empty. Nothing was stored.',
      );
    }
    await credentials.write(T212Credentials(key.trim(), secret.trim()));
    return {'stored': true, 'location': credentials.location};
  }

  Future<Map<String, Object?>> _keyCheck() async {
    final client = await _client();
    final scopes = <String, String>{};
    for (final endpoint in HistoryEndpoint.values) {
      try {
        await client.probe(endpoint);
        scopes[endpoint.scope] = 'ok';
      } on InvestException catch (e) {
        if (e.code == 'unauthorized') rethrow;
        scopes[endpoint.scope] = e.code;
      }
    }
    try {
      await client.positions();
      scopes[positionsScope] = 'ok';
    } on InvestException catch (e) {
      if (e.code == 'unauthorized') rethrow;
      scopes[positionsScope] = e.code;
    }
    return {'scopes': scopes, 'requests': client.stats.toJson()};
  }

  Future<T212Client> _client() async {
    final c = await credentials.read();
    if (c == null) {
      throw InvestException(
        'no_key',
        'No Trading 212 API key is stored. The owner runs '
            '`tool\\invest.cmd key set` in their own terminal.',
      );
    }
    return buildClient?.call(httpClient, c) ?? T212Client(httpClient, c);
  }

  // ---- sync and import ----

  Future<Map<String, Object?>> _sync(List<String> args) async {
    final full = args.remove('--full');
    if (args.isNotEmpty) throw _UsageError('Unexpected "${args.first}".');
    final client = await _client();
    final store = openStore();
    final result = await syncHistory(client, store, full: full);
    return {
      for (final e in result.entries) e.key.name: e.value.toJson(),
      'requests': client.stats.toJson(),
    };
  }

  Future<Map<String, Object?>> _importCsv(List<String> args) async {
    final dryRun = args.remove('--dry-run');
    if (args.length != 1) {
      throw _UsageError('Use `import-csv <file> [--dry-run]`.');
    }
    final path = args.single;
    final bytes = await io.readFile(path);
    final text = decodeCsvBytes(bytes);
    final store = openStore();
    final name = path.split(RegExp(r'[\\/]')).last;
    final result = importCsv(store, text, fileName: name, dryRun: dryRun);
    return {'dryRun': dryRun, ...result.toJson()};
  }

  // ---- queries ----

  Future<Map<String, Object?>> _list(List<String> args) async {
    if (args.isEmpty) {
      throw _UsageError('Use `list trades|dividends|transactions`.');
    }
    final kind = switch (args.removeAt(0)) {
      'trades' => HistoryKind.trade,
      'dividends' => HistoryKind.dividend,
      'transactions' => HistoryKind.transaction,
      final other => throw _UsageError('Unknown list "$other".'),
    };
    final options = _options(args, {
      '--year',
      '--isin',
      '--side',
      '--type',
      '--limit',
    });
    int? integer(String name, int min, int max) {
      final v = options[name];
      if (v == null) return null;
      final n = int.tryParse(v);
      if (n == null || n < min || n > max) {
        throw _UsageError('$name must be a number from $min to $max.');
      }
      return n;
    }

    final side = options['--side']?.toUpperCase();
    if (side != null && side != 'BUY' && side != 'SELL') {
      throw _UsageError('--side must be BUY or SELL.');
    }
    final items = openStore().list(
      kind,
      year: integer('--year', 1900, 9999),
      isin: options['--isin']?.toUpperCase(),
      side: side,
      type: options['--type']?.toUpperCase(),
      limit: integer('--limit', 1, 100000),
    );
    return {'count': items.length, 'items': items};
  }

  Future<Map<String, Object?>> _status(List<String> args) async {
    if (args.isNotEmpty) throw _UsageError('Unexpected "${args.first}".');
    return {'keyStored': await credentials.exists(), ...openStore().status()};
  }

  // ---- gains ----

  List<Fill> _fills(InvestStore store) => [
    for (final row in store.list(HistoryKind.trade)) Fill.fromRow(row),
  ];

  /// Matches the fills up to 31 December of [year]: later fills cannot change
  /// that year's results, and their exchange rates may not be published yet.
  Future<(LotMatching, CnbRates)> _match(
    InvestStore store,
    GainsSettings settings,
    int year,
  ) async {
    final fills = [
      for (final f in _fills(store))
        if (f.tradeDay.year <= year) f,
    ];
    final years = <int>{
      for (final f in fills) ...[f.tradeDay.year, f.tradeDay.year - 1],
      year,
    };
    final splits = await _manualSplits();
    final loader =
        rateLoader?.call() ??
        CnbRateLoader(httpClient: httpClient, directory: null, clock: clock);
    final rates = await loader.load(years);
    return (
      matchLots(fills, rates, settings: settings, manualSplits: splits),
      rates,
    );
  }

  Future<Map<String, Object?>> _gains(List<String> args) async {
    final includeFx = args.remove('--include-fx-fee');
    final options = _options(args, {
      '--year',
      '--us-lag',
      '--uk-lag',
      '--eu-lag',
      '--borderline-days',
    });
    int? integer(String name, int min, int max) {
      final v = options[name];
      if (v == null) return null;
      final n = int.tryParse(v);
      if (n == null || n < min || n > max) {
        throw _UsageError('$name must be a number from $min to $max.');
      }
      return n;
    }

    final year = integer('--year', 2000, 2100);
    if (year == null) throw _UsageError('Use `gains --year YYYY`.');
    const defaults = SettlementLags();
    final settings = GainsSettings(
      includeFxFee: includeFx,
      lags: SettlementLags(
        us: integer('--us-lag', 0, 10) ?? defaults.us,
        uk: integer('--uk-lag', 0, 10) ?? defaults.uk,
        eu: integer('--eu-lag', 0, 10) ?? defaults.eu,
      ),
      borderlineDays: integer('--borderline-days', 0, 30) ?? 3,
    );
    final (matching, rates) = await _match(openStore(), settings, year);
    final report = GainsReport(
      year: year,
      matching: matching,
      rates: rates,
      settings: settings,
      generatedAt: clock(),
    );
    final base = 'gains-$year${includeFx ? '-fxfee' : ''}';
    final files = {
      'text': _report('$base.txt', report.toText()),
      'csv': _report('$base.csv', report.toCsv()),
      'json': _report('$base.json', report.toJsonText()),
    };
    // Counts and paths only: amounts, ISINs and trades stay in the files.
    return {
      'year': year,
      'disclaimer': gainsDisclaimer,
      'counts': report.counts,
      'warnings': report.warnings,
      'files': files,
    };
  }

  Future<Map<String, Object?>> _positionsCheck(List<String> args) async {
    final details = args.remove('--details');
    if (args.isNotEmpty) throw _UsageError('Unexpected "${args.first}".');
    final client = await _client();
    final positions = <String, Dec>{};
    for (final p in await client.positions()) {
      final instrument = p['instrument'];
      final isin = instrument is Map ? instrument['isin'] : null;
      final quantity = p['quantity'];
      if (isin is! String || quantity is! num) {
        throw InvestException(
          'unexpected_response',
          'A Trading 212 position has no instrument.isin or quantity.',
        );
      }
      positions[isin] = (positions[isin] ?? Dec.zero) + Dec.from(quantity);
    }
    // Quantities only: no exchange rate is needed.
    final matching = matchQuantities(
      _fills(openStore()),
      manualSplits: await _manualSplits(),
    );
    final open = matching.openQuantities;
    final isins = {...positions.keys, ...open.keys};
    var match = 0;
    var nearMatch = 0;
    var mismatch = 0;
    var onlyLots = 0;
    var onlyPositions = 0;
    final tolerance = Dec.parse('0.000001');
    final lines = <String>['isin,openLots,position,difference'];
    for (final isin in isins.toList()..sort()) {
      final a = open[isin];
      final b = positions[isin];
      if (a == null) {
        onlyPositions++;
      } else if (b == null) {
        onlyLots++;
      } else if (a == b) {
        match++;
        continue;
      } else if ((a - b).abs() <= tolerance) {
        nearMatch++;
      } else {
        mismatch++;
      }
      final diff = (a ?? Dec.zero) - (b ?? Dec.zero);
      lines.add('$isin,${a ?? ''},${b ?? ''},$diff');
    }
    return {
      'isins': isins.length,
      'match': match,
      'nearMatch': nearMatch,
      'mismatch': mismatch,
      'onlyInOpenLots': onlyLots,
      'onlyInPositions': onlyPositions,
      'manualSplits': matching.manualSplits.length,
      // Hints for splits missing from the history, also of positions sold
      // in full, which the comparison above cannot see.
      'possibleMissingSplits': matching.possibleMissingSplits.length,
      'requests': client.stats.toJson(),
      if (details)
        'detailsFile': _report('positions-check.csv', '${lines.join('\n')}\n'),
    };
  }

  String _report(String name, String content) {
    final dir = reportsDirectory ?? '.';
    final path = '$dir${dir.contains('\\') ? '\\' : '/'}$name';
    writeFile?.call(path, content);
    return path;
  }

  static Map<String, String> _options(List<String> args, Set<String> known) {
    final result = <String, String>{};
    for (var i = 0; i < args.length; i++) {
      final name = args[i];
      if (!known.contains(name)) throw _UsageError('Unknown option "$name".');
      if (i + 1 >= args.length) throw _UsageError('$name needs a value.');
      result[name] = args[++i];
    }
    return result;
  }

  void _emit(Map<String, Object?> data) {
    final text = _pretty
        ? const JsonEncoder.withIndent('  ').convert(data)
        : jsonEncode(data);
    out(asciiJson(text));
  }
}

class _UsageError implements Exception {
  _UsageError(this.message);

  final String message;
}

/// Escapes every non-ASCII character, so the Windows console code page
/// cannot garble the output.
String asciiJson(String json) {
  final b = StringBuffer();
  for (final unit in json.codeUnits) {
    if (unit < 0x80) {
      b.writeCharCode(unit);
    } else {
      b.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
    }
  }
  return b.toString();
}
