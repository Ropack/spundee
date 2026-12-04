/// Local record of the batches created by the CLI (ADR-0009). Spendee's
/// security rules reject extra fields, so the batch of a transaction is not
/// stored in Spendee; the journal is what makes `undo-batch` possible.
library;

import 'ledger.dart';

final _batchIdPattern = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,63}$');

/// Throws `invalid_batch` unless [batch] is a safe batch id: letters,
/// digits and `_.-`, at most 64 characters, not starting with `.` and
/// without `..`, so it can be used as a file name.
String validateBatchId(String batch) {
  if (!_batchIdPattern.hasMatch(batch) || batch.contains('..')) {
    throw LedgerException(
      'invalid_batch',
      'Batch id may contain only letters, digits and _.- (max 64, no "..", '
          'not starting with ".").',
    );
  }
  return batch;
}

/// State of a batch's write to the backend.
enum BatchStatus {
  /// Recorded before the write; the write has not finished or its outcome
  /// is unknown (`write_unknown`).
  pending,

  /// The write succeeded.
  committed,

  /// The write was refused; nothing was written.
  failed,
}

/// One created batch.
class BatchRecord {
  BatchRecord({
    required this.batch,
    required this.createdAt,
    required this.userId,
    required this.transactions,
    this.newLabels = const [],
    this.status = BatchStatus.pending,
    this.undoneAt,
  });

  factory BatchRecord.fromJson(Map<String, Object?> json) => BatchRecord(
    batch: json['batch']! as String,
    createdAt: DateTime.parse(json['createdAt']! as String).toUtc(),
    userId: json['userId']! as String,
    transactions: [
      for (final t in json['transactions']! as List<Object?>)
        (t! as Map).cast<String, Object?>(),
    ],
    newLabels: [
      for (final l in json['newLabels'] as List<Object?>? ?? const [])
        l! as String,
    ],
    status: BatchStatus.values.byName(
      json['status'] as String? ?? BatchStatus.committed.name,
    ),
    undoneAt: json['undoneAt'] == null
        ? null
        : DateTime.parse(json['undoneAt']! as String).toUtc(),
  );

  final String batch;
  final DateTime createdAt;

  /// Account the batch was written to.
  final String userId;

  /// The transactions as the CLI printed them (with `id` and `wallet`; a
  /// transfer with `from` and `to`, each with `id` and `wallet`).
  final List<Map<String, Object?>> transactions;

  /// Names of the labels the batch created. `undo-batch` keeps them: other
  /// transactions may use them by then.
  final List<String> newLabels;

  BatchStatus status;

  /// When `undo-batch` first deleted the batch, `null` while it is in place.
  DateTime? undoneAt;

  /// The created transactions; both legs of each transfer.
  List<TransactionRef> get refs => [
    for (final t in transactions)
      if (t['type'] == 'transfer')
        for (final side in [t['from'], t['to']])
          _ref((side! as Map).cast<String, Object?>())
      else
        _ref(t),
  ];

  static TransactionRef _ref(Map<String, Object?> t) =>
      TransactionRef(walletId: t['wallet']! as String, id: t['id']! as String);

  Map<String, Object?> toJson() => {
    'batch': batch,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'userId': userId,
    'status': status.name,
    'undoneAt': ?undoneAt?.toUtc().toIso8601String(),
    'transactions': transactions,
    if (newLabels.isNotEmpty) 'newLabels': newLabels,
  };
}

/// Stores [BatchRecord]s. Implementations validate batch ids with
/// [validateBatchId].
abstract interface class BatchJournal {
  /// Whether a batch with this id was recorded.
  Future<bool> exists(String batch);

  Future<void> save(BatchRecord record);

  /// The record of [batch], `null` if unknown.
  Future<BatchRecord?> load(String batch);

  /// All records, newest first.
  Future<List<BatchRecord>> list();

  /// Where the journal is kept, for messages.
  String get location;
}

/// In-memory journal for tests.
class MemoryBatchJournal implements BatchJournal {
  final records = <String, BatchRecord>{};

  /// Set to make [save] fail, to test error handling.
  Exception? failSave;

  @override
  String get location => 'memory';

  @override
  Future<bool> exists(String batch) async =>
      records.containsKey(validateBatchId(batch));

  @override
  Future<void> save(BatchRecord record) async {
    if (failSave case final e?) throw e;
    records[validateBatchId(record.batch)] = BatchRecord.fromJson(
      record.toJson(),
    );
  }

  @override
  Future<BatchRecord?> load(String batch) async {
    final r = records[validateBatchId(batch)];
    return r == null ? null : BatchRecord.fromJson(r.toJson());
  }

  @override
  Future<List<BatchRecord>> list() async =>
      records.values.toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
}
