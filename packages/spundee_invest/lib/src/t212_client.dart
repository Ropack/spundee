/// Read-only client for the Trading 212 Public API v0 (ADR-0020).
///
/// It has GET requests to the history endpoints and, for the gains
/// report's position check (TREK-104, ADR-0022), to the open positions
/// endpoint only. There is deliberately
/// no code for orders, exports or any other write: the client cannot place,
/// change or cancel anything, whatever scopes the key has.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'credentials.dart';
import 'errors.dart';

/// The live environment. The demo (paper trading) environment is not used:
/// it has no real history.
final liveBaseUri = Uri.parse('https://live.trading212.com');

/// The history endpoints the client reads, with the scope each needs.
enum HistoryEndpoint {
  orders('/api/v0/equity/history/orders', 'history:orders'),
  dividends('/api/v0/equity/history/dividends', 'history:dividends'),
  transactions('/api/v0/equity/history/transactions', 'history:transactions');

  const HistoryEndpoint(this.path, this.scope);

  final String path;
  final String scope;
}

/// The open positions endpoint (read-only) and the scope it needs.
const positionsPath = '/api/v0/equity/positions';
const positionsScope = 'portfolio';

/// One page of a history endpoint.
class HistoryPage {
  HistoryPage(this.items, this.nextPagePath);

  /// Items as decoded JSON objects.
  final List<Map<String, Object?>> items;

  /// The API's `nextPagePath`, `null` on the last page.
  final String? nextPagePath;
}

/// Statistics of the requests made, for the CLI output.
class RequestStats {
  int requests = 0;
  int retries = 0;
  Duration waited = Duration.zero;

  Map<String, Object?> toJson() => {
    'requests': requests,
    'retries': retries,
    'waitedSeconds': waited.inMilliseconds / 1000,
  };
}

class T212Client {
  T212Client(
    this._http,
    this._credentials, {
    Uri? baseUri,
    Future<void> Function(Duration)? sleep,
    DateTime Function()? clock,
    this.maxRetries = 6,
    this.maxWait = const Duration(minutes: 2),
    this.timeout = const Duration(seconds: 60),
  }) : _base = baseUri ?? liveBaseUri,
       _sleep = sleep ?? Future<void>.delayed,
       _clock = clock ?? DateTime.now;

  final http.Client _http;
  final T212Credentials _credentials;
  final Uri _base;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _clock;

  /// Retries of one request after 429, 408, 5xx or a network error.
  final int maxRetries;

  /// Longest single wait for a rate limit reset.
  final Duration maxWait;

  final Duration timeout;

  final stats = RequestStats();

  /// When the current rate limit window allows the next request, if the
  /// last response said the window is used up.
  DateTime? _notBefore;

  /// Reads all pages of [endpoint], newest first, as the API returns them.
  /// The caller may stop early (incremental sync) by cancelling the stream.
  /// A `nextPagePath` that was already read stops the walk with
  /// `unexpected_response`, so a repeating cursor cannot loop forever.
  Stream<HistoryPage> pages(HistoryEndpoint endpoint, {int limit = 50}) async* {
    String? path = '${endpoint.path}?limit=$limit';
    final seen = <String>{};
    while (path != null) {
      if (!seen.add(path)) {
        throw InvestException(
          'unexpected_response',
          'Trading 212 returned the same "nextPagePath" twice for '
              '${endpoint.path}; stopped to avoid an endless loop.',
        );
      }
      final page = await _getPage(_resolve(endpoint, path));
      yield page;
      path = page.nextPagePath;
    }
  }

  /// Reads only the first item of [endpoint], to check the key and scope.
  Future<void> probe(HistoryEndpoint endpoint) async {
    await _getPage(_resolve(endpoint, '${endpoint.path}?limit=1'));
  }

