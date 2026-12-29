/// Data types of the entry record store (ADR-0011).
///
/// All records follow the sync-ready rules of `docs/ARCHITECTURE.md`:
/// client-generated UUID `id`, UTC `createdAt` and `updatedAt`, and a
/// nullable `deletedAt` for soft deletes.
library;

/// Lifecycle of an entry record relative to its Spendee batch.
enum EntryStatus {
  /// Written before the Spendee commit.
  pending,

  /// The Spendee commit succeeded.
  committed,

  /// The Spendee commit failed; nothing was written to Spendee.
  failed,

  /// The batch was undone (or the transaction deleted) in Spendee.
  undone;

  static EntryStatus parse(String value) => EntryStatus.values.firstWhere(
    (s) => s.name == value,
    orElse: () => throw FormatException('Unknown entry status "$value".'),
  );
}

/// Type of an entry record: a Spendee expense or income, or a transfer
/// between two wallets of the account (ADR-0017, ADR-0019).
enum EntryType {
  expense,
  income,

  /// Both legs of a Spendee transfer in one record, keyed by the source leg.
  transfer;

  static EntryType parse(String value) => EntryType.values.firstWhere(
    (t) => t.name == value,
    orElse: () => throw FormatException('Unknown entry type "$value".'),
  );
}

/// What kind of money a payment source is.
enum PaymentSourceKind {
  bankAccount('bank_account'),
  card('card'),
  cash('cash'),
  other('other');

  const PaymentSourceKind(this.code);

  /// The value stored in the database and used in the CLI contract.
  final String code;

  static PaymentSourceKind parse(String value) =>
      PaymentSourceKind.values.firstWhere(
        (k) => k.code == value,
        orElse: () =>
            throw FormatException('Unknown payment source kind "$value".'),
      );
}

/// One Spendee transaction created through the ledger CLI, with the details
/// Spendee cannot hold.
class EntryRecord {
  const EntryRecord({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.status,
    required this.spendeeUserId,
    required this.batchId,
    required this.spendeeWalletId,
    required this.spendeeTransactionId,
    required this.type,
    required this.amount,
    required this.currency,
    required this.date,
    this.time,
    this.payee,
    this.note,
    this.spendeeCategoryId,
    this.categoryName,
    this.walletName,
    this.paymentSourceId,
    this.jointOverride,
    this.transferWalletId,
    this.transferTransactionId,
    this.transferWalletName,
    this.originalCurrency,
    this.originalAmount,
    this.exchangeRate,
    this.paidAmount,
    this.settlementSourceId,
  });

  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  final EntryStatus status;

  /// Spendee account the transaction was written to.
  final String spendeeUserId;

  /// Ledger batch id (ADR-0009 journal).
  final String batchId;

  /// The Spendee wallet; for a transfer the source leg's wallet.
  final String spendeeWalletId;

  /// The Spendee transaction id; for a transfer the source leg's id.
  final String spendeeTransactionId;

  final EntryType type;

  /// Signed integer in minor units of [currency] (negative for expenses,
  /// positive for income and transfers).
  final int amount;

  /// ISO 4217 code, `CZK` for now.
  final String currency;

  /// `YYYY-MM-DD`, Europe/Prague, as written to Spendee.
  final String date;

  /// `HH:mm`, Europe/Prague, as written to Spendee.
  final String? time;

  /// Optional payee, kept apart from the note (Spendee has no payee field).
  final String? payee;

  /// The note as written to Spendee.
  final String? note;

  /// The Spendee category; empty for transfers, required otherwise.
  final String? spendeeCategoryId;

  /// Category name snapshot at entry time.
  final String? categoryName;

  /// Wallet name snapshot at entry time.
  final String? walletName;

  /// The payment source that really paid; empty when unknown.
  final String? paymentSourceId;

  /// Empty: joint follows the payment source. `true`: joint although paid
  /// from a personal source. `false`: personal although paid jointly.
  final bool? jointOverride;

  /// Transfers only: the target leg's Spendee wallet.
  final String? transferWalletId;

  /// Transfers only: the target leg's Spendee transaction id.
  final String? transferTransactionId;

  /// Transfers only: target wallet name snapshot at entry time.
  final String? transferWalletName;

  /// ISO 4217 code the owner really paid in, when different from
  /// [currency] (ADR-0018). Set together with [originalAmount] and
  /// [exchangeRate].
  final String? originalCurrency;

  /// Signed integer in minor units of [originalCurrency], the same sign as
  /// [amount].
  final int? originalAmount;

  /// Decimal text: units of [currency] per one unit of [originalCurrency],
  /// as the owner used it.
  final String? exchangeRate;

