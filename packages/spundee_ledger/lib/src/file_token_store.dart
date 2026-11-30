import 'dart:convert';
import 'dart:io';

import 'ledger.dart';
import 'token_store.dart';

/// Keeps the refresh token in a JSON file outside the repository, by default
/// `%APPDATA%\spundee\spendee-auth.json` (Windows) or
/// `~/.config/spundee/spendee-auth.json`. The directory can be overridden
/// with the `SPUNDEE_LEDGER_HOME` environment variable.
class FileTokenStore implements TokenStore {
  FileTokenStore(this.file);

  factory FileTokenStore.defaultLocation([Map<String, String>? environment]) {
    final env = environment ?? Platform.environment;
    return FileTokenStore(
      File('${defaultHome(env)}${Platform.pathSeparator}spendee-auth.json'),
    );
  }

  /// The directory for local ledger state.
  static String defaultHome(Map<String, String> env) {
    final override = env['SPUNDEE_LEDGER_HOME'];
    if (override != null && override.isNotEmpty) return override;
    final sep = Platform.pathSeparator;
    final appData = env['APPDATA'];
    if (appData != null && appData.isNotEmpty) return '$appData${sep}spundee';
    final home = env['HOME'] ?? '.';
    return '$home$sep.config${sep}spundee';
  }

  final File file;

  @override
  String get location => file.path;

  @override
  Future<String?> read() async {
    if (!file.existsSync()) return null;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is Map && data['refreshToken'] is String) {
        return data['refreshToken'] as String;
      }
    } on FormatException {
      // Reported below.
    } on FileSystemException {
      // Reported below.
    }
    throw LedgerException(
      'token_store_corrupt',
      'The stored login ${file.path} cannot be read. The owner runs '
          '`ledger login` again.',
    );
  }

  @override
  Future<void> write(String refreshToken) async {
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode({'refreshToken': refreshToken}));
    } on FileSystemException catch (e) {
      throw LedgerException(
        'token_store_write_failed',
        'Could not store the login in ${file.path}: ${e.message}',
      );
    }
  }

  @override
  Future<void> delete() async {
    if (file.existsSync()) await file.delete();
  }
}
