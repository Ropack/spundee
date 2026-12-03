/// Backend-neutral ledger interface used by the `ledger` CLI.
///
/// The Spendee implementation lives in `spendee/spendee_ledger.dart`. A
/// Spundee implementation can be added later (TREK-72) without changing the
/// CLI or its command contract.
library;

/// An error the CLI reports as `{"ok": false, "error": {...}}`.
class LedgerException implements Exception {
  LedgerException(this.code, this.message, {this.details});

  /// Stable, machine-readable error code, for example `not_logged_in`.
  final String code;

  /// Human-readable explanation.
  final String message;

  /// Optional extra data (for example the HTTP status or the invalid input).
  final Object? details;

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    if (details != null) 'details': details,
  };

  @override
  String toString() => 'LedgerException($code): $message';
}

/// The signed-in account.
class LedgerAccount {
  const LedgerAccount({required this.userId, this.email, this.signInProvider});

  final String userId;
  final String? email;

  /// How the account signs in, for example `password` or `google.com`.
  final String? signInProvider;

  Map<String, Object?> toJson() => {
    'userId': userId,
    'email': email,
    if (signInProvider != null) 'signInProvider': signInProvider,
  };
}

/// A place money lives (cash, bank account, card).
class LedgerWallet {
  const LedgerWallet({
    required this.id,
    required this.name,
    required this.currency,
    required this.type,
    required this.status,
  });

  final String id;
  final String name;

  /// ISO currency code, for example `CZK`.
  final String currency;

  /// `cash` for manual wallets, `bank` for connected bank wallets.
  final String type;

  /// `active` for wallets in use.
  final String status;

  /// Whether transactions can be added to or deleted from this wallet.
  /// Connected bank wallets are read only, like in the Spendee web app.
  bool get writable => type != 'bank' && status == 'active';

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'currency': currency,
    'type': type,
    'status': status,
    'writable': writable,
  };
}

/// An income or expense category.
class LedgerCategory {
  const LedgerCategory({
    required this.id,
    required this.name,
    required this.type,
    required this.state,
    this.color,
    this.image,
  });

  final String id;
  final String name;

  /// `expense` or `income`.
  final String type;

  /// `active` for categories in use.
  final String state;
  final String? color;
  final int? image;

  bool get isExpense => type == 'expense';
  bool get isActive => state == 'active';

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'type': type,
    'state': state,
    if (color != null) 'color': color,
    if (image != null) 'image': image,
  };
}

/// Identifies one transaction.
class TransactionRef {
  const TransactionRef({required this.walletId, required this.id});

  final String walletId;
  final String id;

  Map<String, Object?> toJson() => {'wallet': walletId, 'id': id};
}

/// A stored transaction.
class LedgerTransaction {
  const LedgerTransaction({
    required this.id,
    required this.walletId,
    required this.type,
    required this.amount,
    required this.madeAt,
    required this.timezoneOffsetSeconds,
    this.categoryId,
    this.note,
    this.modelVersion,
  });

  final String id;
  final String walletId;

  /// `regular` or `transfer`.
  final String type;
  final String? categoryId;

  /// Signed decimal string in the wallet currency, as stored by the backend
  /// (negative for expenses), for example `-150.5`.
  final String amount;

  /// UTC instant of the transaction.
  final DateTime madeAt;

  /// Offset of the local time zone the transaction was entered in.
  final int timezoneOffsetSeconds;
  final String? note;

  /// Document schema version reported by the backend (`null` if absent).
  final int? modelVersion;

  /// Whether this tool may delete the transaction: only regular
  /// transactions in the known document shape (ADR-0005: fail safe on
  /// unknown shapes; deleting one side of a transfer would orphan the other).
  bool get safeToDelete => type == 'regular' && modelVersion == 1;

  TransactionRef get ref => TransactionRef(walletId: walletId, id: id);
}

/// A transaction to create.
class NewTransaction {
  const NewTransaction({
    required this.id,
    required this.walletId,
    required this.categoryId,
    required this.amountMinor,
    required this.madeAt,
    required this.timezoneOffsetSeconds,
    this.note,
  });

  /// Client-generated id (see [LedgerAdapter.newTransactionId]), known
  /// before the write so the batch journal can record it first.
  final String id;
  final String walletId;
  final String categoryId;

  /// Signed amount in minor units (1/100) of the wallet currency, negative
  /// for expenses.
  final int amountMinor;

  /// UTC instant of the transaction.
  final DateTime madeAt;
  final int timezoneOffsetSeconds;
  final String? note;
}

/// A ledger backend (Spendee today, Spundee later).
abstract interface class LedgerAdapter {
  /// The signed-in account.
  Future<LedgerAccount> account();

  /// All wallets of the account.
  Future<List<LedgerWallet>> wallets();

  /// All categories of the account, including inactive ones.
  Future<List<LedgerCategory>> categories();

  /// Transactions with `from <= madeAt < to` (UTC), in one wallet or in all
  /// wallets, ordered by `madeAt`.
  Future<List<LedgerTransaction>> transactions({
    required DateTime from,
    required DateTime to,
    String? walletId,
  });

  /// The transactions of [refs] that still exist, in the order of [refs].
  Future<List<LedgerTransaction>> find(List<TransactionRef> refs);

  /// A new transaction id for [NewTransaction.id].
  String newTransactionId();

  /// Checks that [transactions] can be created (wallets writable, exchange
  /// rates available) without writing anything.
  Future<void> check(List<NewTransaction> transactions);

  /// Creates all [transactions] atomically and returns them.
  ///
  /// Throws a [LedgerException] with code `write_unknown` when the outcome is
  /// unknown (network error or server error during the write): the
  /// transactions may or may not exist.
  Future<List<LedgerTransaction>> create(List<NewTransaction> transactions);

  /// Deletes all [refs] atomically. Fails if any of them does not exist.
  Future<void> delete(List<TransactionRef> refs);
}
