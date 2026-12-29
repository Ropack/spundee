import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:spundee_api/spundee_api.dart';
import 'package:test/test.dart';

/// Answers like the server's `GET /api/me` and records the requests.
class _MeServer implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final body = jsonEncode({
      'id': '0b6f3c2e-9a51-4d1e-8f0a-3c2d1e0f9a8b',
      'name': 'Test Owner',
      'email': null,
    });
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('current user calls GET /api/me with the bearer token', () async {
    final server = _MeServer();
    final api = createSpundeeApi(
      baseUrl: 'https://localhost',
      tokenProvider: () async => 'access-token',
      dio: Dio()..httpClientAdapter = server,
    );

    final user = await api.account.getCurrentUser();

    expect(user.id, '0b6f3c2e-9a51-4d1e-8f0a-3c2d1e0f9a8b');
    expect(user.name, 'Test Owner');
    expect(user.email, isNull);
    expect(server.requests.single.uri.toString(), 'https://localhost/api/me');
    expect(
      server.requests.single.headers['Authorization'],
      'Bearer access-token',
    );
  });
}
