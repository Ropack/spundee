import 'dart:convert';
import 'dart:io';

import 'confirmed_account.dart';
import 'ledger.dart';

/// Keeps the confirmed account in a JSON file outside the repository, next
/// to the stored login (`confirmed-account.json`).
class FileConfirmedAccountStore implements ConfirmedAccountStore {
  FileConfirmedAccountStore(this.file);

  final File file;

  @override
  Future<ConfirmedAccount?> read() async {
    if (!file.existsSync()) return null;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data case {
        'userId': final String userId,
        'email': final String? email,
        'mode': final String mode,
        'confirmedAt': final String confirmedAt,
      }) {
        return ConfirmedAccount(
          userId: userId,
          email: email,
          mode: mode,
          confirmedAt: DateTime.parse(confirmedAt),
        );
      }
    } on FormatException {
      // Counts as not confirmed.
    } on FileSystemException {
      // Counts as not confirmed.
    }
    return null;
  }

  @override
  Future<void> write(ConfirmedAccount account) async {
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(account.toJson()));
    } on FileSystemException catch (e) {
      throw LedgerException(
        'confirmation_write_failed',
        'Could not store the confirmed account in ${file.path}: ${e.message}',
      );
    }
  }
}
