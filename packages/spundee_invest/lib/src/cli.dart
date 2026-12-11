/// The `invest` command line (ADR-0020): one JSON line on stdout per call.
/// The command contract is in the package README.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'credentials.dart';
import 'csv_import.dart';
import 'errors.dart';
import 'importer.dart';
import 'invest_store.dart';
import 'models.dart';
import 't212_client.dart';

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
  });

  final CredentialStore credentials;

  /// Opens the store; called once per command that needs it. The caller
  /// closes it.
  final InvestStore Function() openStore;
  final http.Client httpClient;
  final InvestIo io;
  final void Function(String line) out;

  /// Builds the API client; tests pass one with a fake clock and sleep.
  final T212Client Function(http.Client, T212Credentials)? buildClient;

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
        'with the history scopes only): ';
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
