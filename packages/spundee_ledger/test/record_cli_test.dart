// Tests of the `record` commands against the in-memory record store.
// Made-up data only: no real accounts, amounts, payees or receipts.

import 'package:spundee_records/spundee_records.dart';
import 'package:test/test.dart';

import 'harness.dart';

final _t0 = DateTime.utc(2030, 1, 1, 8);

String _id(int n) =>
    '00000000-0000-4000-8000-${n.toRadixString(16).padLeft(12, '0')}';

final _card = _id(1);
final _joint = _id(2);
final _retired = _id(3);

PaymentSource _source(
  String id,
  String nickname, {
  bool joint = false,
  DateTime? retiredAt,
}) => PaymentSource(
  id: id,
  createdAt: _t0,
  updatedAt: _t0,
  nickname: nickname,
  kind: PaymentSourceKind.card,
  joint: joint,
  retiredAt: retiredAt,
);

EntryRecord _entry(
  int n, {
  String batch = 'batch-test-1',
  String date = '2030-01-15',
  String? time = '12:30',
  int amount = -12345,
  EntryStatus status = EntryStatus.committed,
  String? source,
  bool? jointOverride,
  String? payee,
}) => EntryRecord(
  id: _id(100 + n),
  createdAt: _t0.add(Duration(minutes: n)),
  updatedAt: _t0.add(Duration(minutes: n)),
  status: status,
  spendeeUserId: 'user-test-1',
  batchId: batch,
  spendeeWalletId: 'wallet-test-1',
  spendeeTransactionId: 'tx-test-$n',
  type: amount < 0 ? EntryType.expense : EntryType.income,
  amount: amount,
  currency: 'CZK',
  date: date,
  time: time,
  payee: payee,
  note: 'test note $n',
  spendeeCategoryId: 'category-test-1',
  categoryName: 'Test Category',
  walletName: 'Test Wallet',
  paymentSourceId: source,
  jointOverride: jointOverride,
);

/// A harness with three sources and five records:
/// 1 card, 2 joint source, 3 card marked joint, 4 joint source marked
/// personal, 5 no source (another batch, another month, income).
Future<Harness> _seeded() async {
  final h = Harness();
  final s = h.records;
  await s.addPaymentSource(_source(_card, 'test-card'));
  await s.addPaymentSource(_source(_joint, 'test-joint', joint: true));
  await s.addPaymentSource(
    _source(_retired, 'old-card', retiredAt: _t0.add(const Duration(days: 1))),
  );
  await s.addEntries([
    _entry(1, source: _card, payee: 'Example Shop'),
    _entry(2, source: _joint, time: '09:00'),
    _entry(3, source: _card, jointOverride: true, date: '2030-01-16'),
    _entry(4, source: _joint, jointOverride: false, date: '2030-01-16'),
  ]);
  await s.addEntries([
    _entry(5, batch: 'batch-test-2', date: '2030-02-03', amount: 50000),
  ]);
  return h;
}

List<String> _txs(Map<String, Object?> out) => [
  for (final r in listOf(out, 'records')) r['transaction']! as String,
];

