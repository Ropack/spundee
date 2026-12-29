# spundee_api

Generated Dart client for the Spundee server (ADR-0021). Pure Dart (`dio`), no Flutter, so the
app and the CLIs can both use it. Models and endpoints are defined once, on the server.

## Use

```dart
final api = createSpundeeApi(
  baseUrl: 'http://localhost:5080',
  tokenProvider: () async => currentAccessToken, // null = send no Authorization header
);
await api.health.getHealth(); // throws DioException on 503
```

The caller owns sign-in and token refresh; the provider is asked before every request.
Pass your own `Dio` (`dio:`) to set timeouts or a test adapter.

## Generator

[`swagger_parser`](https://pub.dev/packages/swagger_parser) with the plain `dio` client and plain
DTOs (`swagger_parser.yaml`). Chosen because it is pure Dart and needs no Java and no
`build_runner`: `retrofit_generator`/`json_serializable` pin an `analyzer` version that cannot
resolve together with Flutter's pinned `test` packages in this workspace, and
`openapi-generator` needs a JVM. Nothing generated is edited by hand.

## Regenerate

The input is `server/openapi/Spundee.Server.json`, which `dotnet build` in `server/` rewrites.

```bash
cd packages/spundee_api
dart run tool/generate.dart           # regenerate lib/src/generated (and format it)
dart run tool/generate.dart --check   # exit 1 when the generated code is stale (CI)
```

After any server API change: `dotnet build` in `server/`, regenerate, commit both.