  /// What the payment source really paid, in minor units of [currency],
  /// when more than the owner's share in [amount] (shared-expense apps,
  /// ADR-0018). Same sign as [amount], larger in absolute value.
  final int? paidAmount;

  /// The payment source (a shared-expense app) that holds the difference
  /// `paidAmount - amount` as a receivable. Set exactly when [paidAmount]
  /// is set.
  final String? settlementSourceId;

  bool get isDeleted => deletedAt != null;

  bool get isTransfer => type == EntryType.transfer;

  EntryRecord copyWith({
    DateTime? updatedAt,
    DateTime? Function()? deletedAt,
    EntryStatus? status,
    String? Function()? time,
    String? Function()? payee,
    String? Function()? note,
    String? Function()? categoryName,
    String? Function()? walletName,
    String? Function()? paymentSourceId,
    bool? Function()? jointOverride,
    String? Function()? originalCurrency,
    int? Function()? originalAmount,
    String? Function()? exchangeRate,
    int? Function()? paidAmount,
    String? Function()? settlementSourceId,
  }) => EntryRecord(
    id: id,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt != null ? deletedAt() : this.deletedAt,
    status: status ?? this.status,
    spendeeUserId: spendeeUserId,
    batchId: batchId,
    spendeeWalletId: spendeeWalletId,
    spendeeTransactionId: spendeeTransactionId,
    type: type,
    amount: amount,
    currency: currency,
    date: date,
    time: time != null ? time() : this.time,
    payee: payee != null ? payee() : this.payee,
    note: note != null ? note() : this.note,
    spendeeCategoryId: spendeeCategoryId,
    categoryName: categoryName != null ? categoryName() : this.categoryName,
    walletName: walletName != null ? walletName() : this.walletName,
    paymentSourceId: paymentSourceId != null
        ? paymentSourceId()
        : this.paymentSourceId,
    jointOverride: jointOverride != null ? jointOverride() : this.jointOverride,
    transferWalletId: transferWalletId,
    transferTransactionId: transferTransactionId,
    transferWalletName: transferWalletName,
    originalCurrency: originalCurrency != null
        ? originalCurrency()
        : this.originalCurrency,
    originalAmount: originalAmount != null
        ? originalAmount()
        : this.originalAmount,
    exchangeRate: exchangeRate != null ? exchangeRate() : this.exchangeRate,
    paidAmount: paidAmount != null ? paidAmount() : this.paidAmount,
    settlementSourceId: settlementSourceId != null
        ? settlementSourceId()
        : this.settlementSourceId,
  );

  @override
  bool operator ==(Object other) =>
      other is EntryRecord &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.updatedAt == updatedAt &&
      other.deletedAt == deletedAt &&
      other.status == status &&
      other.spendeeUserId == spendeeUserId &&
      other.batchId == batchId &&
      other.spendeeWalletId == spendeeWalletId &&
      other.spendeeTransactionId == spendeeTransactionId &&
      other.type == type &&
      other.amount == amount &&
      other.currency == currency &&
      other.date == date &&
      other.time == time &&
      other.payee == payee &&
      other.note == note &&
      other.spendeeCategoryId == spendeeCategoryId &&
      other.categoryName == categoryName &&
      other.walletName == walletName &&
      other.paymentSourceId == paymentSourceId &&
      other.jointOverride == jointOverride &&
      other.transferWalletId == transferWalletId &&
      other.transferTransactionId == transferTransactionId &&
      other.transferWalletName == transferWalletName &&
      other.originalCurrency == originalCurrency &&
      other.originalAmount == originalAmount &&
      other.exchangeRate == exchangeRate &&
      other.paidAmount == paidAmount &&
      other.settlementSourceId == settlementSourceId;

  @override
  int get hashCode => Object.hash(id, updatedAt, status, spendeeTransactionId);

  @override
  String toString() =>
      'EntryRecord($id, $status, batch $batchId, tx $spendeeTransactionId)';
}

/// A bank account, card, cash or other source that really paid.
class PaymentSource {
  const PaymentSource({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.nickname,
    required this.kind,
    this.fundingSourceId,
    required this.joint,
    this.spendeeWalletId,
    this.currency,
    this.walletDefault = false,
    this.retiredAt,
  });

  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  /// Short name chosen by the owner, unique among active sources.
  final String nickname;

  final PaymentSourceKind kind;

  /// The bank account a card draws from.
  final String? fundingSourceId;

  /// Whether the source belongs to the joint account.
  final bool joint;

  /// The Spendee wallet this source is recorded in.
  final String? spendeeWalletId;

  /// ISO 4217 code of the money the source holds when it differs from the
  /// wallet's currency (for example euro cash); empty means the wallet's
  /// currency (ADR-0018).
  final String? currency;

