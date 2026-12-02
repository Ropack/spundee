/// HTTP access to Spendee: Firebase Auth, the Spendee login endpoint and the
/// Firestore REST API. See docs/research/spendee-api.md and ADR-0005.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../ledger.dart';
import '../token_store.dart';

/// Public Firebase web API key of the `spendee-app` project (served by
/// `https://app.spendee.com/firebase-config`; not a secret).
const spendeeFirebaseApiKey = 'AIzaSyCCJPDxVNVFEARQ-LxH7q2aZtdQJGGFO84';

/// Firestore database of the `spendee-app` project.
const spendeeDatabase = 'projects/spendee-app/databases/(default)';

/// Resource prefix of all documents.
const spendeeDocuments = '$spendeeDatabase/documents';

const _firestoreBase = 'https://firestore.googleapis.com/v1';

/// Time limit for one HTTP request.
const requestTimeout = Duration(seconds: 30);

/// Runs one HTTP request with [requestTimeout] and turns transport failures
/// into [LedgerException]s: `network_error`, or `write_unknown` for a write
/// whose outcome is unknown (the request may have reached the server).
Future<http.Response> send(
  Future<http.Response> Function() request, {
  bool write = false,
}) async {
  final http.Response response;
  try {
    response = await request().timeout(requestTimeout);
  } on Object catch (e) {
    if (e is! http.ClientException && e is! TimeoutException) rethrow;
    if (write) throw writeUnknown('$e');
    throw LedgerException('network_error', 'Could not reach Spendee: $e');
  }
  if (write && response.statusCode >= 500) {
    throw writeUnknown('HTTP ${response.statusCode}');
  }
  return response;
}

/// The error for a write that may or may not have been applied.
LedgerException writeUnknown(String cause) => LedgerException(
  'write_unknown',
  'The write may or may not have been applied ($cause). Check the current '
      'state before retrying.',
);

/// An authenticated session: a short-lived ID token plus the Spendee user id
/// (the `user_uuid` claim) used in Firestore paths.
class SpendeeSession {
  const SpendeeSession({
    required this.idToken,
    required this.userUuid,
    this.email,
    this.signInProvider,
  });

  final String idToken;
  final String userUuid;
  final String? email;

  /// The Firebase `sign_in_provider` claim: `password` or `google.com`.
  final String? signInProvider;
}

/// Sign-in and token refresh.
///
/// [signIn] is run once by the owner (`ledger login`); it stores only the
/// refresh token. [session] turns the stored refresh token into an ID token
/// on every CLI run.
class SpendeeAuth {
  SpendeeAuth(this._http, this._store);

  final http.Client _http;
  final TokenStore _store;

  /// Signs in with email and password, logs in to the Spendee backend (which
  /// sets the `user_uuid` claim) and stores the refresh token.
  Future<SpendeeSession> signIn(String email, String password) async {
    final auth = await _postJson(
      Uri.parse(
        'https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword'
        '?key=$spendeeFirebaseApiKey',
      ),
      {'email': email, 'password': password, 'returnSecureToken': true},
      errorCode: 'login_failed',
    );
    final idToken = auth['idToken'] as String;
    var refreshToken = auth['refreshToken'] as String;
    await _spendeeLogin(idToken);
    final refreshed = await _refresh(refreshToken);
    refreshToken = refreshed.refreshToken;
    final session = _sessionFrom(refreshed.idToken);
    await _store.write(refreshToken);
    return session;
  }

  /// Signs in with a Firebase refresh token handed over by the owner from a
  /// Spendee web session (Google accounts, ADR-0010), checks it, completes
  /// the Spendee backend login if needed and stores it.
  Future<SpendeeSession> signInWithRefreshToken(String refreshToken) async {
    final token = refreshToken.trim();
    if (token.isEmpty || RegExp(r'\s').hasMatch(token)) {
      throw LedgerException(
        'invalid_refresh_token',
        'The pasted value is not a refresh token (empty or contains spaces).',
      );
    }
    if (token.startsWith('eyJ') && token.split('.').length == 3) {
      throw LedgerException(
        'invalid_refresh_token',
        'The pasted value is an ID token (accessToken), not the refresh '
            'token. Copy stsTokenManager.refreshToken instead.',
      );
    }
    final ({String idToken, String refreshToken}) refreshed;
    try {
      refreshed = await _refresh(token);
    } on LedgerException catch (e) {
      if (e.code != 'login_expired') rethrow;
      // The length (never the token) helps to spot a truncated paste.
      throw LedgerException(
        'login_failed',
        'Firebase refused the pasted refresh token (expired, revoked or '
            'copied incompletely).',
        details: {...?(e.details as Map?), 'pastedLength': token.length},
      );
    }
    var current = refreshed;
    if (_claims(current.idToken)['user_uuid'] is! String) {
      await _spendeeLogin(current.idToken);
      current = await _refresh(current.refreshToken);
    }
    final session = _sessionFrom(current.idToken);
    await _store.write(current.refreshToken);
    return session;
  }

