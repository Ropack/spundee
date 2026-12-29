part of 'cli.dart';

/// The CLI error code for a record store error [code]. The store's
/// `not_found` (a missing record, payment source or attachment reference)
/// becomes `record_not_found`, so it cannot be confused with the ledger's
/// `not_found` (a missing Spendee transaction). Other codes pass through.
String _recordErrorCode(String code) =>
    code == RecordStoreErrors.notFound ? 'record_not_found' : code;

/// The `record` command group: read and edit the local entry record store
/// (ADR-0011). These commands never talk to Spendee and need no login.
class _RecordCommands {
  _RecordCommands(
    this.store,
    this.location,
    this.files,
    this.clock,
    this.journal,
  );

  final RecordStore store;
  final String location;
  final AttachmentFiles files;
  final DateTime Function() clock;

  /// The batch journal (ADR-0009), read by `record repair`.
  final BatchJournal journal;

  Future<Map<String, Object?>> run(List<String> args) {
    if (args.isEmpty) {
      throw _UsageException(
        'record needs a subcommand: list, show, update, delete, attach, '
        'detach or repair.',
      );
    }
    final sub = args.removeAt(0);
    return switch (sub) {
      'list' => _list(args),
      'show' => _show(args),
      'update' => _update(args),
      'delete' => _delete(args),
      'attach' => _attach(args),
      'detach' => _detach(args),
      'repair' => _repair(args),
      _ => throw _UsageException('Unknown record subcommand "$sub".'),
    };
  }

  // ---------------------------------------------------------------- commands

