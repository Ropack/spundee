import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Reads a recorded response from `test/fixtures`.
String fixture(String name) => File('test/fixtures/$name').readAsStringSync();

/// Follows [path] (map keys) into decoded JSON.
Object? at(Object? json, List<String> path) {
  var current = json;
  for (final key in path) {
    current = (current! as Map)[key];
  }
  return current;
}

/// A fake JWT with the given claims (signature not checked by the client).
String fakeJwt(Map<String, Object?> claims) {
  String part(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'RS256'})}.${part(claims)}.signature';
}

/// A fake Spendee backend (Firebase Auth, Spendee login, Firestore REST)
/// serving recorded fixtures and recording every request.
class FakeSpendee {
  FakeSpendee({this.claimAfterLogin = true});

  /// Whether the refreshed token carries `user_uuid` only after the Spendee
  /// login was called.
  final bool claimAfterLogin;

  final requests = <http.Request>[];
  bool spendeeLoginCalled = false;
  int refreshCount = 0;

  /// Transaction ids (in wallet-cash) that `:batchGet` reports as found.
  final existing = <String>{};

  /// Field overrides per transaction id for `:batchGet` answers.
  final overrides = <String, Map<String, Object?>>{};

  /// Whole documents `:batchGet` reports as found, by full document name
  /// (for example the transfer legs of `run_query_transfer.json`).
  final documents = <String, Map<String, Object?>>{};

  /// Registers the documents of a recorded `:runQuery` answer in
  /// [documents].
  void addDocuments(String runQueryFixture) {
    for (final r in jsonDecode(fixture(runQueryFixture)) as List) {
      final doc = ((r as Map)['document'] as Map).cast<String, Object?>();
      documents[doc['name']! as String] = doc;
    }
  }

  /// Transaction ids (in wallet-cash) that have one label link
  /// (`test/fixtures/transaction_labels.json`).
  final labelled = <String>{};

  /// HTTP status of `:commit` answers.
  int commitStatus = 200;

  /// When true, every request fails with a transport error.
  bool offline = false;

  /// When true, the commit fails with a transport error after it was sent.
  bool dropCommit = false;

  /// When true, `currencies/CZK` does not exist.
  bool currencyMissing = false;

  /// Response for `:runQuery` calls, keyed by a substring of the body.
  final queryResponses = <String, String>{};

  late final client = MockClient(_handle);

  List<Map<String, Object?>> get commits => [
    for (final r in requests)
      if (r.url.path.endsWith(':commit'))
        (jsonDecode(r.body) as Map).cast<String, Object?>(),
  ];

  List<http.Request> get queries => [
    for (final r in requests)
      if (r.url.path.endsWith(':runQuery')) r,
  ];

  Future<http.Response> _handle(http.Request request) async {
    requests.add(request);
    if (offline) throw http.ClientException('Connection refused', request.url);
    final url = request.url;
    final path = Uri.decodeComponent(url.path);
    http.Response json(String body, [int status = 200]) => http.Response(
      body,
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

    if (url.host == 'identitytoolkit.googleapis.com') {
      final body = jsonDecode(request.body) as Map;
      if (body['password'] != 'secret') {
        return json('{"error":{"code":400,"message":"INVALID_PASSWORD"}}', 400);
      }
      return json(
        jsonEncode({
          'idToken': fakeJwt({'email': body['email']}),
          'refreshToken': 'refresh-1',
          'localId': 'firebase-uid',
        }),
      );
    }
    if (url.host == 'api.spendee.com') {
      spendeeLoginCalled = true;
      return json('{"is_newly_registered":false,"user_uuid":"user-1"}');
    }
    if (url.host == 'securetoken.googleapis.com') {
      refreshCount++;
      final token = request.bodyFields['refresh_token'];
      if (token == 'revoked') {
        return json('{"error":{"message":"TOKEN_EXPIRED"}}', 400);
      }
      // Tokens starting with `google` belong to a Google account whose web
      // session already ran the Spendee login.
      final google = token!.startsWith('google');
      final withClaim = google || spendeeLoginCalled || !claimAfterLogin;
      return json(
        jsonEncode({
          'id_token': fakeJwt({
            'email': google ? 'google@example.com' : 'test@example.com',
            if (withClaim) 'user_uuid': google ? 'user-g' : 'user-1',
            'firebase': {
              'sign_in_provider': google ? 'google.com' : 'password',
            },
          }),
          'refresh_token': '${google ? 'google-' : ''}refresh-$refreshCount',
        }),
      );
    }
    if (url.host == 'firestore.googleapis.com') {
      if (path.endsWith('/users/user-1/wallets')) {
        return json(fixture('wallets.json'));
      }
      if (path.endsWith('/users/user-1/categories')) {
        return json(fixture('categories.json'));
      }
      if (path.endsWith('/users/user-1/labels')) {
        return json(fixture('labels.json'));
      }
      if (path.endsWith('/transactionLabels')) {
        final tx = path.split('/').reversed.elementAt(1);
        if (!labelled.contains(tx)) return json('{}');
        return json(fixture('transaction_labels.json').replaceAll('TX', tx));
      }
      if (path.endsWith('/currencies/CZK')) {
        if (currencyMissing) return json('{"error":{"code":404}}', 404);
        return json(fixture('currency_czk.json'));
      }
      if (path.endsWith(':runQuery')) {
        for (final e in queryResponses.entries) {
          if ('${request.url.path} ${request.body}'.contains(e.key)) {
            return json(e.value);
          }
        }
        return json(fixture('run_query_empty.json'));
      }
      if (path.endsWith(':commit')) {
        if (dropCommit) {
          throw http.ClientException('Connection reset', request.url);
        }
        if (commitStatus != 200) {
          return json('{"error":{"message":"commit refused"}}', commitStatus);
        }
        return json(fixture('commit_ok.json'));
      }
      if (path.endsWith(':batchGet')) {
        final names = (jsonDecode(request.body) as Map)['documents'] as List;
        final template =
            ((jsonDecode(fixture('run_query_transactions.json')) as List).first
                    as Map)['document']
                as Map;
        return json(
          jsonEncode([
            for (final name in names.cast<String>())
              if (documents[name] case final doc?)
                {'found': doc}
              else if (existing.contains(name.split('/').last))
                {
                  'found': {
                    ...template,
                    'name': name,
                    'fields': {
                      ...(template['fields'] as Map),
                      ...?overrides[name.split('/').last],
                    },
                  },
                }
              else
                {'missing': name},
          ]),
        );
      }
    }
    return json('{"error":{"message":"not found: $url"}}', 404);
  }
}