  /// Whether this is the source proposed by default for its
  /// [spendeeWalletId]. At most one active source per wallet (ADR-0018).
  final bool walletDefault;

  /// Set when the source is no longer used; old records keep their link.
  final DateTime? retiredAt;

  bool get isDeleted => deletedAt != null;

  /// Active means neither retired nor deleted.
  bool get isActive => deletedAt == null && retiredAt == null;

  PaymentSource copyWith({
    DateTime? updatedAt,
    DateTime? Function()? deletedAt,
    String? nickname,
    PaymentSourceKind? kind,
    String? Function()? fundingSourceId,
    bool? joint,
    String? Function()? spendeeWalletId,
    String? Function()? currency,
    bool? walletDefault,
    DateTime? Function()? retiredAt,
  }) => PaymentSource(
    id: id,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt != null ? deletedAt() : this.deletedAt,
    nickname: nickname ?? this.nickname,
    kind: kind ?? this.kind,
    fundingSourceId: fundingSourceId != null
        ? fundingSourceId()
        : this.fundingSourceId,
    joint: joint ?? this.joint,
    spendeeWalletId: spendeeWalletId != null
        ? spendeeWalletId()
        : this.spendeeWalletId,
    currency: currency != null ? currency() : this.currency,
    walletDefault: walletDefault ?? this.walletDefault,
    retiredAt: retiredAt != null ? retiredAt() : this.retiredAt,
  );

  @override
  bool operator ==(Object other) =>
      other is PaymentSource &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.updatedAt == updatedAt &&
      other.deletedAt == deletedAt &&
      other.nickname == nickname &&
      other.kind == kind &&
      other.fundingSourceId == fundingSourceId &&
      other.joint == joint &&
      other.spendeeWalletId == spendeeWalletId &&
      other.currency == currency &&
      other.walletDefault == walletDefault &&
      other.retiredAt == retiredAt;

  @override
  int get hashCode => Object.hash(id, updatedAt, nickname);

  @override
  String toString() => 'PaymentSource($id, ${kind.code}, joint: $joint)';
}

/// Metadata of one stored file (a receipt photo or PDF). The file itself is
/// named by its SHA-256 hash, so the same file is stored once.
class Attachment {
  const Attachment({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.sha256,
    required this.mediaType,
    required this.sizeBytes,
    this.originalName,
  });

  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  /// Lowercase hex SHA-256 of the file content.
  final String sha256;

  /// MIME type, for example `image/jpeg`.
  final String mediaType;

  final int sizeBytes;

  /// File name the file had when it was attached, if known.
  final String? originalName;

  bool get isDeleted => deletedAt != null;

  Attachment copyWith({DateTime? updatedAt, DateTime? Function()? deletedAt}) =>
      Attachment(
        id: id,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        deletedAt: deletedAt != null ? deletedAt() : this.deletedAt,
        sha256: sha256,
        mediaType: mediaType,
        sizeBytes: sizeBytes,
        originalName: originalName,
      );

  @override
  bool operator ==(Object other) =>
      other is Attachment &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.updatedAt == updatedAt &&
      other.deletedAt == deletedAt &&
      other.sha256 == sha256 &&
      other.mediaType == mediaType &&
      other.sizeBytes == sizeBytes &&
      other.originalName == originalName;

  @override
  int get hashCode => Object.hash(id, sha256);

  @override
  String toString() => 'Attachment($id, $mediaType, $sizeBytes bytes)';
}

/// Link between an entry record and an attachment. Several entries (a receipt
/// split into several transactions) can share one attachment.
class EntryAttachment {
  const EntryAttachment({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.entryId,
    required this.attachmentId,
  });

  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final String entryId;
  final String attachmentId;

  bool get isDeleted => deletedAt != null;

  EntryAttachment copyWith({
    DateTime? updatedAt,
    DateTime? Function()? deletedAt,
  }) => EntryAttachment(
    id: id,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt != null ? deletedAt() : this.deletedAt,
    entryId: entryId,
    attachmentId: attachmentId,
  );

  @override
  bool operator ==(Object other) =>
      other is EntryAttachment &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.updatedAt == updatedAt &&
      other.deletedAt == deletedAt &&
      other.entryId == entryId &&
      other.attachmentId == attachmentId;

  @override
  int get hashCode => Object.hash(id, entryId, attachmentId);

  @override
  String toString() => 'EntryAttachment($entryId -> $attachmentId)';
}

/// Whether [entry] is a joint expense: its `jointOverride` when set,
/// otherwise the `joint` flag of its payment [source] (`false` when the
/// source is unknown). A transfer is never joint (ADR-0017).
bool isJointEntry(EntryRecord entry, PaymentSource? source) =>
    !entry.isTransfer && (entry.jointOverride ?? source?.joint ?? false);