  Future<Map<String, Object?>> _list(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('from')
              ..addOption('to')
              ..addOption('batch')
              ..addOption('source')
              ..addOption('status', allowed: _statusNames)
              ..addFlag('joint', negatable: false)
              ..addFlag('deleted', negatable: false))
            .parse(args);
    LedgerCli._noRest(r);
    final fromText = r.option('from');
    final toText = r.option('to');
    final batchText = r.option('batch');
    if ((fromText == null) != (toText == null)) {
      throw _UsageException('Use --from and --to together.');
    }
    if (fromText == null && batchText == null) {
      throw _UsageException(
        'record list needs --from and --to (YYYY-MM-DD), or --batch.',
      );
    }
    final from = fromText == null
        ? null
        : LocalDate.parse(fromText, field: '--from');
    final to = toText == null ? null : LocalDate.parse(toText, field: '--to');
    if (from != null && to != null && from.isAfter(to)) {
      throw LedgerException('invalid_range', '--from is after --to.');
    }
    final batch = batchText == null ? null : validateBatchId(batchText);
    final sources = await _Sources.load(store);
    final sourceRef = r.option('source');
    // A filter may name a retired source: old records keep their link.
    final source = sourceRef == null ? null : sources.resolve(sourceRef);
    final status = r.option('status');
    final entries = await store.entries(
      EntryQuery(
        batchId: batch,
        status: status == null ? null : EntryStatus.parse(status),
        paymentSourceId: source?.id,
        dateFrom: from?.toString(),
        dateTo: to?.toString(),
        includeDeleted: r.flag('deleted'),
      ),
    );
    final jointOnly = r.flag('joint');
    final shown = [
      for (final e in entries)
        if (!jointOnly || isJointEntry(e, sources.byId[e.paymentSourceId])) e,
    ];
    return {
      'store': location,
      if (from != null) 'from': '$from',
      if (to != null) 'to': '$to',
      'batch': ?batch,
      if (source != null) 'source': source.id,
      'status': ?status,
      if (jointOnly) 'joint': true,
      'count': shown.length,
      'records': [for (final e in shown) _render(e, sources)],
    };
  }

  Future<Map<String, Object?>> _show(List<String> args) async {
    final r = _selectorParser().parse(args);
    LedgerCli._noRest(r);
    final entry = await _select(r, allowDeleted: true);
    final sources = await _Sources.load(store);
    final attachments = await store.attachmentsOf(entry.id);
    return {
      'store': location,
      'record': {
        ..._render(entry, sources),
        'attachments': [for (final a in attachments) _renderAttachment(a)],
      },
    };
  }

  Future<Map<String, Object?>> _update(List<String> args) async {
    final r =
        (_selectorParser()
              ..addOption('source')
              ..addFlag('no-source', negatable: false)
              ..addOption('joint', allowed: const ['yes', 'no', 'auto'])
              ..addOption('payee')
              ..addFlag('no-payee', negatable: false)
              ..addOption('original-currency')
              ..addOption('original-amount')
              ..addOption('exchange-rate')
              ..addFlag('no-original', negatable: false)
              ..addOption('paid-amount')
              ..addOption('settlement-source')
              ..addFlag('no-paid', negatable: false)
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    LedgerCli._noRest(r);
    final sourceRef = r.option('source');
    final clearSource = r.flag('no-source');
    final joint = r.option('joint');
    final payeeText = r.option('payee');
    final clearPayee = r.flag('no-payee');
    if (sourceRef != null && clearSource) {
      throw _UsageException('Use either --source or --no-source.');
    }
    if (payeeText != null && clearPayee) {
      throw _UsageException('Use either --payee or --no-payee.');
    }
    final originalText = [
      r.option('original-currency'),
      r.option('original-amount'),
      r.option('exchange-rate'),
    ];
    final setOriginal = originalText.any((v) => v != null);
    final clearOriginal = r.flag('no-original');
    if (setOriginal && clearOriginal) {
      throw _UsageException(
        'Use either the --original-* and --exchange-rate options or '
        '--no-original.',
      );
    }
    if (setOriginal && originalText.any((v) => v == null)) {
      throw LedgerException(
        'missing_field',
        '--original-currency, --original-amount and --exchange-rate are '
            'given together.',
      );
    }
    final paidText = r.option('paid-amount');
    final settlementRef = r.option('settlement-source');
    final setPaid = paidText != null || settlementRef != null;
    final clearPaid = r.flag('no-paid');
    if (setPaid && clearPaid) {
      throw _UsageException(
        'Use either --paid-amount with --settlement-source or --no-paid.',
      );
    }
    if (setPaid && (paidText == null || settlementRef == null)) {
      throw LedgerException(
        'missing_field',
        '--paid-amount and --settlement-source are given together.',
      );
    }
    if (sourceRef == null &&
        !clearSource &&
        joint == null &&
        payeeText == null &&
        !clearPayee &&
        !setOriginal &&
        !clearOriginal &&
        !setPaid &&
        !clearPaid) {
      throw _UsageException(
        'record update needs at least one of --source, --no-source, '
        '--joint, --payee, --no-payee, --original-currency, --no-original, '
        '--paid-amount, --no-paid.',
      );
    }
    final payee = payeeText?.trim();
    if (payee != null && payee.isEmpty) {
      throw LedgerException(
        'invalid_input',
        '--payee must not be empty; use --no-payee to clear it.',
      );
    }
    final entry = await _select(r, allowDeleted: false);
    final sources = await _Sources.load(store);
    PaymentSource? source;
    if (sourceRef != null) {
      source = sources.resolve(sourceRef);
      if (!source.isActive) {
        throw LedgerException(
          'payment_source_inactive',
          'Payment source "${source.nickname}" is retired or deleted.',
        );
      }
    }
    // The amounts take the sign of the record, like on create (ADR-0019).
    final expense = entry.type == EntryType.expense;
    String? originalCurrency;
    int? originalAmount;
    String? exchangeRate;
    if (setOriginal) {
      final code = originalText[0]!.trim().toUpperCase();
      if (!_isoCode.hasMatch(code)) {
        throw LedgerException(
          'invalid_input',
          '--original-currency must be an ISO 4217 code such as "EUR".',
        );
      }
      originalCurrency = code;
      final magnitude = parseAmountMinor(
        originalText[1],
        digits: currencyMinorDigits(code),
      );
      if (magnitude <= 0) {
        throw LedgerException(
          'invalid_amount',
          '--original-amount must be positive; the sign comes from the type.',
        );
      }
      originalAmount = expense ? -magnitude : magnitude;
      exchangeRate = _rateText(originalText[2]);
    }
    int? paidAmount;
    PaymentSource? settlement;
    if (setPaid) {
      if (!expense) {
        throw LedgerException(
          'invalid_input',
          '--paid-amount is only for expenses.',
        );
      }
      final magnitude = parseAmountMinor(paidText);
      if (magnitude <= 0) {
        throw LedgerException(
          'invalid_amount',
          '--paid-amount must be positive, the whole payment.',
        );
      }
      paidAmount = -magnitude;
      settlement = sources.resolve(settlementRef!);
      if (!settlement.isActive) {
        throw LedgerException(
          'payment_source_inactive',
          'Payment source "${settlement.nickname}" is retired or deleted.',
        );
      }
      if (settlement.kind != PaymentSourceKind.other) {
        throw LedgerException(
          'invalid_settlement_source',
          'The settlement source "${settlement.nickname}" must be of kind '
              '"other" (a shared-expense app).',
        );
      }
    }
    var updated = entry.copyWith(
      originalCurrency: setOriginal
          ? () => originalCurrency
          : clearOriginal
          ? () => null
          : null,
      originalAmount: setOriginal
          ? () => originalAmount
          : clearOriginal
          ? () => null
          : null,
      exchangeRate: setOriginal
          ? () => exchangeRate
          : clearOriginal
          ? () => null
          : null,
      paidAmount: setPaid
          ? () => paidAmount
          : clearPaid
          ? () => null
          : null,
      settlementSourceId: setPaid
          ? () => settlement!.id
          : clearPaid
          ? () => null
          : null,
      paymentSourceId: sourceRef != null
          ? () => source!.id
          : clearSource
          ? () => null
          : null,
      jointOverride: switch (joint) {
        'yes' => () => true,
        'no' => () => false,
        'auto' => () => null,
        _ => null,
      },
      payee: payee != null
          ? () => payee
          : clearPayee
          ? () => null
          : null,
    );
    // Checked in the dry run too (for example a transfer has no payee).
    try {
      validateEntry(updated);
    } on RecordStoreException catch (e) {
      throw LedgerException(e.code, e.message);
    }
    final dryRun = r.flag('dry-run');
    if (!dryRun) updated = await store.updateEntry(updated);
    return {
      'dryRun': dryRun,
      'store': location,
      'before': _render(entry, sources),
      'record': _render(updated, sources),
    };
  }

  Future<Map<String, Object?>> _delete(List<String> args) async {
    final r = (_selectorParser()..addFlag('dry-run', negatable: false)).parse(
      args,
    );
    LedgerCli._noRest(r);
    final entry = await _select(r, allowDeleted: false);
    final sources = await _Sources.load(store);
    final dryRun = r.flag('dry-run');
    var shown = entry;
    if (!dryRun) {
      await store.deleteEntry(entry.id);
      shown = await store.entry(entry.id) ?? entry;
    }
    return {
      'dryRun': dryRun,
      'store': location,
      'deleted': _render(shown, sources),
    };
  }

  Future<Map<String, Object?>> _attach(List<String> args) async {
    final r =
        (_selectorParser()
              ..addMultiOption('file')
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    LedgerCli._noRest(r);
    final paths = r.multiOption('file');
    if (paths.isEmpty) {
      throw _UsageException('record attach needs --file <path>.');
    }
    final entry = await _select(r, allowDeleted: false);
    final linked = {for (final a in await store.attachmentsOf(entry.id)) a.id};
    // Check every file before copying any, so a bad file changes nothing.
    final checked = [for (final path in paths) await files.inspect(path)];
    final dryRun = r.flag('dry-run');
    final attached = <Map<String, Object?>>[];
    if (dryRun) {
      for (final file in checked) {
        final existing = await store.attachmentBySha256(file.sha256);
        attached.add({
          'id': existing?.id,
          'sha256': file.sha256,
          'mediaType': file.type.mediaType,
          'sizeBytes': file.sizeBytes,
          'originalName': file.originalName,
          'path': files.pathOf(file.sha256, file.type.mediaType),
          'attachment': existing == null ? 'new' : 'existing',
          'link': existing != null && linked.contains(existing.id)
              ? 'existing'
              : 'new',
        });
      }
    } else {
      // Copy at once: the source paths are transient and never kept.
      for (final path in paths) {
        try {
          final imported = await importAttachment(
            store,
            files,
            path,
            clock: clock,
          );
          final attachment = imported.attachment;
          final wasLinked = linked.contains(attachment.id);
          await store.linkAttachment(entry.id, attachment.id);
          linked.add(attachment.id);
          attached.add({
            ..._renderAttachment(attachment),
            'attachment': imported.created ? 'new' : 'existing',
            'link': wasLinked ? 'existing' : 'new',
          });
        } on RecordStoreException catch (e) {
          // The files were checked above, so this is a write or store
          // failure. Earlier files stay linked: report them, so the caller
          // knows what to retry or detach.
          throw LedgerException(
            _recordErrorCode(e.code),
            '${e.message} Attached before the failure: ${attached.length} '
            'of ${paths.length} file(s); see details.',
            details: {'failedFile': path, 'attached': attached},
          );
        }
      }
    }
    return {
      'dryRun': dryRun,
      'store': location,
      'record': entry.id,
      'transaction': entry.spendeeTransactionId,
      'attached': attached,
    };
  }

  Future<Map<String, Object?>> _detach(List<String> args) async {
    final r =
        (_selectorParser()
              ..addOption('attachment')
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    LedgerCli._noRest(r);
    final ref = r.option('attachment');
    if (ref == null) {
      throw _UsageException(
        'record detach needs --attachment <attachment id or sha256>.',
      );
    }
    final entry = await _select(r, allowDeleted: false);
    final key = ref.trim().toLowerCase();
    final attachment = (await store.attachmentsOf(entry.id))
        .where((a) => a.id == key || a.sha256 == key)
        .firstOrNull;
    if (attachment == null) {
      throw LedgerException(
        'attachment_not_linked',
        'Record ${entry.id} has no attachment "$ref".',
      );
    }
    final dryRun = r.flag('dry-run');
    if (!dryRun) await store.unlinkAttachment(entry.id, attachment.id);
    return {
      'dryRun': dryRun,
      'store': location,
      'record': entry.id,
      'transaction': entry.spendeeTransactionId,
      'detached': _renderAttachment(attachment),
    };
  }

  /// Brings the records in step with the batch journal and backfills
  /// records for committed batches (ADR-0019, section `record repair`).
  /// Reads only the journal and the store; idempotent.
  Future<Map<String, Object?>> _repair(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('batch')
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    LedgerCli._noRest(r);
    final batchId = r.option('batch');
    final List<BatchRecord> batches;
    if (batchId != null) {
      final one = await journal.load(validateBatchId(batchId));
      if (one == null) {
        throw LedgerException(
          'unknown_batch',
          'Batch "$batchId" is not in the journal (${journal.location}).',
        );
      }
      batches = [one];
    } else {
      batches = (await journal.list()).reversed.toList(); // oldest first
    }
    final dryRun = r.flag('dry-run');
    final actions = <Map<String, Object?>>[];
    final counts = <String, int>{for (final a in _repairActions) a: 0};
    for (final batch in batches) {
      final created = <EntryRecord>[];
      final createdActions = <Map<String, Object?>>[];
      for (final t in batch.transactions) {
        final (action, record) = await _repairOne(batch, t, created);
        counts[action] = counts[action]! + 1;
        if (action == 'unchanged') continue;
        final line = {
          'batch': batch.batch,
          'transaction': ?_journalTransactionId(t),
          'action': action,
          'record': ?record?.id,
        };
        (action == 'created' ? createdActions : actions).add(line);
      }
      if (created.isNotEmpty && !dryRun) {
        // A batch's backfill is stored whole or not at all.
        await store.addEntries(created);
      }
      actions.addAll(createdActions);
      if (dryRun) {
        _pendingUpdates.clear();
      } else {
        await _applyUpdates();
      }
    }
    return {
      'dryRun': dryRun,
      'store': location,
      'journal': journal.location,
      'batch': ?batchId,
      'batches': batches.length,
      'counts': counts,
      'actions': actions,
    };
  }

  static const _repairActions = [
    'created',
    'committed',
    'failed',
    'undone',
    'unchanged',
    'skipped_deleted',
    'skipped_pending',
    'mismatch',
    'invalid',
  ];

  /// Updates decided by [_repairOne], applied after each batch.
  final _pendingUpdates = <EntryRecord>[];

  Future<void> _applyUpdates() async {
    for (final e in _pendingUpdates) {
      await store.updateEntry(e);
    }
    _pendingUpdates.clear();
  }

  static String? _journalTransactionId(Map<String, Object?> t) {
    final key = t['type'] == 'transfer' ? t['from'] : t;
    if (key is! Map) return null;
    final id = key['id'];
    return id is String && id.isNotEmpty ? id : null;
  }

  /// The repair action for one journal transaction, and the record it
  /// concerns. New backfill records go to [created]; status changes to
  /// [_pendingUpdates].
  Future<(String, EntryRecord?)> _repairOne(
    BatchRecord batch,
    Map<String, Object?> t,
    List<EntryRecord> created,
  ) async {
    final id = _journalTransactionId(t);
    if (id == null) return ('invalid', null);
    final records = await store.entries(
      EntryQuery(spendeeTransactionId: id, includeDeleted: true),
    );
    final live = records.where((e) => !e.isDeleted).firstOrNull;
    final undone = batch.undoneAt != null;
    if (live == null) {
      // The owner deleted the record on purpose: never recreate it.
      if (records.isNotEmpty) return ('skipped_deleted', records.last);
      if (undone || batch.status == BatchStatus.failed) {
        return ('unchanged', null);
      }
      if (batch.status == BatchStatus.pending) return ('skipped_pending', null);
      final entry = _backfill(batch, t);
      if (entry == null) return ('invalid', null);
      created.add(entry);
      return ('created', entry);
    }
    final EntryStatus to;
    if (undone) {
      // A live `undone` record is only soft-deleted (manual edits).
      if (live.status == EntryStatus.failed) return ('mismatch', live);
      to = EntryStatus.undone;
    } else {
      switch (batch.status) {
        case BatchStatus.pending:
          return ('skipped_pending', live);
        case BatchStatus.committed:
          if (live.status == EntryStatus.committed) return ('unchanged', live);
          if (live.status != EntryStatus.pending) return ('mismatch', live);
          to = EntryStatus.committed;
        case BatchStatus.failed:
          if (live.status == EntryStatus.failed) return ('unchanged', live);
          if (live.status != EntryStatus.pending) return ('mismatch', live);
          to = EntryStatus.failed;
      }
    }
    final now = clock();
    _pendingUpdates.add(
      live.copyWith(
        status: to,
        deletedAt: to == EntryStatus.undone ? () => now : null,
      ),
    );
    return (to.name, live);
  }

  /// A `committed` record without payment source for a journal
  /// transaction or transfer, or `null` when the journal entry cannot be
  /// read.
  EntryRecord? _backfill(BatchRecord batch, Map<String, Object?> t) {
    String? text(Map<Object?, Object?> m, String key) {
      final v = m[key];
      return v is String && v.isNotEmpty ? v : null;
    }

    try {
      final transfer = t['type'] == 'transfer';
      final from = transfer ? t['from'] : t;
      final to = transfer ? t['to'] : null;
      if (from is! Map || (transfer && to is! Map)) return null;
      final amountText = text(t, 'amount');
      if (amountText == null) return null;
      final amount = parseAmountMinor(amountText);
      if (amount == 0) return null;
      final now = clock();
      final entry = EntryRecord(
        id: newRecordId(),
        createdAt: now,
        updatedAt: now,
        status: EntryStatus.committed,
        spendeeUserId: batch.userId,
        batchId: batch.batch,
        spendeeWalletId: text(from, 'wallet') ?? '',
        spendeeTransactionId: text(from, 'id') ?? '',
        type: transfer
            ? EntryType.transfer
            : amount < 0
            ? EntryType.expense
            : EntryType.income,
        amount: amount,
        currency: text(t, 'currency') ?? '',
        date: text(t, 'date') ?? '',
        time: text(t, 'time'),
        note: text(t, 'note'),
        spendeeCategoryId: transfer ? null : text(t, 'category'),
        categoryName: transfer ? null : text(t, 'categoryName'),
        walletName: text(from, 'walletName'),
        transferWalletId: transfer ? text(to! as Map, 'wallet') : null,
        transferTransactionId: transfer ? text(to! as Map, 'id') : null,
        transferWalletName: transfer ? text(to! as Map, 'walletName') : null,
      );
      validateEntry(entry);
      return entry;
    } on LedgerException {
      return null;
    } on RecordStoreException {
      return null;
    }
  }

  // ----------------------------------------------------------------- helpers

  /// One attachment in the CLI contract: metadata and the stored path,
  /// never the file content.
  Map<String, Object?> _renderAttachment(Attachment a) => {
    'id': a.id,
    'sha256': a.sha256,
    'mediaType': a.mediaType,
    'sizeBytes': a.sizeBytes,
    'originalName': ?a.originalName,
    'path': AttachmentType.byMediaType(a.mediaType) == null
        ? null
        : files.pathOf(a.sha256, a.mediaType),
  };

  static final _statusNames = [for (final s in EntryStatus.values) s.name];

  static ArgParser _selectorParser() => ArgParser()
    ..addOption('id')
    ..addOption('transaction');

  /// The record named by `--id` (record id) or `--transaction` (Spendee
  /// transaction id). Deleted records are found only with [allowDeleted];
  /// otherwise they fail with `record_deleted`.
  Future<EntryRecord> _select(
    ArgResults r, {
    required bool allowDeleted,
  }) async {
    final id = r.option('id');
    final transaction = r.option('transaction');
    if ((id == null) == (transaction == null)) {
      throw _UsageException(
        'Name the record with either --id <record id> or --transaction '
        '<Spendee transaction id>.',
      );
    }
    final EntryRecord entry;
    if (id != null) {
      final found = await store.entry(id);
      if (found == null) {
        throw LedgerException('unknown_record', 'No record with id "$id".');
      }
      entry = found;
    } else {
      final live = await store.entries(
        EntryQuery(spendeeTransactionId: transaction),
      );
      if (live.isNotEmpty) {
        // The store keeps at most one live record per transaction id.
        entry = live.single;
      } else {
        final all = await store.entries(
          EntryQuery(spendeeTransactionId: transaction, includeDeleted: true),
        );
        if (all.isEmpty) {
          throw LedgerException(
            'unknown_record',
            'No record for Spendee transaction "$transaction".',
          );
        }
        if (allowDeleted && all.length > 1) {
          throw LedgerException(
            'ambiguous_record',
            'Several deleted records belong to transaction "$transaction"; '
                'use --id.',
            details: [for (final e in all) e.id],
          );
        }
        entry = all.last;
      }
    }
    if (entry.isDeleted && !allowDeleted) {
      throw LedgerException(
        'record_deleted',
        'Record ${entry.id} is deleted; it cannot be changed.',
      );
    }
    return entry;
  }

  /// One record in the CLI contract (see the package README).
  static Map<String, Object?> _render(EntryRecord e, _Sources sources) {
    final source = sources.byId[e.paymentSourceId];
    return {
      'id': e.id,
      'status': e.status.name,
      'account': e.spendeeUserId,
      'batch': e.batchId,
      'wallet': e.spendeeWalletId,
      'walletName': ?e.walletName,
      'transaction': e.spendeeTransactionId,
      'type': e.type.name,
      'category': ?e.spendeeCategoryId,
      'categoryName': ?e.categoryName,
      if (e.isTransfer)
        'transfer': {
          'wallet': e.transferWalletId,
          'walletName': ?e.transferWalletName,
          'transaction': e.transferTransactionId,
        },
      'amount': formatMinor(e.amount),
      'currency': e.currency,
      'date': e.date,
      'time': ?e.time,
      'payee': ?e.payee,
      if (e.note != null && e.note!.isNotEmpty) 'note': e.note,
      'paymentSource': e.paymentSourceId == null
          ? null
          : _sourceRef(e.paymentSourceId!, source),
      'jointOverride': e.jointOverride,
      'joint': isJointEntry(e, source),
      if (e.originalCurrency case final currency?)
        'original': {
          'currency': currency,
          'amount': formatMinor(
            e.originalAmount!,
            digits: currencyMinorDigits(currency),
          ),
          'exchangeRate': e.exchangeRate,
        },
      if (e.paidAmount case final paid?) ...{
        'paidAmount': formatMinor(paid),
        'settlementSource': _sourceRef(
          e.settlementSourceId!,
          sources.byId[e.settlementSourceId],
        ),
      },
      'createdAt': e.createdAt.toIso8601String(),
      'updatedAt': e.updatedAt.toIso8601String(),
      'deletedAt': ?e.deletedAt?.toIso8601String(),
    };
  }
}

/// A payment source named by a record; the details are missing when the
/// source no longer exists in the store.
Map<String, Object?> _sourceRef(String id, PaymentSource? source) => {
  'id': id,
  if (source != null) ...{
    'nickname': source.nickname,
    'kind': source.kind.code,
    'joint': source.joint,
    'active': source.isActive,
  },
};

/// All payment sources (retired and deleted included), for rendering and
/// resolving `--source`.
class _Sources {
  _Sources(List<PaymentSource> all) : byId = {for (final s in all) s.id: s};

  static Future<_Sources> load(RecordStore store) async => _Sources(
    await store.paymentSources(includeRetired: true, includeDeleted: true),
  );

  final Map<String?, PaymentSource> byId;

  /// A source by id, or by nickname (case-insensitive): active sources
  /// first, then retired ones. Deleted sources are found only by id.
  PaymentSource resolve(String ref) {
    final byIdMatch = byId[ref];
    if (byIdMatch != null) return byIdMatch;
    final key = ref.trim().toLowerCase();
    final named = [
      for (final s in byId.values)
        if (!s.isDeleted && s.nickname.toLowerCase() == key) s,
    ];
    final active = named.where((s) => s.isActive).toList();
    final candidates = active.isNotEmpty ? active : named;
    if (candidates.length == 1) return candidates.single;
    if (candidates.length > 1) {
      throw LedgerException(
        'ambiguous_payment_source',
        'More than one payment source is named "$ref"; use the id.',
        details: [for (final s in candidates) s.id],
      );
    }
    throw LedgerException(
      'unknown_payment_source',
      'No payment source with id or nickname "$ref".',
    );
  }
}
