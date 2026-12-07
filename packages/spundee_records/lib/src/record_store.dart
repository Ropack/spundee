import 'models.dart';

/// Error with a stable machine-readable [code], in the style of the ledger
/// CLI's `LedgerException`.
class RecordStoreException implements Exception {
  const RecordStoreException(this.code, this.message);

  /// One of the codes listed on [RecordStoreErrors].
  final String code;
  final String message;

  @override
  String toString() => 'RecordStoreException($code): $message';
}

/// Error codes thrown by every [RecordStore] implementation.
abstract final class RecordStoreErrors {
  /// A field has an invalid value (format, sign, non-UTC timestamp, ...).
  static const invalidRecord = 'invalid_record';

  /// The referenced record does not exist (or is deleted).
  static const notFound = 'not_found';

  /// A record with this id already exists.
  static const duplicateId = 'duplicate_id';

  /// Another active payment source already uses this nickname.
  static const nicknameTaken = 'nickname_taken';

  /// Another active payment source is already the default of this Spendee
  /// wallet.
  static const walletDefaultTaken = 'wallet_default_taken';

  /// Another live entry record already holds this Spendee transaction id.
  static const duplicateTransaction = 'duplicate_transaction';

  /// Another attachment already has this SHA-256 hash.
  static const duplicateAttachment = 'duplicate_attachment';

  /// The database was written by a newer schema version than this code knows.
  static const schemaTooNew = 'schema_too_new';

  /// The database file cannot be opened or migrated.
  static const openFailed = 'store_open_failed';

  /// Another process holds the database lock longer than the busy timeout.
  static const storeBusy = 'store_busy';

  /// A database constraint rejected the write (for example a race with
  /// another process that the store's own checks could not see).
  static const constraintFailed = 'constraint_failed';

  /// Any other storage error.
  static const storageFailed = 'storage_failed';
}

/// Filter for [RecordStore.entries]. Empty fields do not filter.
class EntryQuery {
  const EntryQuery({
    this.batchId,
    this.status,
    this.spendeeTransactionId,
    this.spendeeUserId,
    this.paymentSourceId,
    this.dateFrom,
    this.dateTo,
    this.includeDeleted = false,
  });

  final String? batchId;
  final EntryStatus? status;
  final String? spendeeTransactionId;
  final String? spendeeUserId;
  final String? paymentSourceId;

  /// Inclusive lower bound, `YYYY-MM-DD`.
  final String? dateFrom;

  /// Inclusive upper bound, `YYYY-MM-DD`.
  final String? dateTo;

  final bool includeDeleted;

  bool matches(EntryRecord e) =>
      (includeDeleted || !e.isDeleted) &&
      (batchId == null || e.batchId == batchId) &&
      (status == null || e.status == status) &&
      (spendeeTransactionId == null ||
          e.spendeeTransactionId == spendeeTransactionId) &&
      (spendeeUserId == null || e.spendeeUserId == spendeeUserId) &&
      (paymentSourceId == null || e.paymentSourceId == paymentSourceId) &&
      (dateFrom == null || e.date.compareTo(dateFrom!) >= 0) &&
      (dateTo == null || e.date.compareTo(dateTo!) <= 0);
}

/// Repository of entry records, payment sources and attachment metadata
/// (ADR-0011).
///
/// Rules shared by all implementations:
/// - Ids and timestamps of new records come from the caller (use
///   [newRecordId] and a UTC clock); timestamps must be UTC.
/// - Updates keep `id` and `createdAt` from the stored record and set
///   `updatedAt` from the store's clock.
/// - Deletes are soft: they set `deletedAt`. Deleted records are not
///   returned unless asked for.
/// - Entries are listed by `date`, `time`, then `createdAt`; payment sources
///   by nickname.
abstract interface class RecordStore {
  // Payment sources.

  Future<void> addPaymentSource(PaymentSource source);

  /// Replaces the editable fields of an existing source.
  Future<PaymentSource> updatePaymentSource(PaymentSource source);

  Future<PaymentSource?> paymentSource(String id);

  /// Active source with this nickname, if any.
  Future<PaymentSource?> paymentSourceByNickname(String nickname);

  Future<List<PaymentSource>> paymentSources({
    bool includeRetired = false,
    bool includeDeleted = false,
  });

  // Entries.

  /// Adds all [entries] in one transaction: either all are stored or none.
  Future<void> addEntries(List<EntryRecord> entries);

  /// Replaces the editable fields of an existing entry (status, payee, note,
  /// time, name snapshots, payment source, joint override, deletedAt).
  Future<EntryRecord> updateEntry(EntryRecord entry);

  Future<EntryRecord?> entry(String id);

  Future<List<EntryRecord>> entries([EntryQuery query = const EntryQuery()]);

