/// Stores the backend refresh token. Nothing else is persisted: no password,
/// no ID token.
abstract interface class TokenStore {
  Future<String?> read();
  Future<void> write(String refreshToken);
  Future<void> delete();

  /// Where the token is kept, for messages.
  String get location;
}

/// In-memory store for tests.
class MemoryTokenStore implements TokenStore {
  MemoryTokenStore([this.token]);

  String? token;

  @override
  String get location => 'memory';

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String refreshToken) async => token = refreshToken;

  @override
  Future<void> delete() async => token = null;
}
