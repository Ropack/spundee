/// The Trading 212 API key and secret, and where they are kept.
library;

/// The API key and secret. [toString] never shows them, so an accidental
/// interpolation into a message or log cannot leak them.
class T212Credentials {
  T212Credentials(this.key, this.secret) {
    if (key.isEmpty || secret.isEmpty) {
      throw ArgumentError('The API key and secret must not be empty.');
    }
  }

  final String key;
  final String secret;

  @override
  String toString() => 'T212Credentials(<redacted>)';
}

/// Keeps the credentials outside the repository. The Windows implementation
/// is `DpapiCredentialStore` (ADR-0020); tests use [MemoryCredentialStore].
abstract interface class CredentialStore {
  /// The stored credentials, or `null` when none are stored.
  Future<T212Credentials?> read();

  Future<void> write(T212Credentials credentials);

  /// Forgets the stored credentials. No error when none are stored.
  Future<void> delete();

  /// Whether credentials are stored, without decrypting them.
  Future<bool> exists();

  /// Where they are stored, for messages. Never the credentials themselves.
  String get location;
}

/// In-memory store for tests.
class MemoryCredentialStore implements CredentialStore {
  MemoryCredentialStore([this._value]);

  T212Credentials? _value;

  @override
  Future<T212Credentials?> read() async => _value;

  @override
  Future<void> write(T212Credentials credentials) async => _value = credentials;

  @override
  Future<void> delete() async => _value = null;

  @override
  Future<bool> exists() async => _value != null;

  @override
  String get location => 'memory';
}
