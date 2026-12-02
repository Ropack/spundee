import 'dart:io';

/// Where the entry record store lives on disk (ADR-0011):
///
/// - database: `<home>\records\entries.db`
/// - attachments: `<home>\records\attachments\<first 2 hex>\<sha256>.<ext>`
///
/// `<home>` is `SPUNDEE_LEDGER_HOME` when set, otherwise `%APPDATA%\spundee`
/// (or `~/.config/spundee` without `APPDATA`), the same home as the ledger
/// CLI's stored login and batch journal.
class RecordsLocation {
  RecordsLocation(this.home);

  factory RecordsLocation.fromEnvironment([Map<String, String>? environment]) =>
      RecordsLocation(defaultHome(environment ?? Platform.environment));

  /// Same rule as `FileTokenStore.defaultHome` in `spundee_ledger`.
  static String defaultHome(Map<String, String> env) {
    final override = env['SPUNDEE_LEDGER_HOME'];
    if (override != null && override.isNotEmpty) return override;
    final appData = env['APPDATA'];
    if (appData != null && appData.isNotEmpty) return '$appData${_sep}spundee';
    final home = env['HOME'] ?? '.';
    return '$home$_sep.config${_sep}spundee';
  }

  static String get _sep => Platform.pathSeparator;

  final String home;

  String get directory => '$home${_sep}records';

  String get databasePath => '$directory${_sep}entries.db';

  String get attachmentsDirectory => '$directory${_sep}attachments';

  /// Path of the stored file with this content hash, for example
  /// `...\attachments\ab\ab12...ef.jpg`. [extension] is without the dot.
  String attachmentPath(String sha256, String extension) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw ArgumentError.value(sha256, 'sha256', 'not a lowercase hex hash');
    }
    if (!RegExp(r'^[a-z0-9]{1,8}$').hasMatch(extension)) {
      throw ArgumentError.value(
        extension,
        'extension',
        'not a plain extension',
      );
    }
    return '$attachmentsDirectory$_sep${sha256.substring(0, 2)}$_sep'
        '$sha256.$extension';
  }
}