  /// Whether a login is stored.
  Future<bool> hasStoredLogin() async {
    try {
      return await _store.read() != null;
    } on LedgerException {
      return true; // Present but unreadable; a new login replaces it.
    }
  }

  /// A fresh session from the stored refresh token.
  Future<SpendeeSession> session() async {
    final stored = await _store.read();
    if (stored == null) {
      throw LedgerException(
        'not_logged_in',
        'No Spendee login stored. The owner runs `ledger login` in a terminal.',
      );
    }
    var refreshed = await _refresh(stored);
    if (_claims(refreshed.idToken)['user_uuid'] is! String) {
      // The claim is set by the Spendee backend login; repeat it once.
      await _spendeeLogin(refreshed.idToken);
      refreshed = await _refresh(refreshed.refreshToken);
    }
    if (refreshed.refreshToken != stored) {
      await _store.write(refreshed.refreshToken);
    }
    return _sessionFrom(refreshed.idToken);
  }

  /// Forgets the stored refresh token.
  Future<void> logout() => _store.delete();

  Future<void> _spendeeLogin(String idToken) async {
    final response = await send(
      () => _http.post(
        Uri.parse('https://api.spendee.com/v3/auth/login'),
        headers: {
          'Authorization': 'Bearer $idToken',
          'Spendee-Platform': 'web',
          'Spendee-Version': 'master',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'global_currency': 'CZK',
          'default_wallet_name': 'Wallet',
          'timezone': 'Europe/Prague',
          'platform': 'web',
          'version': 'master',
          'locale': 'en_US',
        }),
      ),
    );
    _check(response, 'spendee_login_failed');
  }

  Future<({String idToken, String refreshToken})> _refresh(
    String refreshToken,
  ) async {
    final response = await send(
      () => _http.post(
        Uri.parse(
          'https://securetoken.googleapis.com/v1/token?key=$spendeeFirebaseApiKey',
        ),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: {'grant_type': 'refresh_token', 'refresh_token': refreshToken},
      ),
    );
    if (response.statusCode == 400) {
      throw LedgerException(
        'login_expired',
        'The stored Spendee login is no longer valid. The owner runs '
            '`ledger login` again.',
        details: {'firebaseError': _errorMessage(response.body)},
      );
    }
    final data = _check(response, 'token_refresh_failed');
    return (
      idToken: data['id_token'] as String,
      refreshToken: data['refresh_token'] as String,
    );
  }

  SpendeeSession _sessionFrom(String idToken) {
    final claims = _claims(idToken);
    final uuid = claims['user_uuid'];
    if (uuid is! String) {
      throw LedgerException(
        'unexpected_response',
        'The ID token has no user_uuid claim after the Spendee login.',
      );
    }
    final firebase = claims['firebase'];
    return SpendeeSession(
      idToken: idToken,
      userUuid: uuid,
      email: claims['email'] as String?,
      signInProvider: firebase is Map
          ? firebase['sign_in_provider'] as String?
          : null,
    );
  }

  Future<Map<String, Object?>> _postJson(
    Uri uri,
    Map<String, Object?> body, {
    required String errorCode,
  }) async {
    final response = await send(
      () => _http.post(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      ),
    );
    return _check(response, errorCode);
  }
}

/// Decodes the payload of a JWT without verifying it (the token comes
/// straight from Google over HTTPS; only the claims are needed).
Map<String, Object?> _claims(String jwt) {
  final parts = jwt.split('.');
  if (parts.length != 3) {
    throw LedgerException('unexpected_response', 'ID token is not a JWT.');
  }
  final payload = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
  return (jsonDecode(payload) as Map).cast<String, Object?>();
}

/// Minimal Firestore REST client for one signed-in user.
class FirestoreClient {
  FirestoreClient(this._http, this.session);