  /// Sets status [to] on the live entries of [batchId] whose status is in
  /// [from]; with [softDelete] also marks them deleted (used by undo).
  /// Returns the number of changed rows.
  ///
  /// [from] is required because a failed batch id can be reused by a retry
  /// (ADR-0009): the old `failed` entries stay live and must not change with
  /// the retry. The ledger uses `{pending} -> committed`,
  /// `{pending} -> failed` and `{committed} -> undone`.
  Future<int> setBatchStatus(
    String batchId, {
    required Set<EntryStatus> from,
    required EntryStatus to,
    bool softDelete = false,
  });

  /// Soft-deletes an entry. Returns `false` when it does not exist or is
  /// already deleted.
  Future<bool> deleteEntry(String id);

  /// Whether the entry is joint (see [isJointEntry]).
  Future<bool> isJoint(String entryId);

  // Attachments.

  Future<void> addAttachment(Attachment attachment);

  Future<Attachment?> attachment(String id);

  Future<Attachment?> attachmentBySha256(String sha256);

  /// Links an attachment to an entry. Linking an already linked pair returns
  /// the existing link.
  Future<EntryAttachment> linkAttachment(String entryId, String attachmentId);

  /// Soft-deletes the link. Returns `false` when there is no live link.
  Future<bool> unlinkAttachment(String entryId, String attachmentId);

  /// Live attachments linked to the entry, oldest link first.
  Future<List<Attachment>> attachmentsOf(String entryId);

  Future<void> close();
}

final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);
final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final _time = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');
final _currency = RegExp(r'^[A-Z]{3}$');
final _sha256 = RegExp(r'^[0-9a-f]{64}$');

Never _invalid(String message) =>
    throw RecordStoreException(RecordStoreErrors.invalidRecord, message);

void _checkId(String id, String field) {
  if (!_uuid.hasMatch(id)) _invalid('$field "$id" is not a lowercase UUID.');
}

void _checkUtc(DateTime? value, String field) {
  if (value != null && !value.isUtc) _invalid('$field must be UTC.');
}

void _checkSync(
  String id,
  DateTime createdAt,
  DateTime updatedAt,
  DateTime? deletedAt,
) {
  _checkId(id, 'id');
  _checkUtc(createdAt, 'createdAt');
  _checkUtc(updatedAt, 'updatedAt');
  _checkUtc(deletedAt, 'deletedAt');
}

bool _validDate(String value) {
  if (!_date.hasMatch(value)) return false;
  final parsed = DateTime.tryParse('${value}T00:00:00Z');
  return parsed != null && parsed.toIso8601String().startsWith(value);
}

final _rate = RegExp(r'^\d{1,9}(\.\d{1,12})?$');

/// Throws [RecordStoreErrors.invalidRecord] when a field of [e] is invalid.
/// Checks only the record itself, not references to other records.
void validateEntry(EntryRecord e) {
  _checkSync(e.id, e.createdAt, e.updatedAt, e.deletedAt);
  for (final (value, field) in [
    (e.spendeeUserId, 'spendeeUserId'),
    (e.batchId, 'batchId'),
    (e.spendeeWalletId, 'spendeeWalletId'),
    (e.spendeeTransactionId, 'spendeeTransactionId'),
  ]) {
    if (value.trim().isEmpty) _invalid('$field must not be empty.');
  }
  if (!_currency.hasMatch(e.currency)) {
    _invalid('currency "${e.currency}" is not an ISO 4217 code.');
  }
  switch (e.type) {
    case EntryType.expense when e.amount > 0:
      _invalid('An expense amount must not be positive.');
    case EntryType.income when e.amount < 0:
      _invalid('An income amount must not be negative.');
    case EntryType.transfer:
      _validateTransfer(e);
    case EntryType.expense || EntryType.income:
      if (e.spendeeCategoryId == null || e.spendeeCategoryId!.trim().isEmpty) {
        _invalid('spendeeCategoryId must not be empty.');
      }
      if (e.transferWalletId != null ||
          e.transferTransactionId != null ||
          e.transferWalletName != null) {
        _invalid('Only a transfer has transfer fields.');
      }
  }
  if (!_validDate(e.date)) _invalid('date "${e.date}" is not YYYY-MM-DD.');
  if (e.time != null && !_time.hasMatch(e.time!)) {
    _invalid('time "${e.time}" is not HH:mm.');
  }
  if (e.paymentSourceId != null) {
    _checkId(e.paymentSourceId!, 'paymentSourceId');
  }
  _validateOriginal(e);
  _validatePaid(e);
}

void _validateTransfer(EntryRecord e) {
  if (e.amount <= 0) _invalid('A transfer amount must be positive.');
  if (e.spendeeCategoryId != null || e.categoryName != null) {
    _invalid('A transfer has no category.');
  }
  final wallet = e.transferWalletId;
  final transaction = e.transferTransactionId;
  if (wallet == null || wallet.trim().isEmpty) {
    _invalid('A transfer needs transferWalletId.');
  }
  if (transaction == null || transaction.trim().isEmpty) {
    _invalid('A transfer needs transferTransactionId.');
  }
  if (wallet == e.spendeeWalletId) {
    _invalid('A transfer needs two different wallets.');
  }
  if (transaction == e.spendeeTransactionId) {
    _invalid('A transfer needs two different transaction ids.');
  }
  if (e.payee != null) _invalid('A transfer has no payee.');
  if (e.jointOverride != null) _invalid('A transfer is never joint.');
  if (e.originalCurrency != null ||
      e.originalAmount != null ||
      e.exchangeRate != null) {
    _invalid('A transfer has no original currency.');
  }
}

