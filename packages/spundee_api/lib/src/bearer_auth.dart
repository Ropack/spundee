import 'package:dio/dio.dart';

import 'generated/spundee_api.dart';

/// Returns the current access token, or null when the user is signed out.
///
/// The caller owns the token (sign-in and refresh are not part of this
/// package). It is asked before every request, so a refreshed token is used
/// right away.
typedef AccessTokenProvider = Future<String?> Function();

/// Adds `Authorization: Bearer <token>` to every request when
/// [tokenProvider] returns a token.
class BearerAuthInterceptor extends Interceptor {
  BearerAuthInterceptor(this.tokenProvider);

  final AccessTokenProvider tokenProvider;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    try {
      final token = await tokenProvider();
      if (token != null && token.isNotEmpty) {
        options.headers['Authorization'] = 'Bearer $token';
      }
    } on Object catch (error, stackTrace) {
      handler.reject(
        DioException(
          requestOptions: options,
          error: error,
          stackTrace: stackTrace,
        ),
        true,
      );
      return;
    }
    handler.next(options);
  }
}

/// Builds a [SpundeeApi] for the server at [baseUrl].
///
/// Pass [tokenProvider] to send a bearer token. Pass [dio] to control the
/// transport (timeouts, test adapter); it is used as is, with only the bearer
/// interceptor added.
SpundeeApi createSpundeeApi({
  required String baseUrl,
  AccessTokenProvider? tokenProvider,
  Dio? dio,
}) {
  final transport = dio ?? Dio();
  transport.options.baseUrl = baseUrl;
  if (tokenProvider != null) {
    transport.interceptors.add(BearerAuthInterceptor(tokenProvider));
  }
  return SpundeeApi(transport);
}
