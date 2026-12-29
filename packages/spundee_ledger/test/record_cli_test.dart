// Tests of the `record` commands against the in-memory record store.
// Made-up data only: no real accounts, amounts, payees or receipts.

import 'dart:io';

import 'package:spundee_records/sqlite.dart';
import 'package:test/test.dart';

import 'harness.dart';

final _t0 = DateTime.utc(2030, 1, 1, 8);

String _id(int n) =>
    '00000000-0000-4000-8000-${n.toRadixString(16).padLeft(12, '0')}';

final _card = _id(1);
final _joint = _id(2);
final _retired = _id(3);
final _app = _id(4);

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
Future<Harness> _seeded({AttachmentFiles? attachments}) async {
  final h = Harness(attachments: attachments);
  final s = h.records;
  await s.addPaymentSource(_source(_card, 'test-card'));
  await s.addPaymentSource(_source(_joint, 'test-joint', joint: true));
  await s.addPaymentSource(
    _source(_retired, 'old-card', retiredAt: _t0.add(const Duration(days: 1))),
  );
  await s.addPaymentSource(
    PaymentSource(
      id: _app,
      createdAt: _t0,
      updatedAt: _t0,
      nickname: 'test-app',
      kind: PaymentSourceKind.other,
      joint: false,
    ),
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

  test('store not_found becomes record_not_found', () async {
    final h = Harness()
      ..recordsError = const RecordStoreException(
        RecordStoreErrors.notFound,
        'made-up missing reference',
      );
    final (code, out) = await h.run(['record', 'list', '--batch', 'b1']);
    expect(code, 1);
    expect(errorOf(out)['code'], 'record_not_found');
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

    test('lists linked attachments with stored path, no content', () async {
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
          'path': 'test:${'ab' * 32}',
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

    group('foreign currency and shared-expense fields', () {
      Future<(int, Map<String, Object?>)> update(
        Harness h,
        List<String> extra, {
        int n = 1,
      }) => h.run(['record', 'update', '--id', _id(100 + n), ...extra]);

      test('sets and clears the original currency together', () async {
        final h = await _seeded();
        var (code, out) = await update(h, [
          '--original-currency',
          'eur',
          '--original-amount',
          '10,50',
          '--exchange-rate',
          '25,1',
        ]);
        expect(code, 0, reason: h.lines.last);
        var stored = (await h.records.entry(_id(101)))!;
        expect(stored.originalCurrency, 'EUR');
        expect(stored.originalAmount, -1050);
        expect(stored.exchangeRate, '25.1');
        expect((out['before']! as Map).containsKey('original'), isFalse);
        expect(
          ((out['record']! as Map)['original']! as Map)['currency'],
          'EUR',
        );
        // Income keeps a positive sign.
        (code, out) = await update(h, [
          '--original-currency',
          'USD',
          '--original-amount',
          '2',
          '--exchange-rate',
          '24',
        ], n: 5);
        expect(code, 0, reason: h.lines.last);
        expect((await h.records.entry(_id(105)))!.originalAmount, 200);
        (code, out) = await update(h, ['--no-original']);
        expect(code, 0, reason: h.lines.last);
        stored = (await h.records.entry(_id(101)))!;
        expect(stored.originalCurrency, isNull);
        expect(stored.originalAmount, isNull);
        expect(stored.exchangeRate, isNull);
      });

      test('uses the minor digits of the original currency', () async {
        final h = await _seeded();
        final (code, _) = await update(h, [
          '--original-currency',
          'JPY',
          '--original-amount',
          '1200',
          '--exchange-rate',
          '0.17',
        ]);
        expect(code, 0, reason: h.lines.last);
        expect((await h.records.entry(_id(101)))!.originalAmount, -1200);
      });

      test('sets and clears paid amount with settlement source', () async {
        final h = await _seeded();
        var (code, out) = await update(h, [
          '--paid-amount',
          '200',
          '--settlement-source',
          'test-app',
        ]);
        expect(code, 0, reason: h.lines.last);
        var stored = (await h.records.entry(_id(101)))!;
        expect(stored.paidAmount, -20000);
        expect(stored.settlementSourceId, _app);
        expect(
          ((out['record']! as Map)['settlementSource']! as Map)['nickname'],
          'test-app',
        );
        (code, out) = await update(h, ['--no-paid']);
        expect(code, 0, reason: h.lines.last);
        stored = (await h.records.entry(_id(101)))!;
        expect(stored.paidAmount, isNull);
        expect(stored.settlementSourceId, isNull);
      });

      test('--dry-run changes nothing', () async {
        final h = await _seeded();
        final (code, out) = await update(h, [
          '--paid-amount',
          '200',
          '--settlement-source',
          'test-app',
          '--dry-run',
        ]);
        expect(code, 0, reason: h.lines.last);
        expect(out['dryRun'], isTrue);
        expect((out['record']! as Map)['paidAmount'], isNotNull);
        expect((await h.records.entry(_id(101)))!.paidAmount, isNull);
      });

      test('applies the create rules', () async {
        final h = await _seeded();
        Future<void> fails(
          List<String> extra,
          String errorCode, {
          int n = 1,
          int exit = 1,
        }) async {
          final (code, out) = await update(h, extra, n: n);
          expect(code, exit, reason: '$extra');
          expect(errorOf(out)['code'], errorCode, reason: '$extra');
        }

        await fails(['--original-currency', 'EUR'], 'missing_field');
        await fails([
          '--original-currency',
          'EUR',
          '--original-amount',
          '1',
        ], 'missing_field');
        await fails(['--paid-amount', '200'], 'missing_field');
        await fails(['--settlement-source', 'test-app'], 'missing_field');
        await fails([
          '--original-currency',
          'EU',
          '--original-amount',
          '1',
          '--exchange-rate',
          '2',
        ], 'invalid_input');
        await fails([
          '--original-currency',
          'EUR',
          '--original-amount',
          '-1',
          '--exchange-rate',
          '2',
        ], 'invalid_amount');
        await fails([
          '--original-currency',
          'EUR',
          '--original-amount',
          '1',
          '--exchange-rate',
          '0',
        ], 'invalid_record');
        // Same as the wallet currency.
        await fails([
          '--original-currency',
          'CZK',
          '--original-amount',
          '1',
          '--exchange-rate',
          '2',
        ], 'invalid_record');
        await fails([
          '--paid-amount',
          '200',
          '--settlement-source',
          'test-card',
        ], 'invalid_settlement_source');
        await fails([
          '--paid-amount',
          '200',
          '--settlement-source',
          'nope',
        ], 'unknown_payment_source');
        // Not larger than the amount (123,45).
        await fails([
          '--paid-amount',
          '100',
          '--settlement-source',
          'test-app',
        ], 'invalid_record');
        // Income has no paid amount.
        await fails(
          ['--paid-amount', '700', '--settlement-source', 'test-app'],
          'invalid_input',
          n: 5,
        );
        await fails(
          ['--no-original', '--original-currency', 'EUR'],
          'usage',
          exit: 2,
        );
        await fails(['--no-paid', '--paid-amount', '1'], 'usage', exit: 2);
        // Settlement source must differ from the payment source.
        await update(h, ['--source', 'test-app']);
        await fails([
          '--paid-amount',
          '200',
          '--settlement-source',
          'test-app',
        ], 'invalid_record');
        final stored = (await h.records.entry(_id(101)))!;
        expect(stored.originalCurrency, isNull);
        expect(stored.paidAmount, isNull);
      });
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

  group('record attach and detach', () {
    late Directory temp;
    late RecordsLocation location;
    late Harness h;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('spundee_record_cli_test');
      location = RecordsLocation('${temp.path}${Platform.pathSeparator}home');
      h = await _seeded(attachments: DirectoryAttachmentFiles(location));
    });

    tearDown(() => temp.deleteSync(recursive: true));

    /// A made-up upload: an image signature plus filler, not a real photo.
    String upload(String name, {String filler = 'made-up', bool png = false}) {
      final path = '${temp.path}${Platform.pathSeparator}$name';
      File(path).writeAsBytesSync([
        if (png) ...[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
        ] else ...[
          0xFF,
          0xD8,
          0xFF,
          0xE0,
        ],
        ...filler.codeUnits,
      ]);
      return path;
    }

    List<Map<String, Object?>> shown(Map<String, Object?> out) => [
      for (final a in (out['record']! as Map)['attachments']! as List)
        (a as Map).cast<String, Object?>(),
    ];

    bool nothingStored() =>
        !Directory(location.attachmentsDirectory).existsSync();

    test('copies the file, links it and shows it', () async {
      final source = upload('a1b2c3d4-image.jpg');
      final (code, out) = await h.run([
        'record',
        'attach',
        '--id',
        _id(101),
        '--file',
        source,
      ]);
      expect(code, 0, reason: '$out');
      expect(out['dryRun'], isFalse);
      expect(out['record'], _id(101));
      expect(out['transaction'], 'tx-test-1');
      final attached = listOf(out, 'attached').single;
      expect(attached['attachment'], 'new');
      expect(attached['link'], 'new');
      expect(attached['mediaType'], 'image/jpeg');
      expect(attached['originalName'], 'a1b2c3d4-image.jpg');
      final path = attached['path']! as String;
      expect(path, startsWith(location.attachmentsDirectory));
      expect(path, endsWith('${attached['sha256']}.jpg'));
      expect(File(path).readAsBytesSync(), File(source).readAsBytesSync());

      // The transient source can disappear; the record keeps its copy.
      File(source).deleteSync();
      final (_, show) = await h.run(['record', 'show', '--id', _id(101)]);
      expect(shown(show), [
        {
          'id': attached['id'],
          'sha256': attached['sha256'],
          'mediaType': 'image/jpeg',
          'sizeBytes': attached['sizeBytes'],
          'originalName': 'a1b2c3d4-image.jpg',
          'path': path,
        },
      ]);
      expect(File(path).existsSync(), isTrue);
    });

    test('a photo shared by split transactions is stored once', () async {
      final (_, first) = await h.run([
        'record',
        'attach',
        '--transaction',
        'tx-test-1',
        '--file',
        upload('1.jpg'),
      ]);
      final (_, second) = await h.run([
        'record',
        'attach',
        '--transaction',
        'tx-test-2',
        '--file',
        upload('2.jpg'),
      ]);
      final a = listOf(first, 'attached').single;
      final b = listOf(second, 'attached').single;
      expect(b['attachment'], 'existing');
      expect(b['link'], 'new');
      expect(b['id'], a['id']);
      expect(b['path'], a['path']);
      final stored = Directory(location.attachmentsDirectory)
          .listSync(recursive: true)
          .whereType<File>();
      expect(stored, hasLength(1));

      // Attaching the same photo again changes nothing.
      final (_, again) = await h.run([
        'record',
        'attach',
        '--id',
        _id(101),
        '--file',
        upload('3.jpg'),
      ]);
      expect(listOf(again, 'attached').single['link'], 'existing');
      final (_, show) = await h.run(['record', 'show', '--id', _id(101)]);
      expect(shown(show), hasLength(1));
    });

    test('several files in one call', () async {
      final (code, out) = await h.run([
        'record',
        'attach',
        '--id',
        _id(101),
        '--file',
        upload('page1.jpg', filler: 'page 1'),
        '--file',
        upload('page2.png', png: true),
      ]);
      expect(code, 0);
      expect(
        [for (final a in listOf(out, 'attached')) a['mediaType']],
        ['image/jpeg', 'image/png'],
      );
      final (_, show) = await h.run(['record', 'show', '--id', _id(101)]);
      expect(shown(show), hasLength(2));
    });

    test('a later failure reports the files attached before it', () async {
      h = await _seeded(
        attachments: _FailingCopy(DirectoryAttachmentFiles(location), 2),
      );
      final second = upload('page2.png', png: true);
      final (code, out) = await h.run([
        'record',
        'attach',
        '--id',
        _id(101),
        '--file',
        upload('page1.jpg', filler: 'page 1'),
        '--file',
        second,
      ]);
      expect(code, 1);
      final error = errorOf(out);
      expect(error['code'], 'attachment_write_failed');
      final details = (error['details']! as Map).cast<String, Object?>();
      expect(details['failedFile'], second);
      final attached = [
        for (final a in details['attached']! as List)
          (a as Map).cast<String, Object?>(),
      ];
      expect([for (final a in attached) a['mediaType']], ['image/jpeg']);
      expect(attached.single['link'], 'new');
      final (_, show) = await h.run(['record', 'show', '--id', _id(101)]);
      expect([for (final a in shown(show)) a['id']], [attached.single['id']]);
    });

    test('--dry-run checks and copies nothing', () async {
      final (code, out) = await h.run([
        'record',
        'attach',
        '--id',
        _id(101),
        '--file',
        upload('a.jpg'),
        '--dry-run',
      ]);
      expect(code, 0);
      expect(out['dryRun'], isTrue);
      final attached = listOf(out, 'attached').single;
      expect(attached['id'], isNull);
      expect(attached['attachment'], 'new');
      expect(attached['link'], 'new');
      expect(attached['path'], endsWith('.jpg'));
      expect(nothingStored(), isTrue);
      expect(await h.records.attachmentsOf(_id(101)), isEmpty);
    });

    test('type, size and missing file errors store nothing', () async {
      final text = '${temp.path}${Platform.pathSeparator}note.jpg';
      File(text).writeAsStringSync('not an image');
      final big = '${temp.path}${Platform.pathSeparator}big.jpg';
      File(big).writeAsBytesSync([
        0xFF,
        0xD8,
        0xFF,
        ...List.filled(maxAttachmentBytes, 0),
      ]);
      final missing = '${temp.path}${Platform.pathSeparator}gone.jpg';
      for (final (path, expected) in [
        (text, 'attachment_type_unsupported'),
        (big, 'attachment_too_large'),
        (missing, 'attachment_not_found'),
      ]) {
        final (code, out) = await h.run([
          'record',
          'attach',
          '--id',
          _id(101),
          // A good file first: a bad one later still stores nothing.
          '--file',
          upload('good.jpg'),
          '--file',
          path,
        ]);
        expect(code, 1);
        expect(errorOf(out)['code'], expected);
      }
      expect(nothingStored(), isTrue);
      expect(await h.records.attachmentsOf(_id(101)), isEmpty);
    });

    test('attach needs a file and a live record', () async {
      var (code, out) = await h.run(['record', 'attach', '--id', _id(101)]);
      expect(code, 2);
      expect(errorOf(out)['code'], 'usage');
      await h.records.deleteEntry(_id(102));
      (code, out) = await h.run([
        'record',
        'attach',
        '--id',
        _id(102),
        '--file',
        upload('a.jpg'),
      ]);
      expect(code, 1);
      expect(errorOf(out)['code'], 'record_deleted');
      expect(nothingStored(), isTrue);
    });

    test('detach by id or hash unlinks only that record', () async {
      final file = upload('a.jpg');
      final (_, out) = await h.run([
        'record',
        'attach',
        '--id',
        _id(101),
        '--file',
        file,
      ]);
      await h.run(['record', 'attach', '--id', _id(102), '--file', file]);
      final attached = listOf(out, 'attached').single;

      var (code, detach) = await h.run([
        'record',
        'detach',
        '--id',
        _id(101),
        '--attachment',
        attached['sha256']! as String,
        '--dry-run',
      ]);
      expect(code, 0);
      expect(detach['dryRun'], isTrue);
      expect(await h.records.attachmentsOf(_id(101)), hasLength(1));

      (code, detach) = await h.run([
        'record',
        'detach',
        '--transaction',
        'tx-test-1',
        '--attachment',
        attached['id']! as String,
      ]);
      expect(code, 0);
      expect(detach['dryRun'], isFalse);
      expect((detach['detached']! as Map)['id'], attached['id']);
      expect(await h.records.attachmentsOf(_id(101)), isEmpty);
      // The other record and the stored file stay.
      expect(await h.records.attachmentsOf(_id(102)), hasLength(1));
      expect(File(attached['path']! as String).existsSync(), isTrue);

      (code, detach) = await h.run([
        'record',
        'detach',
        '--id',
        _id(101),
        '--attachment',
        attached['id']! as String,
      ]);
      expect(code, 1);
      expect(errorOf(detach)['code'], 'attachment_not_linked');
    });

    test('detach needs --attachment', () async {
      final (code, out) = await h.run(['record', 'detach', '--id', _id(101)]);
      expect(code, 2);
      expect(errorOf(out)['code'], 'usage');
    });
  });
}

/// Attachment files whose [failAt]-th `copyIn` (1-based) fails like a full
/// disk; the other calls go to [inner].
class _FailingCopy implements AttachmentFiles {
  _FailingCopy(this.inner, this.failAt);

  final AttachmentFiles inner;
  final int failAt;
  var _calls = 0;

  @override
  Future<AttachmentFile> inspect(String sourcePath) =>
      inner.inspect(sourcePath);

  @override
  Future<CopiedAttachmentFile> copyIn(String sourcePath) {
    if (++_calls == failAt) {
      throw const RecordStoreException(
        AttachmentErrors.writeFailed,
        'Made-up write failure.',
      );
    }
    return inner.copyIn(sourcePath);
  }

  @override
  String pathOf(String sha256, String mediaType) =>
      inner.pathOf(sha256, mediaType);
}
