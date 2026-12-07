part of 'cli.dart';

// Recording created transactions in the entry record store (ADR-0011,
// ADR-0019): the `record` object of the create input, the records written
// with a batch, and the warning shape used after a successful Spendee write.

/// One item of the create input: a regular transaction (one leg) or a
/// transfer (source leg, then target leg), with its raw `record` object.
class _Item {
  _Item(this.index, this.legs, this.record);

  /// Position in the input, for `error.details`.
  final int index;

  final List<NewTransaction> legs;

  /// The `record` object as given, `null` when the item has none.
  final Map<Object?, Object?>? record;

  NewTransaction get main => legs.first;

  bool get isTransfer => legs.length == 2;

  /// The target leg of a transfer.
  NewTransaction get target => legs[1];
}

/// The `record` object of one item, resolved against the store and checked.
class _RecordInput {
  _RecordInput({
    this.source,
    this.jointOverride,
    this.payee,
    this.attachments = const [],
    this.originalCurrency,
    this.originalAmount,
    this.exchangeRate,
    this.paidAmount,
    this.settlement,
  });

  final PaymentSource? source;
  final bool? jointOverride;
  final String? payee;

  /// Source paths with their checked metadata. The paths are used once, to
  /// copy the files, and never stored.
  final List<(String, AttachmentFile)> attachments;

  final String? originalCurrency;

  /// Signed, in minor units of [originalCurrency].
  final int? originalAmount;
  final String? exchangeRate;

  /// Signed, in minor units of the wallet currency.
  final int? paidAmount;
  final PaymentSource? settlement;
}

const _recordKeys = {
  'paymentSource',
  'jointOverride',
  'payee',
  'attachments',
  'originalCurrency',
  'originalAmount',
  'exchangeRate',
  'paidAmount',
  'settlementSource',
};

final _isoCode = RegExp(r'^[A-Z]{3}$');

/// Error code of a store failure while writing a batch's records before the
/// Spendee commit; nothing was written to Spendee.
const _recordWriteFailed = 'record_write_failed';

/// Warning code of a store failure after the Spendee write succeeded.
const _recordUpdateFailed = 'record_update_failed';

/// The `record_update_failed` warning for [error]. [fix] says how the owner
/// brings the store in step; by default `record repair`, which works when
/// the journal knows the change (create, undo-batch, list --batch).
Map<String, Object?> _warning(Object error, {String? fix}) => {
  'code': _recordUpdateFailed,
  'message':
      'The Spendee change succeeded, but the entry records could not be '
      'updated (${error is RecordStoreException ? error.message : error}). '
      '${fix ?? 'Run `record repair` to bring them in step with the journal.'}',
};

/// Resolves and checks the `record` objects of [items], and checks the
/// record every item would get. Collects the errors of all items, like the
/// parser of the create input.
Future<Map<int, _RecordInput>> _resolveRecords(
  List<_Item> items,
  _View view,
  RecordStore store,
  AttachmentFiles files,
  EntryRecord Function(_Item item, _RecordInput? input) draft,
) async {
  final sources = await _Sources.load(store);
  final result = <int, _RecordInput>{};
  final errors = <Map<String, Object?>>[];
  for (final item in items) {
    try {
      final raw = item.record;
      final input = raw == null
          ? null
          : await _resolveRecord(raw, item, view, sources, files);
      if (input != null) result[item.index] = input;
      try {
        validateEntry(draft(item, input));
      } on RecordStoreException catch (e) {
        throw LedgerException(e.code, e.message);
      }
    } on LedgerException catch (e) {
      errors.add({'index': item.index, ...e.toJson()});
    } on RecordStoreException catch (e) {
      errors.add({
        'index': item.index,
        'code': _recordErrorCode(e.code),
        'message': e.message,
      });
    }
  }
  if (errors.isNotEmpty) {
    throw LedgerException(
      'invalid_input',
      '${errors.length} of ${items.length} records are invalid; nothing was '
          'written.',
      details: errors,
    );
  }
  return result;
}

