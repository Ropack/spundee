import 'ids.dart';
import 'models.dart';
import 'record_store.dart';

/// [RecordStore] kept in memory. Used by tests of code that depends on the
/// store; it follows the same rules as the SQLite store.
class MemoryRecordStore implements RecordStore {
  MemoryRecordStore({DateTime Function()? clock, String Function()? newId})
    : _clock = clock ?? utcNow,
      _newId = newId ?? newRecordId;

  final DateTime Function() _clock;
  final String Function() _newId;

  final _sources = <String, PaymentSource>{};
  final _entries = <String, EntryRecord>{};
  final _attachments = <String, Attachment>{};
  final _links = <String, EntryAttachment>{};
  var _closed = false;

  DateTime _now() => _clock().toUtc();

  void _open() {
    if (_closed) throw StateError('The record store is closed.');
  }

  Never _fail(String code, String message) =>
      throw RecordStoreException(code, message);

  void _checkNickname(PaymentSource s) {
    if (!s.isActive) return;
    final taken = _sources.values.any(
      (o) => o.id != s.id && o.isActive && o.nickname == s.nickname,
    );
    if (taken) {
      _fail(
        RecordStoreErrors.nicknameTaken,
        'An active payment source already uses this nickname.',
      );
    }
  }

  void _checkWalletDefault(PaymentSource s) {
    if (_sources.values.any((o) => clashesAsWalletDefault(s, o))) {
      _fail(
        RecordStoreErrors.walletDefaultTaken,
        'Another active payment source is already the default of this '
        'wallet.',
      );
    }
  }

  void _checkFunding(PaymentSource s) {
    final funding = s.fundingSourceId;
    if (funding == null) return;
    if (_sources[funding] == null || _sources[funding]!.isDeleted) {
      _fail(
        RecordStoreErrors.notFound,
        'Funding source $funding does not exist.',
      );
    }
    if (fundingChainReaches(funding, s.id, (id) => _sources[id])) {
      _fail(
        RecordStoreErrors.invalidRecord,
        'A payment source cannot be funded by a source it funds.',
      );
    }
  }

  void _checkSourceRef(String? id) {
    if (id == null) return;
    if (_sources[id] == null || _sources[id]!.isDeleted) {
      _fail(RecordStoreErrors.notFound, 'Payment source $id does not exist.');
    }
  }

  void _checkTransaction(EntryRecord e, Iterable<EntryRecord> others) {
    if (e.isDeleted) return;
    final ids = {e.spendeeTransactionId, ?e.transferTransactionId};
    final clash = others.any(
      (o) =>
          o.id != e.id &&
          !o.isDeleted &&
          (ids.contains(o.spendeeTransactionId) ||
              ids.contains(o.transferTransactionId)),
    );
    if (clash) {
      _fail(
        RecordStoreErrors.duplicateTransaction,
        'A live entry already records Spendee transaction '
        '${e.spendeeTransactionId}.',
      );
    }
  }

  @override
  Future<void> addPaymentSource(PaymentSource source) async {
    _open();
    validatePaymentSource(source);
    if (_sources.containsKey(source.id)) {
      _fail(RecordStoreErrors.duplicateId, 'Duplicate id ${source.id}.');
    }
    _checkNickname(source);
    _checkWalletDefault(source);
    _checkFunding(source);
    _sources[source.id] = source;
  }

  @override
  Future<PaymentSource> updatePaymentSource(PaymentSource source) async {
    _open();
    final stored = _sources[source.id];
    if (stored == null) {
      _fail(RecordStoreErrors.notFound, 'No payment source ${source.id}.');
    }
    final merged = PaymentSource(
      id: stored.id,
      createdAt: stored.createdAt,
      updatedAt: _now(),
      deletedAt: source.deletedAt,
      nickname: source.nickname,
      kind: source.kind,
      fundingSourceId: source.fundingSourceId,
      joint: source.joint,
      spendeeWalletId: source.spendeeWalletId,
      currency: source.currency,
      walletDefault: source.walletDefault,
      retiredAt: source.retiredAt,
    );
    validatePaymentSource(merged);
    _checkNickname(merged);
    _checkWalletDefault(merged);
    _checkFunding(merged);
    _sources[merged.id] = merged;
    return merged;
  }

  @override
  Future<PaymentSource?> paymentSource(String id) async {
    _open();
    return _sources[id];
  }

  @override
  Future<PaymentSource?> paymentSourceByNickname(String nickname) async {
    _open();
    for (final s in _sources.values) {
      if (s.isActive && s.nickname == nickname) return s;
    }
    return null;
  }