  /// Reads the current open positions (a plain JSON array of position
  /// objects with `instrument.isin` and `quantity`).
  Future<List<Map<String, Object?>>> positions() async {
    final uri = _base.replace(path: positionsPath);
    final response = await _get(uri);
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw InvestException(
        'unexpected_response',
        'Trading 212 returned something that is not JSON for $positionsPath.',
      );
    }
    if (body is! List || body.any((p) => p is! Map)) {
      throw InvestException(
        'unexpected_response',
        'Trading 212 returned no list of positions for $positionsPath.',
      );
    }
    return [for (final p in body) (p as Map).cast<String, Object?>()];
  }

  /// Resolves a page path against the base URL. Only a relative path on the
  /// same endpoint is accepted, so the credentials are never sent to
  /// another host or path, whatever `nextPagePath` contains.
  Uri _resolve(HistoryEndpoint endpoint, String path) {
    final ref = Uri.tryParse(path);
    if (ref == null ||
        ref.hasScheme ||
        ref.hasAuthority ||
        ref.path != endpoint.path) {
      throw InvestException(
        'unexpected_response',
        'Trading 212 returned a next page path outside ${endpoint.path}.',
      );
    }
    return _base.replace(path: ref.path, query: ref.query);
  }

  Future<HistoryPage> _getPage(Uri uri) async {
    final response = await _get(uri);
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw InvestException(
        'unexpected_response',
        'Trading 212 returned something that is not JSON for ${uri.path}.',
      );
    }
    if (body is! Map || body['items'] is! List) {
      throw InvestException(
        'unexpected_response',
        'Trading 212 returned no "items" list for ${uri.path}.',
      );
    }
    final items = <Map<String, Object?>>[];
    for (final item in body['items'] as List) {
      if (item is! Map) {
        throw InvestException(
          'unexpected_response',
          'Trading 212 returned an item that is not an object for '
              '${uri.path}.',
        );
      }
      items.add(item.cast<String, Object?>());
    }
    final next = body['nextPagePath'];
    if (next != null && next is! String) {
      throw InvestException(
        'unexpected_response',
        'Trading 212 returned a "nextPagePath" that is not text.',
      );
    }
    return HistoryPage(items, next as String?);
  }

  Future<http.Response> _get(Uri uri) async {
    var attempt = 0;
    while (true) {
      await _waitForWindow();
      http.Response response;
      try {
        stats.requests++;
        response = await _http.get(uri, headers: _headers()).timeout(timeout);
      } on Object catch (e) {
        if (e is! http.ClientException && e is! TimeoutException) rethrow;
        if (attempt >= maxRetries) {
          throw InvestException(
            'network_error',
            'Could not reach Trading 212 (${uri.path}) after '
                '${attempt + 1} attempts.',
          );
        }
        stats.retries++;
        await _backoff(attempt++);
        continue;
      }
      _readRateLimit(response);
      final status = response.statusCode;
      if (status == 200) return response;
      if (status == 401) {
        throw InvestException(
          'unauthorized',
          'Trading 212 rejected the stored API key (401). The owner checks '
              'the key in the Trading 212 app and runs `invest key set` again.',
        );
      }
      if (status == 403) {
        throw InvestException(
          'scope_missing',
          'The API key may not read ${uri.path} (403: ${_shortBody(response)}). '
              'The owner creates a key with the needed scope.',
        );
      }
      final retryable = status == 429 || status == 408 || status >= 500;
      if (!retryable || attempt >= maxRetries) {
        throw InvestException(
          status == 429 ? 'rate_limited' : 'http_error',
          'Trading 212 answered $status for ${uri.path}'
          '${retryable ? ' after ${attempt + 1} attempts' : ''}: '
          '${_shortBody(response)}',
        );
      }
      stats.retries++;
      if (status == 429 && _notBefore != null) {
        attempt++;
        continue; // _waitForWindow waits for the reset.
      }
      await _backoff(attempt++);
    }
  }

  Map<String, String> _headers() {
    final token = base64.encode(
      utf8.encode('${_credentials.key}:${_credentials.secret}'),
    );
    return {'Authorization': 'Basic $token', 'Accept': 'application/json'};
  }

  /// Reads `x-ratelimit-remaining` and `x-ratelimit-reset` (Unix seconds).
  /// When nothing is left in the window, the next request waits for the
  /// reset. A 429 without the headers falls back to [_backoff].
  void _readRateLimit(http.Response response) {
    final remaining = int.tryParse(
      response.headers['x-ratelimit-remaining'] ?? '',
    );
    final reset = int.tryParse(response.headers['x-ratelimit-reset'] ?? '');
    final exhausted =
        response.statusCode == 429 || (remaining != null && remaining <= 0);
    if (exhausted && reset != null) {
      _notBefore = DateTime.fromMillisecondsSinceEpoch(
        reset * 1000,
        isUtc: true,
      ).add(const Duration(milliseconds: 500));
    } else {
      _notBefore = null;
    }
  }

  Future<void> _waitForWindow() async {
    final notBefore = _notBefore;
    if (notBefore == null) return;
    _notBefore = null;
    var wait = notBefore.difference(_clock().toUtc());
    if (wait <= Duration.zero) return;
    if (wait > maxWait) wait = maxWait;
    await _pause(wait);
  }

  Future<void> _backoff(int attempt) =>
      _pause(Duration(seconds: min(60, 2 << attempt)));

  Future<void> _pause(Duration wait) async {
    stats.waited += wait;
    await _sleep(wait);
  }

  /// A short, single-line excerpt of an error body. Error bodies name a
  /// missing scope or a limit; they never contain the credentials.
  static String _shortBody(http.Response response) {
    final text = utf8
        .decode(response.bodyBytes, allowMalformed: true)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (text.isEmpty) return 'no details';
    return text.length > 160 ? '${text.substring(0, 160)}...' : text;
  }
}