Future<_RecordInput> _resolveRecord(
  Map<Object?, Object?> raw,
  _Item item,
  _View view,
  _Sources sources,
  AttachmentFiles files,
) async {
  LedgerCli._onlyKeys(raw, _recordKeys, 'record');
  final transfer = item.isTransfer;
  final expense = item.main.amountMinor < 0;
  void notForTransfer(String key) {
    if (transfer && raw.containsKey(key)) {
      throw LedgerException(
        'invalid_input',
        'A transfer record has no "$key".',
      );
    }
  }

  PaymentSource? sourceOf(String key) {
    final ref = raw[key];
    if (ref == null) return null;
    if (ref is! String) {
      throw LedgerException(
        'invalid_input',
        '"$key" must be a payment source id or nickname.',
      );
    }
    final source = sources.resolve(ref);
    if (!source.isActive) {
      throw LedgerException(
        'payment_source_inactive',
        'Payment source "${source.nickname}" is retired or deleted.',
      );
    }
    return source;
  }

  final source = sourceOf('paymentSource');

  notForTransfer('jointOverride');
  final joint = raw['jointOverride'];
  if (joint != null && joint is! bool) {
    throw LedgerException(
      'invalid_input',
      '"jointOverride" must be true, false or null.',
    );
  }

  notForTransfer('payee');
  final payeeValue = raw['payee'];
  String? payee;
  if (payeeValue != null) {
    if (payeeValue is! String || payeeValue.trim().isEmpty) {
      throw LedgerException(
        'invalid_input',
        '"payee" must be a non-empty string.',
      );
    }
    payee = payeeValue.trim();
  }

  final paths = raw['attachments'] ?? const <Object?>[];
  if (paths is! List || paths.any((p) => p is! String)) {
    throw LedgerException(
      'invalid_input',
      '"attachments" must be an array of file paths.',
    );
  }
  // Checked now (exists, type, size), copied only on the real write.
  final attachments = [
    for (final path in paths.cast<String>()) (path, await files.inspect(path)),
  ];

  const originalKeys = ['originalCurrency', 'originalAmount', 'exchangeRate'];
  originalKeys.forEach(notForTransfer);
  final originalCount = originalKeys.where((k) => raw[k] != null).length;
  String? originalCurrency;
  int? originalAmount;
  String? exchangeRate;
  if (originalCount != 0) {
    if (originalCount != 3) {
      throw LedgerException(
        'missing_field',
        '"originalCurrency", "originalAmount" and "exchangeRate" are given '
            'together.',
      );
    }
    final code = raw['originalCurrency'];
    if (code is! String || !_isoCode.hasMatch(code.trim().toUpperCase())) {
      throw LedgerException(
        'invalid_input',
        '"originalCurrency" must be an ISO 4217 code such as "EUR".',
      );
    }
    originalCurrency = code.trim().toUpperCase();
    final digits = currencyMinorDigits(originalCurrency);
    final magnitude = parseAmountMinor(raw['originalAmount'], digits: digits);
    if (magnitude <= 0) {
      throw LedgerException(
        'invalid_amount',
        '"originalAmount" must be positive; the sign comes from the type.',
      );
    }
    originalAmount = expense ? -magnitude : magnitude;
    exchangeRate = _rateText(raw['exchangeRate']);
  }

  final paidValue = raw['paidAmount'];
  final settlementRef = raw['settlementSource'];
  int? paidAmount;
  PaymentSource? settlement;
  if (paidValue != null || settlementRef != null) {
    if (paidValue == null || settlementRef == null) {
      throw LedgerException(
        'missing_field',
        '"paidAmount" and "settlementSource" are given together.',
      );
    }
    if (!expense) {
      throw LedgerException(
        'invalid_input',
        '"paidAmount" is only for expenses.',
      );
    }
    final magnitude = parseAmountMinor(paidValue);
    if (magnitude <= 0) {
      throw LedgerException(
        'invalid_amount',
        '"paidAmount" must be positive, the whole payment.',
      );
    }
    paidAmount = -magnitude;
    settlement = sourceOf('settlementSource');
    if (settlement!.kind != PaymentSourceKind.other) {
      throw LedgerException(
        'invalid_settlement_source',
        'The settlement source "${settlement.nickname}" must be of kind '
            '"other" (a shared-expense app).',
      );
    }
  }

  return _RecordInput(
    source: source,
    jointOverride: joint as bool?,
    payee: payee,
    attachments: attachments,
    originalCurrency: originalCurrency,
    originalAmount: originalAmount,
    exchangeRate: exchangeRate,
    paidAmount: paidAmount,
    settlement: settlement,
  );
}

/// The exchange rate as decimal text, kept as given (a comma becomes a
/// dot); the store checks that it is a positive decimal.
String _rateText(Object? value) {
  final String text;
  if (value is int) {
    text = '$value';
  } else if (value is double && value.isFinite) {
    text = value.toString();
  } else if (value is String) {
    text = value.trim().replaceAll(',', '.');
  } else {
    throw LedgerException(
      'invalid_input',
      '"exchangeRate" must be a positive decimal number or string.',
    );
  }
  return text;
}

