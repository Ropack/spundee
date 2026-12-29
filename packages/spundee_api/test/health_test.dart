import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:spundee_api/spundee_api.dart';
import 'package:test/test.dart';

/// Answers every request with a canned status, like the server's `/health`
/// (empty body), and records the requests.
class _RecordedServer implements HttpClientAdapter {
  _RecordedServer(this.status);

  final int status;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromBytes(Uint8List(0), status);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('health check calls GET /health', () async {
    final server = _RecordedServer(200);
    final api = createSpundeeApi(
      baseUrl: 'http://localhost:5080',
      dio: Dio()..httpClientAdapter = server,
    );

    await api.health.getHealth();

    expect(server.requests, hasLength(1));
    expect(server.requests.single.method, 'GET');
    expect(
      server.requests.single.uri.toString(),
      'http://localhost:5080/health',
    );
    expect(server.requests.single.headers, isNot(contains('Authorization')));
  });

  test('unhealthy server (503) throws', () async {
    final api = createSpundeeApi(
      baseUrl: 'http://localhost:5080',
      dio: Dio()..httpClientAdapter = _RecordedServer(503),
    );

    expect(
      api.health.getHealth(),
      throwsA(
        isA<DioException>().having(
          (e) => e.response?.statusCode,
          'status',
          503,
        ),
      ),
    );
  });

  test('sends the bearer token from the provider on every request', () async {
    final server = _RecordedServer(200);
    var token = 'one';
    final api = createSpundeeApi(
      baseUrl: 'http://localhost:5080',
      tokenProvider: () async => token,
      dio: Dio()..httpClientAdapter = server,
    );

    await api.health.getHealth();
    token = 'two';
    await api.health.getHealth();

    expect(server.requests.map((r) => r.headers['Authorization']), [
      'Bearer one',
      'Bearer two',
    ]);
  });

  test('sends no header when the provider returns null', () async {
    final server = _RecordedServer(200);
    final api = createSpundeeApi(
      baseUrl: 'http://localhost:5080',
      tokenProvider: () async => null,
      dio: Dio()..httpClientAdapter = server,
    );

    await api.health.getHealth();

    expect(server.requests.single.headers, isNot(contains('Authorization')));
  });
}