void _validateOriginal(EntryRecord e) {
  final set = [
    e.originalCurrency,
    e.originalAmount,
    e.exchangeRate,
  ].where((v) => v != null).length;
  if (set == 0) return;
  if (set != 3) {
    _invalid(
      'originalCurrency, originalAmount and exchangeRate are set together.',
    );
  }
  final currency = e.originalCurrency!;
  if (!_currency.hasMatch(currency)) {
    _invalid('originalCurrency "$currency" is not an ISO 4217 code.');
  }
  if (currency == e.currency) {
    _invalid('originalCurrency must differ from currency.');
  }
  final amount = e.originalAmount!;
  if (amount == 0 || (amount < 0) != (e.amount < 0) || e.amount == 0) {
    _invalid('originalAmount must be non-zero with the sign of amount.');
  }
  final rate = e.exchangeRate!;
  if (!_rate.hasMatch(rate) || !RegExp('[1-9]').hasMatch(rate)) {
    _invalid('exchangeRate "$rate" is not a positive decimal.');
  }
}

void _validatePaid(EntryRecord e) {
  final paid = e.paidAmount;
  final settlement = e.settlementSourceId;
  if (paid == null && settlement == null) return;
  if (paid == null || settlement == null) {
    _invalid('paidAmount and settlementSourceId are set together.');
  }
  if (e.type != EntryType.expense) {
    _invalid('Only an expense has paidAmount.');
  }
  if (paid >= 0 || paid.abs() <= e.amount.abs()) {
    _invalid(
      'paidAmount must have the sign of amount and be larger in absolute '
      'value.',
    );
  }
  _checkId(settlement, 'settlementSourceId');
  if (settlement == e.paymentSourceId) {
    _invalid('settlementSourceId must differ from paymentSourceId.');
  }
}

/// Throws [RecordStoreErrors.invalidRecord] when a field of [s] is invalid.
void validatePaymentSource(PaymentSource s) {
  _checkSync(s.id, s.createdAt, s.updatedAt, s.deletedAt);
  _checkUtc(s.retiredAt, 'retiredAt');
  if (s.nickname.trim().isEmpty || s.nickname.trim() != s.nickname) {
    _invalid('nickname must be non-empty without surrounding spaces.');
  }
  if (s.fundingSourceId != null) {
    _checkId(s.fundingSourceId!, 'fundingSourceId');
    if (s.fundingSourceId == s.id) {
      _invalid('A payment source cannot fund itself.');
    }
  }
  if (s.currency != null && !_currency.hasMatch(s.currency!)) {
    _invalid('currency "${s.currency}" is not an ISO 4217 code.');
  }
  if (s.walletDefault &&
      (s.spendeeWalletId == null || s.spendeeWalletId!.trim().isEmpty)) {
    _invalid('A wallet default source needs a Spendee wallet.');
  }
}

/// Whether [s] and [other] are both active defaults of the same wallet.
bool clashesAsWalletDefault(PaymentSource s, PaymentSource other) =>
    other.id != s.id &&
    s.isActive &&
    s.walletDefault &&
    other.isActive &&
    other.walletDefault &&
    other.spendeeWalletId == s.spendeeWalletId;

/// Throws [RecordStoreErrors.invalidRecord] when a field of [a] is invalid.
void validateAttachment(Attachment a) {
  _checkSync(a.id, a.createdAt, a.updatedAt, a.deletedAt);
  if (!_sha256.hasMatch(a.sha256)) {
    _invalid('sha256 must be 64 lowercase hex characters.');
  }
  if (a.mediaType.trim().isEmpty) _invalid('mediaType must not be empty.');
  if (a.sizeBytes < 0) _invalid('sizeBytes must not be negative.');
}

/// Checks the id arguments of link methods.
void validateLinkIds(String entryId, String attachmentId) {
  _checkId(entryId, 'entryId');
  _checkId(attachmentId, 'attachmentId');
}

/// Whether following `fundingSourceId` links from [start] reaches [target]
/// (which would make a funding cycle). [lookup] returns a stored source.
bool fundingChainReaches(
  String start,
  String target,
  PaymentSource? Function(String id) lookup,
) {
  final seen = <String>{};
  String? current = start;
  while (current != null && seen.add(current)) {
    if (current == target) return true;
    current = lookup(current)?.fundingSourceId;
  }
  return false;
}

/// Orders entries by date, time (no time first), then creation.
int compareEntries(EntryRecord a, EntryRecord b) {
  var c = a.date.compareTo(b.date);
  if (c != 0) return c;
  c = (a.time ?? '').compareTo(b.time ?? '');
  if (c != 0) return c;
  c = a.createdAt.compareTo(b.createdAt);
  return c != 0 ? c : a.id.compareTo(b.id);
}