  @override
  Future<List<PaymentSource>> paymentSources({
    bool includeRetired = false,
    bool includeDeleted = false,
  }) async {
    _open();
    return _sources.values
        .where(
          (s) =>
              (includeDeleted || !s.isDeleted) &&
              (includeRetired || s.retiredAt == null),
        )
        .toList()
      ..sort((a, b) {
        final c = a.nickname.compareTo(b.nickname);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
  }

  @override
  Future<void> addEntries(List<EntryRecord> entries) async {
    _open();
    final batch = <String, EntryRecord>{};
    for (final e in entries) {
      validateEntry(e);
      if (_entries.containsKey(e.id) || batch.containsKey(e.id)) {
        _fail(RecordStoreErrors.duplicateId, 'Duplicate id ${e.id}.');
      }
      _checkSourceRef(e.paymentSourceId);
      _checkSourceRef(e.settlementSourceId);
      _checkTransaction(e, [..._entries.values, ...batch.values]);
      batch[e.id] = e;
    }
    _entries.addAll(batch);
  }

  @override
  Future<EntryRecord> updateEntry(EntryRecord entry) async {
    _open();
    final stored = _entries[entry.id];
    if (stored == null) {
      _fail(RecordStoreErrors.notFound, 'No entry ${entry.id}.');
    }
    final merged = stored.copyWith(
      updatedAt: _now(),
      deletedAt: () => entry.deletedAt,
      status: entry.status,
      time: () => entry.time,
      payee: () => entry.payee,
      note: () => entry.note,
      categoryName: () => entry.categoryName,
      walletName: () => entry.walletName,
      paymentSourceId: () => entry.paymentSourceId,
      jointOverride: () => entry.jointOverride,
      originalCurrency: () => entry.originalCurrency,
      originalAmount: () => entry.originalAmount,
      exchangeRate: () => entry.exchangeRate,
      paidAmount: () => entry.paidAmount,
      settlementSourceId: () => entry.settlementSourceId,
    );
    validateEntry(merged);
    if (merged.paymentSourceId != stored.paymentSourceId) {
      _checkSourceRef(merged.paymentSourceId);
    }
    if (merged.settlementSourceId != stored.settlementSourceId) {
      _checkSourceRef(merged.settlementSourceId);
    }
    _checkTransaction(merged, _entries.values);
    _entries[merged.id] = merged;
    return merged;
  }

  @override
  Future<EntryRecord?> entry(String id) async {
    _open();
    return _entries[id];
  }

  @override
  Future<List<EntryRecord>> entries([
    EntryQuery query = const EntryQuery(),
  ]) async {
    _open();
    return _entries.values.where(query.matches).toList()..sort(compareEntries);
  }

  @override
  Future<int> setBatchStatus(
    String batchId, {
    required Set<EntryStatus> from,
    required EntryStatus to,
    bool softDelete = false,
  }) async {
    _open();
    final now = _now();
    final targets = _entries.values
        .where(
          (e) =>
              e.batchId == batchId && !e.isDeleted && from.contains(e.status),
        )
        .toList();
    for (final e in targets) {
      _entries[e.id] = e.copyWith(
        updatedAt: now,
        status: to,
        deletedAt: softDelete ? () => now : null,
      );
    }
    return targets.length;
  }

  @override
  Future<bool> deleteEntry(String id) async {
    _open();
    final e = _entries[id];
    if (e == null || e.isDeleted) return false;
    final now = _now();
    _entries[id] = e.copyWith(updatedAt: now, deletedAt: () => now);
    return true;
  }

  @override
  Future<bool> isJoint(String entryId) async {
    _open();
    final e = _entries[entryId];
    if (e == null) _fail(RecordStoreErrors.notFound, 'No entry $entryId.');
    final sourceId = e.paymentSourceId;
    return isJointEntry(e, sourceId == null ? null : _sources[sourceId]);
  }

  @override
  Future<void> addAttachment(Attachment attachment) async {
    _open();
    validateAttachment(attachment);
    if (_attachments.containsKey(attachment.id)) {
      _fail(RecordStoreErrors.duplicateId, 'Duplicate id ${attachment.id}.');
    }
    if (_attachments.values.any((a) => a.sha256 == attachment.sha256)) {
      _fail(
        RecordStoreErrors.duplicateAttachment,
        'An attachment with this SHA-256 already exists.',
      );
    }
    _attachments[attachment.id] = attachment;
  }

  @override
  Future<Attachment?> attachment(String id) async {
    _open();
    return _attachments[id];
  }

  @override
  Future<Attachment?> attachmentBySha256(String sha256) async {
    _open();
    for (final a in _attachments.values) {
      if (a.sha256 == sha256) return a;
    }
    return null;
  }

  EntryAttachment? _liveLink(String entryId, String attachmentId) {
    for (final l in _links.values) {
      if (!l.isDeleted &&
          l.entryId == entryId &&
          l.attachmentId == attachmentId) {
        return l;
      }
    }
    return null;
  }

  @override
  Future<EntryAttachment> linkAttachment(
    String entryId,
    String attachmentId,
  ) async {
    _open();
    validateLinkIds(entryId, attachmentId);
    final e = _entries[entryId];
    if (e == null || e.isDeleted) {
      _fail(RecordStoreErrors.notFound, 'No entry $entryId.');
    }
    final a = _attachments[attachmentId];
    if (a == null || a.isDeleted) {
      _fail(RecordStoreErrors.notFound, 'No attachment $attachmentId.');
    }
    final existing = _liveLink(entryId, attachmentId);
    if (existing != null) return existing;
    final now = _now();
    final link = EntryAttachment(
      id: _newId(),
      createdAt: now,
      updatedAt: now,
      entryId: entryId,
      attachmentId: attachmentId,
    );
    _links[link.id] = link;
    return link;
  }

  @override
  Future<bool> unlinkAttachment(String entryId, String attachmentId) async {
    _open();
    final link = _liveLink(entryId, attachmentId);
    if (link == null) return false;
    final now = _now();
    _links[link.id] = link.copyWith(updatedAt: now, deletedAt: () => now);
    return true;
  }

  @override
  Future<List<Attachment>> attachmentsOf(String entryId) async {
    _open();
    final links =
        _links.values
            .where((l) => !l.isDeleted && l.entryId == entryId)
            .toList()
          ..sort((a, b) {
            final c = a.createdAt.compareTo(b.createdAt);
            return c != 0 ? c : a.id.compareTo(b.id);
          });
    return [
      for (final l in links)
        if (_attachments[l.attachmentId] case final a? when !a.isDeleted) a,
    ];
  }

  @override
  Future<void> close() async {
    _closed = true;
  }
}
