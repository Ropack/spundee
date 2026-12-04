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

/// A label (tag) that transactions can carry. Spendee calls tags labels.
class LedgerLabel {
  const LedgerLabel({required this.id, required this.name});

  final String id;

  /// The label text as shown in the app.
  final String name;

  Map<String, Object?> toJson() => {'id': id, 'name': name};
}

/// A label to create together with the transactions that use it.
class NewLabel {
  const NewLabel({required this.id, required this.name});

  /// Client-generated id (see [LedgerAdapter.newId]).
  final String id;
  final String name;
}

/// Identifies one transaction.
class TransactionRef {
  const TransactionRef({required this.walletId, required this.id});

  final String walletId;
  final String id;

  Map<String, Object?> toJson() => {'wallet': walletId, 'id': id};

  @override
  bool operator ==(Object other) =>
      other is TransactionRef && other.walletId == walletId && other.id == id;

  @override
  int get hashCode => Object.hash(walletId, id);

  @override
  String toString() => '$walletId/$id';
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
    this.linked,
  });

  final String id;
  final String walletId;

  /// `regular` or `transfer`.
  final String type;

  /// The other leg of a transfer between two wallets of the account, `null`
  /// for regular transactions and for one-way transfers (money moved to or
  /// from outside Spendee).
  final TransactionRef? linked;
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

  bool get isTransfer => type == 'transfer';

  /// Whether this tool may delete the transaction: regular transactions and
  /// legs of a transfer between two wallets, in the known document shape
  /// (ADR-0005: fail safe on unknown shapes). A transfer leg is deleted only
  /// together with its linked leg (ADR-0017); the CLI checks the pair.
  bool get safeToDelete =>
      modelVersion == 1 &&
      (type == 'regular' || (type == 'transfer' && linked != null));

  TransactionRef get ref => TransactionRef(walletId: walletId, id: id);
}

/// A transaction to create: a regular transaction, or one leg of a transfer
/// between two wallets of the account.
///
/// A transfer is two [NewTransaction]s in the same [LedgerAdapter.create]
/// call that name each other in [linked]: the leg of the source wallet with
/// a negative amount and the leg of the target wallet with the same positive
/// amount, both without a category and without labels.
class NewTransaction {
  const NewTransaction({
    required this.id,
    required this.walletId,
    required this.categoryId,
    required this.amountMinor,
    required this.madeAt,
    required this.timezoneOffsetSeconds,
    this.note,
    this.labelIds = const [],
    this.linked,
  });

  /// Client-generated id (see [LedgerAdapter.newId]), known
  /// before the write so the batch journal can record it first.
  final String id;
  final String walletId;

  /// The category of a regular transaction; `null` for a transfer leg.
  final String? categoryId;

  /// The other leg, for a transfer leg; `null` for a regular transaction.
  final TransactionRef? linked;

  bool get isTransfer => linked != null;

  TransactionRef get ref => TransactionRef(walletId: walletId, id: id);

  /// Signed amount in minor units (1/100) of the wallet currency, negative
  /// for expenses.
  final int amountMinor;

  /// UTC instant of the transaction.
  final DateTime madeAt;
  final int timezoneOffsetSeconds;
  final String? note;

  /// Ids of the labels to attach: existing labels, or labels created in the
  /// same call (see [LedgerAdapter.create]).
  final List<String> labelIds;
}

/// A ledger backend (Spendee today, Spundee later).
abstract interface class LedgerAdapter {
  /// The signed-in account.
  Future<LedgerAccount> account();

  /// All wallets of the account.
  Future<List<LedgerWallet>> wallets();

  /// All categories of the account, including inactive ones.
  Future<List<LedgerCategory>> categories();

  /// All labels of the account.
  Future<List<LedgerLabel>> labels();

  /// Transactions with `from <= madeAt < to` (UTC), in one wallet or in all
  /// wallets, ordered by `madeAt`.
  Future<List<LedgerTransaction>> transactions({
    required DateTime from,
    required DateTime to,
    String? walletId,
  });

  /// The transactions of [refs] that still exist, in the order of [refs].
  Future<List<LedgerTransaction>> find(List<TransactionRef> refs);

  /// A new client-generated document id, for [NewTransaction.id] and
  /// [NewLabel.id].
  String newId();

  /// Checks that [transactions] (and [newLabels]) can be created (wallets
  /// writable, exchange rates available, batch size) without writing
  /// anything.
  Future<void> check(
    List<NewTransaction> transactions, {
    List<NewLabel> newLabels = const [],
  });

  /// Creates all [newLabels] and [transactions], with the links to their
  /// labels, atomically and returns the transactions.
  ///
  /// Throws a [LedgerException] with code `write_unknown` when the outcome is
  /// unknown (network error or server error during the write): the
  /// transactions may or may not exist.
  Future<List<LedgerTransaction>> create(
    List<NewTransaction> transactions, {
    List<NewLabel> newLabels = const [],
  });

  /// Deletes all [refs], with the links to their labels, atomically. Fails
  /// if any of them does not exist. Labels themselves are kept. The caller
  /// passes both legs of a transfer.
  Future<void> delete(List<TransactionRef> refs);
}