  final http.Client _http;
  final SpendeeSession session;

  Map<String, String> get _headers => {
    'Authorization': 'Bearer ${session.idToken}',
    'Content-Type': 'application/json',
  };

  /// Reads one document, `null` if it does not exist.
  Future<Map<String, Object?>?> get(String path) async {
    final response = await send(
      () => _http.get(
        Uri.parse('$_firestoreBase/$spendeeDocuments/$path'),
        headers: _headers,
      ),
    );
    if (response.statusCode == 404) return null;
    return _check(response, 'read_failed');
  }

  /// Reads all documents of a collection, following page tokens.
  Future<List<Map<String, Object?>>> list(String collectionPath) async {
    final documents = <Map<String, Object?>>[];
    String? pageToken;
    do {
      final uri = Uri.parse(
        '$_firestoreBase/$spendeeDocuments/$collectionPath',
      ).replace(queryParameters: {'pageSize': '300', 'pageToken': ?pageToken});
      final data = _check(
        await send(() => _http.get(uri, headers: _headers)),
        'read_failed',
      );
      documents.addAll(_documents(data['documents']));
      pageToken = data['nextPageToken'] as String?;
    } while (pageToken != null && pageToken.isNotEmpty);
    return documents;
  }

  /// Runs a structured query under [parentPath] (a document path, or empty
  /// for the database root).
  Future<List<Map<String, Object?>>> runQuery(
    String parentPath,
    Map<String, Object?> structuredQuery,
  ) async {
    final parent = parentPath.isEmpty
        ? spendeeDocuments
        : '$spendeeDocuments/$parentPath';
    final response = await send(
      () => _http.post(
        Uri.parse('$_firestoreBase/$parent:runQuery'),
        headers: _headers,
        body: jsonEncode({'structuredQuery': structuredQuery}),
      ),
    );
    _check(response, 'query_failed', decode: false);
    final rows = jsonDecode(response.body) as List<Object?>;
    return _documents([
      for (final row in rows)
        if (row is Map) ?row['document'],
    ]);
  }

  /// Reads several documents (paths relative to the documents root) in one
  /// request. Missing documents are left out.
  Future<List<Map<String, Object?>>> batchGet(List<String> paths) async {
    final response = await send(
      () => _http.post(
        Uri.parse('$_firestoreBase/$spendeeDatabase/documents:batchGet'),
        headers: _headers,
        body: jsonEncode({
          'documents': [for (final p in paths) '$spendeeDocuments/$p'],
        }),
      ),
    );
    _check(response, 'read_failed', decode: false);
    final rows = jsonDecode(response.body) as List<Object?>;
    return _documents([
      for (final row in rows)
        if (row is Map) ?row['found'],
    ]);
  }

  /// Applies [writes] atomically. A transport failure or a server error
  /// (5xx) leaves the outcome unknown: `write_unknown`. A 4xx answer means
  /// nothing was written.
  Future<void> commit(List<Map<String, Object?>> writes) async {
    final response = await send(
      () => _http.post(
        Uri.parse('$_firestoreBase/$spendeeDatabase/documents:commit'),
        headers: _headers,
        body: jsonEncode({'writes': writes}),
      ),
      write: true,
    );
    _check(response, 'write_failed');
  }

  static List<Map<String, Object?>> _documents(Object? list) => [
    for (final d in (list as List<Object?>?) ?? const <Object?>[])
      (d! as Map).cast<String, Object?>(),
  ];
}

Map<String, Object?> _check(
  http.Response response,
  String errorCode, {
  bool decode = true,
}) {
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw LedgerException(
      errorCode,
      'Spendee request failed with HTTP ${response.statusCode}: '
      '${_errorMessage(response.body)}',
      details: {'status': response.statusCode},
    );
  }
  if (!decode) return const {};
  final data = jsonDecode(response.body);
  if (data is Map) return data.cast<String, Object?>();
  throw LedgerException('unexpected_response', 'Expected a JSON object.');
}

String _errorMessage(String body) {
  try {
    final data = jsonDecode(body);
    if (data is Map && data['error'] is Map) {
      final error = data['error'] as Map;
      return '${error['message'] ?? error['status'] ?? body}';
    }
    if (data is List && data.isNotEmpty) {
      return _errorMessage(jsonEncode(data.first));
    }
  } on FormatException {
    // Not JSON; fall through.
  }
  return body.length > 300 ? '${body.substring(0, 300)}...' : body;
}
