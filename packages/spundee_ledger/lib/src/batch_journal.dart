/// Local record of the batches created by the CLI (ADR-0007). Spendee's
/// security rules reject extra fields, so the batch of a transaction is not
/// stored in Spendee; the journal is what makes `undo-batch` possible.
library;

import 'ledger.dart';

/// One created batch.
class BatchRecord {
  BatchRecord({
    required this.batch,
    required this.createdAt,
    required this.userId,
    required this.transactions,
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
    undoneAt: json['undoneAt'] == null
        ? null
        : DateTime.parse(json['undoneAt']! as String).toUtc(),
  );

  final String batch;
  final DateTime createdAt;

  /// Account the batch was written to.
  final String userId;

  /// The created transactions as the CLI printed them (with `id` and
  /// `wallet`).
  final List<Map<String, Object?>> transactions;

  /// When `undo-batch` deleted the batch, `null` while it is in place.
  DateTime? undoneAt;

  List<TransactionRef> get refs => [
    for (final t in transactions)
      TransactionRef(walletId: t['wallet']! as String, id: t['id']! as String),
  ];

  Map<String, Object?> toJson() => {
    'batch': batch,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'userId': userId,
    'transactions': transactions,
    'undoneAt': ?undoneAt?.toUtc().toIso8601String(),
  };
}

/// Stores [BatchRecord]s.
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

  @override
  String get location => 'memory';

  @override
  Future<bool> exists(String batch) async => records.containsKey(batch);

  @override
  Future<void> save(BatchRecord record) async => records[record.batch] = record;

  @override
  Future<BatchRecord?> load(String batch) async => records[batch];

  @override
  Future<List<BatchRecord>> list() async =>
      records.values.toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
}