/// The record of [item] in batch [batch], as it is stored.
EntryRecord _entryRecord(
  _Item item,
  _RecordInput? input,
  _View view, {
  required String id,
  required String batch,
  required String userId,
  required DateTime now,
  EntryStatus status = EntryStatus.pending,
}) {
  final t = item.main;
  final (date, time) = formatLocal(t.madeAt, t.timezoneOffsetSeconds);
  final category = view.categories
      .where((c) => c.id == t.categoryId)
      .firstOrNull;
  final note = t.note == null || t.note!.isEmpty ? null : t.note;
  return EntryRecord(
    id: id,
    createdAt: now,
    updatedAt: now,
    status: status,
    spendeeUserId: userId,
    batchId: batch,
    spendeeWalletId: t.walletId,
    spendeeTransactionId: t.id,
    type: item.isTransfer
        ? EntryType.transfer
        : t.amountMinor < 0
        ? EntryType.expense
        : EntryType.income,
    amount: item.isTransfer ? item.target.amountMinor : t.amountMinor,
    currency: view.currencyOf(t.walletId) ?? '',
    date: date,
    time: time,
    payee: input?.payee,
    note: note,
    spendeeCategoryId: t.categoryId,
    categoryName: category?.name,
    walletName: view._walletName(t.walletId),
    paymentSourceId: input?.source?.id,
    jointOverride: input?.jointOverride,
    transferWalletId: item.isTransfer ? item.target.walletId : null,
    transferTransactionId: item.isTransfer ? item.target.id : null,
    transferWalletName: item.isTransfer
        ? view._walletName(item.target.walletId)
        : null,
    originalCurrency: input?.originalCurrency,
    originalAmount: input?.originalAmount,
    exchangeRate: input?.exchangeRate,
    paidAmount: input?.paidAmount,
    settlementSourceId: input?.settlement?.id,
  );
}

/// The `record` part of a create preview line (only for items with a
/// `record` object). Attachments show metadata and the stored path, never
/// the source path or the content.
Map<String, Object?> _renderRecordInput(
  _RecordInput input,
  AttachmentFiles files, {
  required bool transfer,
}) {
  final source = input.source;
  final settlement = input.settlement;
  return {
    'paymentSource': source == null
        ? null
        : {
            'id': source.id,
            'nickname': source.nickname,
            'kind': source.kind.code,
          },
    'jointOverride': input.jointOverride,
    // A transfer is never joint (ADR-0017).
    'joint': !transfer && (input.jointOverride ?? source?.joint ?? false),
    'payee': ?input.payee,
    if (input.attachments.isNotEmpty)
      'attachments': [
        for (final (_, file) in input.attachments)
          {
            'sha256': file.sha256,
            'mediaType': file.type.mediaType,
            'sizeBytes': file.sizeBytes,
            'originalName': file.originalName,
            'path': files.pathOf(file.sha256, file.type.mediaType),
          },
      ],
    if (input.originalCurrency case final currency?)
      'original': {
        'currency': currency,
        'amount': formatMinor(
          input.originalAmount!,
          digits: currencyMinorDigits(currency),
        ),
        'exchangeRate': input.exchangeRate,
      },
    if (input.paidAmount case final paid?) ...{
      'paidAmount': formatMinor(paid),
      'settlementSource': {
        'id': settlement!.id,
        'nickname': settlement.nickname,
      },
    },
  };
}

/// Writes the `pending` records of a batch and copies and links their
/// attachments. Throws `record_write_failed` (after marking the journal
/// batch and the records `failed`) when the store cannot be written:
/// nothing has been written to Spendee yet.
Future<void> _writePendingRecords(
  RecordStore store,
  AttachmentFiles files,
  List<(EntryRecord, _RecordInput?)> records, {
  required BatchJournal journal,
  required BatchRecord batch,
  required DateTime Function() clock,
}) async {
  try {
    await store.addEntries([for (final (e, _) in records) e]);
    for (final (entry, input) in records) {
      for (final (path, _)
          in input?.attachments ?? const <(String, AttachmentFile)>[]) {
        final imported = await importAttachment(
          store,
          files,
          path,
          clock: clock,
        );
        await store.linkAttachment(entry.id, imported.attachment.id);
      }
    }
  } on Object catch (e) {
    if (e is! RecordStoreException && e is! LedgerException) rethrow;
    batch.status = BatchStatus.failed;
    try {
      await journal.save(batch);
    } on LedgerException {
      // The batch stays "pending" in the journal; nothing reached Spendee.
    }
    try {
      await store.setBatchStatus(
        batch.batch,
        from: const {EntryStatus.pending},
        to: EntryStatus.failed,
      );
    } on RecordStoreException {
      // `record repair` sets them to failed from the journal.
    }
    final code = e is RecordStoreException
        ? _recordErrorCode(e.code)
        : (e as LedgerException).code;
    final message = e is RecordStoreException
        ? e.message
        : (e as LedgerException).message;
    throw LedgerException(
      _recordWriteFailed,
      'Could not write the entry records ($message); nothing was written to '
      'Spendee and the batch is marked failed.',
      details: {'batch': batch.batch, 'code': code},
    );
  }
}

/// Sets the live records of [batch] whose status is in [from] to [to] after
/// a successful Spendee change. Returns the number of changed records, or
/// adds a warning to [warnings] when the store fails.
Future<int?> _updateBatchRecords(
  RecordStore Function() openRecords,
  String batch,
  List<Map<String, Object?>> warnings, {
  required Set<EntryStatus> from,
  required EntryStatus to,
  bool softDelete = false,
}) async {
  try {
    return await openRecords().setBatchStatus(
      batch,
      from: from,
      to: to,
      softDelete: softDelete,
    );
  } on RecordStoreException catch (e) {
    warnings.add(_warning(e));
  } on StateError catch (e) {
    warnings.add(_warning(e));
  }
  return null;
}