void main() {
  test('other commands do not open the record store', () async {
    final h = Harness();
    await h.run(['batches']);
    await h.run(['help']);
    expect(h.recordsOpened, 0);
  });

  test('usage text lists the record commands', () async {
    final (_, out) = await Harness().run(['help']);
    expect(out['usage'], contains('record update'));
  });

  test('record needs a known subcommand', () async {
    final h = Harness();
    var (code, out) = await h.run(['record']);
    expect(code, 2);
    expect(errorOf(out)['code'], 'usage');
    (code, out) = await h.run(['record', 'frobnicate']);
    expect(code, 2);
  });

  test('store errors keep their code', () async {
    final h = Harness()
      ..recordsError = const RecordStoreException(
        RecordStoreErrors.schemaTooNew,
        'made-up schema error',
      );
    final (code, out) = await h.run(['record', 'list', '--batch', 'b1']);
    expect(code, 1);
    expect(errorOf(out)['code'], 'schema_too_new');
  });

  group('record list', () {
    test('lists a date range in order, with sources and joint', () async {
      final h = await _seeded();
      final (code, out) = await h.run([
        'record',
        'list',
        '--from',
        '2030-01-01',
        '--to',
        '2030-01-31',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['store'], 'memory:records');
      expect(out['count'], 4);
      expect(_txs(out), ['tx-test-2', 'tx-test-1', 'tx-test-3', 'tx-test-4']);
      final first = listOf(out, 'records')[1];
      expect(first, containsPair('id', _id(101)));
      expect(first, containsPair('amount', '-123.45'));
      expect(first, containsPair('currency', 'CZK'));
      expect(first, containsPair('batch', 'batch-test-1'));
      expect(first, containsPair('account', 'user-test-1'));
      expect(first, containsPair('payee', 'Example Shop'));
      expect(first['paymentSource'], {
        'id': _card,
        'nickname': 'test-card',
        'kind': 'card',
        'joint': false,
        'active': true,
      });
      expect(first['jointOverride'], isNull);
      expect(first['joint'], isFalse);
      expect(first.containsKey('deletedAt'), isFalse);
    });

    test('needs a range or a batch', () async {
      final h = await _seeded();
      var (code, out) = await h.run(['record', 'list']);
      expect(code, 2);
      (code, out) = await h.run(['record', 'list', '--from', '2030-01-01']);
      expect(code, 2);
      (code, out) = await h.run([
        'record',
        'list',
        '--from',
        '2030-02-01',
        '--to',
        '2030-01-01',
      ]);
      expect(errorOf(out)['code'], 'invalid_range');
      (code, out) = await h.run([
        'record',
        'list',
        '--from',
        '2030-13-01',
        '--to',
        '2030-12-31',
      ]);
      expect(errorOf(out)['code'], 'invalid_date');
    });

    test('--joint keeps joint records, following the override', () async {
      final h = await _seeded();
      final (_, out) = await h.run([
        'record',
        'list',
        '--from',
        '2030-01-01',
        '--to',
        '2030-12-31',
        '--joint',
      ]);
      expect(_txs(out), ['tx-test-2', 'tx-test-3']);
      expect(out['joint'], isTrue);
    });

    test('--source takes an id or a nickname', () async {
      final h = await _seeded();
      for (final ref in [_card, 'TEST-card']) {
        final (code, out) = await h.run([
          'record',
          'list',
          '--batch',
          'batch-test-1',
          '--source',
          ref,
        ]);
        expect(code, 0, reason: h.lines.single);
        expect(_txs(out), ['tx-test-1', 'tx-test-3']);
        expect(out['source'], _card);
      }
    });

    test('--source finds a retired source by nickname', () async {
      final h = await _seeded();
      final (code, out) = await h.run([
        'record',
        'list',
        '--batch',
        'batch-test-1',
        '--source',
        'old-card',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['count'], 0);
    });

    test('unknown source', () async {
      final h = await _seeded();
      final (code, out) = await h.run([
        'record',
        'list',
        '--batch',
        'batch-test-1',
        '--source',
        'no-such-source',
      ]);
      expect(code, 1);
      expect(errorOf(out)['code'], 'unknown_payment_source');
    });

    test('--batch and --status filter', () async {
      final h = await _seeded();
      var (_, out) = await h.run(['record', 'list', '--batch', 'batch-test-2']);
      expect(_txs(out), ['tx-test-5']);
      expect(listOf(out, 'records').single['amount'], '500');
      expect(listOf(out, 'records').single['type'], 'income');
      (_, out) = await h.run([
        'record',
        'list',
        '--batch',
        'batch-test-1',
        '--status',
        'pending',
      ]);
      expect(out['count'], 0);
      final (code, _) = await h.run([
        'record',
        'list',
        '--batch',
        'b1',
        '--status',
        'lost',
      ]);
      expect(code, 2);
    });

    test('invalid batch id', () async {
      final h = await _seeded();
      final (_, out) = await h.run(['record', 'list', '--batch', '../x']);
      expect(errorOf(out)['code'], 'invalid_batch');
    });

    test('deleted records only with --deleted', () async {
      final h = await _seeded();
      await h.records.deleteEntry(_id(101));
      var (_, out) = await h.run(['record', 'list', '--batch', 'batch-test-1']);
      expect(_txs(out), isNot(contains('tx-test-1')));
      (_, out) = await h.run([
        'record',
        'list',
        '--batch',
        'batch-test-1',
        '--deleted',
      ]);
      final deleted = listOf(
        out,
        'records',
      ).singleWhere((r) => r['transaction'] == 'tx-test-1');
      expect(deleted['deletedAt'], '2030-02-01T10:00:00.000Z');
    });
  });

  group('record show', () {
    test('by record id or Spendee transaction id', () async {
      final h = await _seeded();
      for (final selector in [
        ['--id', _id(103)],
        ['--transaction', 'tx-test-3'],
      ]) {
        final (code, out) = await h.run(['record', 'show', ...selector]);
        expect(code, 0, reason: h.lines.single);
        final record = out['record']! as Map;
        expect(record['id'], _id(103));
        expect(record['jointOverride'], isTrue);
        expect(record['joint'], isTrue);
        expect(record['attachments'], isEmpty);
      }
    });

    test('lists linked attachments without paths or content', () async {
      final h = await _seeded();
      await h.records.addAttachment(
        Attachment(
          id: _id(900),
          createdAt: _t0,
          updatedAt: _t0,
          sha256: 'ab' * 32,
          mediaType: 'image/jpeg',
          sizeBytes: 1234,
          originalName: 'receipt-test.jpg',
        ),
      );
      await h.records.linkAttachment(_id(101), _id(900));
      final (_, out) = await h.run(['record', 'show', '--id', _id(101)]);
      expect((out['record']! as Map)['attachments'], [
        {
          'id': _id(900),
          'sha256': 'ab' * 32,
          'mediaType': 'image/jpeg',
          'sizeBytes': 1234,
          'originalName': 'receipt-test.jpg',
        },
      ]);
    });

    test('needs exactly one selector', () async {
      final h = await _seeded();
      var (code, _) = await h.run(['record', 'show']);
      expect(code, 2);
      (code, _) = await h.run([
        'record',
        'show',
        '--id',
        _id(101),
        '--transaction',
        'tx-test-1',
      ]);
      expect(code, 2);
    });

    test('unknown record', () async {
      final h = await _seeded();
      for (final selector in [
        ['--id', _id(199)],
        ['--transaction', 'tx-test-99'],
      ]) {
        final (code, out) = await h.run(['record', 'show', ...selector]);
        expect(code, 1);
        expect(errorOf(out)['code'], 'unknown_record');
      }
    });

    test('shows a deleted record', () async {
      final h = await _seeded();
      await h.records.deleteEntry(_id(101));
      final (code, out) = await h.run([
        'record',
        'show',
        '--transaction',
        'tx-test-1',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect((out['record']! as Map)['deletedAt'], isNotNull);
    });
  });

  group('record update', () {
    test('sets source, joint override and payee', () async {
      final h = await _seeded();
      final (code, out) = await h.run([
        'record',
        'update',
        '--transaction',
        'tx-test-1',
        '--source',
        'test-joint',
        '--joint',
        'no',
        '--payee',
        '  Kavárna Test  ',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['dryRun'], isFalse);
      expect((out['before']! as Map)['payee'], 'Example Shop');
      final record = out['record']! as Map;
      expect((record['paymentSource']! as Map)['id'], _joint);
      expect(record['jointOverride'], isFalse);
      expect(record['joint'], isFalse);
      expect(record['payee'], 'Kavárna Test');
      // Non-ASCII is escaped on stdout (backslash, u00e1).
      expect(h.lines.single, contains('Kav${r'\'}u00e1rna'));
      final stored = (await h.records.entry(_id(101)))!;
      expect(stored.paymentSourceId, _joint);
      expect(stored.jointOverride, isFalse);
      expect(stored.payee, 'Kavárna Test');
      expect(stored.updatedAt, DateTime.utc(2030, 2, 1, 10));
    });

    test('clears source, override and payee', () async {
      final h = await _seeded();
      final (code, out) = await h.run([
        'record',
        'update',
        '--id',
        _id(103),
        '--no-source',
        '--joint',
        'auto',
        '--no-payee',
      ]);
      expect(code, 0, reason: h.lines.single);
      final record = out['record']! as Map;
      expect(record['paymentSource'], isNull);
      expect(record['jointOverride'], isNull);
      expect(record['joint'], isFalse);
      expect(record.containsKey('payee'), isFalse);
      final stored = (await h.records.entry(_id(103)))!;
      expect(stored.paymentSourceId, isNull);
      expect(stored.jointOverride, isNull);
    });

    test('--dry-run changes nothing', () async {
      final h = await _seeded();
      final before = await h.records.entry(_id(101));
      final (code, out) = await h.run([
        'record',
        'update',
        '--id',
        _id(101),
        '--joint',
        'yes',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['dryRun'], isTrue);
      expect((out['record']! as Map)['joint'], isTrue);
      expect(await h.records.entry(_id(101)), before);
    });

    test('refuses a retired source', () async {
      final h = await _seeded();
      final (code, out) = await h.run([
        'record',
        'update',
        '--id',
        _id(101),
        '--source',
        'old-card',
      ]);
      expect(code, 1);
      expect(errorOf(out)['code'], 'payment_source_inactive');
      expect((await h.records.entry(_id(101)))!.paymentSourceId, _card);
    });

    test('needs a change and consistent flags', () async {
      final h = await _seeded();
      for (final extra in [
        <String>[],
        ['--source', 'test-card', '--no-source'],
        ['--payee', 'x', '--no-payee'],
        ['--joint', 'maybe'],
      ]) {
        final (code, out) = await h.run([
          'record',
          'update',
          '--id',
          _id(101),
          ...extra,
        ]);
        expect(code, 2, reason: '$extra');
        expect(errorOf(out)['code'], 'usage');
      }
      final (code, out) = await h.run([
        'record',
        'update',
        '--id',
        _id(101),
        '--payee',
        '  ',
      ]);
      expect(code, 1);
      expect(errorOf(out)['code'], 'invalid_input');
    });

    test('refuses a deleted record', () async {
      final h = await _seeded();
      await h.records.deleteEntry(_id(101));
      final (code, out) = await h.run([
        'record',
        'update',
        '--id',
        _id(101),
        '--joint',
        'yes',
      ]);
      expect(code, 1);
      expect(errorOf(out)['code'], 'record_deleted');
    });
  });

  group('record delete', () {
    test('soft-deletes one record', () async {
      final h = await _seeded();
      final (code, out) = await h.run([
        'record',
        'delete',
        '--transaction',
        'tx-test-2',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['dryRun'], isFalse);
      expect((out['deleted']! as Map)['deletedAt'], '2030-02-01T10:00:00.000Z');
      final stored = (await h.records.entry(_id(102)))!;
      expect(stored.isDeleted, isTrue);
      expect(stored.status, EntryStatus.committed);
      final (again, err) = await h.run(['record', 'delete', '--id', _id(102)]);
      expect(again, 1);
      expect(errorOf(err)['code'], 'record_deleted');
    });

    test('--dry-run deletes nothing', () async {
      final h = await _seeded();
      final (code, out) = await h.run([
        'record',
        'delete',
        '--id',
        _id(102),
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['dryRun'], isTrue);
      expect((await h.records.entry(_id(102)))!.isDeleted, isFalse);
    });
  });
}
