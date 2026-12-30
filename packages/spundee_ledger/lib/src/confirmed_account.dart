import 'ledger.dart';

/// The account the owner confirmed for writing (ADR-0026).
class ConfirmedAccount {
  const ConfirmedAccount({
    required this.userId,
    required this.email,
    required this.mode,
    required this.confirmedAt,
  });

  final String userId;
  final String? email;

  /// The account mode the owner confirmed, `test` or `real` (ADR-0012).
  final String mode;
  final DateTime confirmedAt;

  /// Whether this confirmation covers [account]: the same user id and the
  /// same email (ignoring letter case).
  bool covers(LedgerAccount account) =>
      userId == account.userId &&
      email?.toLowerCase() == account.email?.toLowerCase();

  Map<String, Object?> toJson() => {
    'userId': userId,
    'email': email,
    'mode': mode,
    'confirmedAt': confirmedAt.toUtc().toIso8601String(),
  };
}

/// Keeps the one confirmed account. Confirming another account replaces it.
abstract interface class ConfirmedAccountStore {
  /// The confirmed account, or `null` when there is none or it cannot be
  /// read: an unreadable confirmation never allows a write.
  Future<ConfirmedAccount?> read();
  Future<void> write(ConfirmedAccount account);
}

/// In-memory store for tests.
class MemoryConfirmedAccountStore implements ConfirmedAccountStore {
  MemoryConfirmedAccountStore([this.account]);

  ConfirmedAccount? account;

  @override
  Future<ConfirmedAccount?> read() async => account;

  @override
  Future<void> write(ConfirmedAccount account) async => this.account = account;
}
