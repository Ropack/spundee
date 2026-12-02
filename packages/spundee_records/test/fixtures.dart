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
