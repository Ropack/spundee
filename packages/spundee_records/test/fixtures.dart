// Made-up test data only. No real accounts, amounts, payees or receipts.

import 'package:spundee_records/spundee_records.dart';

/// A clock that starts at a fixed UTC time and moves one second per call.
class TickingClock {
  TickingClock([DateTime? start])
    : _next = start ?? DateTime.utc(2030, 1, 2, 3, 4, 5);

  DateTime _next;

  DateTime call() {
    final now = _next;
    _next = _next.add(const Duration(seconds: 1));
    return now;
  }
}

final t0 = DateTime.utc(2030, 1, 1, 8);

/// Deterministic UUID-shaped ids: `00000000-0000-4000-8000-<n>`.
String fakeId(int n) =>
    '00000000-0000-4000-8000-${n.toRadixString(16).padLeft(12, '0')}';

PaymentSource fakeSource(
  int n, {
  String? nickname,
  PaymentSourceKind kind = PaymentSourceKind.card,
  bool joint = false,
  String? fundingSourceId,
  DateTime? retiredAt,
}) => PaymentSource(
  id: fakeId(n),
  createdAt: t0,
  updatedAt: t0,
  nickname: nickname ?? 'test-source-$n',
  kind: kind,
  joint: joint,
  fundingSourceId: fundingSourceId,
  spendeeWalletId: 'wallet-test-1',
  retiredAt: retiredAt,
);

EntryRecord fakeEntry(
  int n, {
  String batchId = 'batch-test-1',
  EntryStatus status = EntryStatus.pending,
  EntryType type = EntryType.expense,
  int amount = -12345,
  String date = '2030-01-15',
  String? time = '12:30',
  String? paymentSourceId,
  bool? jointOverride,
  String? transactionId,
}) => EntryRecord(
  id: fakeId(1000 + n),
  createdAt: t0.add(Duration(minutes: n)),
  updatedAt: t0.add(Duration(minutes: n)),
  status: status,
  spendeeUserId: 'user-test-1',
  batchId: batchId,
  spendeeWalletId: 'wallet-test-1',
  spendeeTransactionId: transactionId ?? 'tx-test-$n',
  type: type,
  amount: amount,
  currency: 'CZK',
  date: date,
  time: time,
  payee: 'Example Shop $n',
  note: 'test note $n',
  spendeeCategoryId: 'category-test-1',
  categoryName: 'Test Category',
  walletName: 'Test Wallet',
  paymentSourceId: paymentSourceId,
  jointOverride: jointOverride,
);

Attachment fakeAttachment(int n) => Attachment(
  id: fakeId(5000 + n),
  createdAt: t0,
  updatedAt: t0,
  sha256: n.toRadixString(16).padLeft(64, 'a'),
  mediaType: 'image/jpeg',
  sizeBytes: 1000 + n,
  originalName: 'test-$n.jpg',
);

/// A transfer record from `wallet-test-1` to `wallet-test-2`.
EntryRecord fakeTransfer(
  int n, {
  String batchId = 'batch-test-1',
  EntryStatus status = EntryStatus.pending,
  int amount = 200000,
  String? paymentSourceId,
}) => EntryRecord(
  id: fakeId(1000 + n),
  createdAt: t0.add(Duration(minutes: n)),
  updatedAt: t0.add(Duration(minutes: n)),
  status: status,
  spendeeUserId: 'user-test-1',
  batchId: batchId,
  spendeeWalletId: 'wallet-test-1',
  spendeeTransactionId: 'tx-test-$n-out',
  type: EntryType.transfer,
  amount: amount,
  currency: 'CZK',
  date: '2030-01-15',
  time: '10:15',
  note: 'test transfer $n',
  walletName: 'Test Wallet',
  paymentSourceId: paymentSourceId,
  transferWalletId: 'wallet-test-2',
  transferTransactionId: 'tx-test-$n-in',
  transferWalletName: 'Test Cash',
);

/// [e] with ADR-0018 fields replaced (the model's copyWith keeps them).
EntryRecord withExtras(
  EntryRecord e, {
  String? originalCurrency,
  int? originalAmount,
  String? exchangeRate,
  int? paidAmount,
  String? settlementSourceId,
  String? spendeeCategoryId,
  String? payee,
}) => EntryRecord(
  id: e.id,
  createdAt: e.createdAt,
  updatedAt: e.updatedAt,
  deletedAt: e.deletedAt,
  status: e.status,
  spendeeUserId: e.spendeeUserId,
  batchId: e.batchId,
  spendeeWalletId: e.spendeeWalletId,
  spendeeTransactionId: e.spendeeTransactionId,
  type: e.type,
  amount: e.amount,
  currency: e.currency,
  date: e.date,
  time: e.time,
  payee: payee ?? e.payee,
  note: e.note,
  spendeeCategoryId: spendeeCategoryId ?? e.spendeeCategoryId,
  categoryName: e.categoryName,
  walletName: e.walletName,
  paymentSourceId: e.paymentSourceId,
  jointOverride: e.jointOverride,
  transferWalletId: e.transferWalletId,
  transferTransactionId: e.transferTransactionId,
  transferWalletName: e.transferWalletName,
  originalCurrency: originalCurrency,
  originalAmount: originalAmount,
  exchangeRate: exchangeRate,
  paidAmount: paidAmount,
  settlementSourceId: settlementSourceId,
);
