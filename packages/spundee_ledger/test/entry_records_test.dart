// Recording entries in the record store on create, undo-batch and delete,
// and `record repair` (ADR-0011, ADR-0019), against the fake Spendee backend
// and the in-memory record store. Made-up data only.

import 'dart:convert';
import 'dart:io';

import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:spundee_records/sqlite.dart';
import 'package:test/test.dart';

import 'fake_spendee.dart';
import 'harness.dart';

final _t0 = DateTime.utc(2030, 1, 1, 8);

String _id(int n) =>
    '00000000-0000-4000-8000-${n.toRadixString(16).padLeft(12, '0')}';

final _card = _id(1);
final _app = _id(2);
final _retired = _id(3);
final _jointAccount = _id(4);

PaymentSource _source(
  String id,
  String nickname, {
  PaymentSourceKind kind = PaymentSourceKind.card,
  bool joint = false,
  DateTime? retiredAt,
}) => PaymentSource(
  id: id,
  createdAt: _t0,
  updatedAt: _t0,
  nickname: nickname,
  kind: kind,
  joint: joint,
  retiredAt: retiredAt,
);

Future<Harness> _harness({AttachmentFiles? attachments}) async {
  final h = Harness(attachments: attachments);
  await h.records.addPaymentSource(_source(_card, 'test-card'));
  await h.records.addPaymentSource(
    _source(_app, 'test-app', kind: PaymentSourceKind.other),
  );
  await h.records.addPaymentSource(
    _source(_retired, 'old-card', retiredAt: _t0),
  );
  await h.records.addPaymentSource(
    _source(_jointAccount, 'test-joint', joint: true),
  );
  return h;
}

const _transfer =
    '{"type": "transfer", "from": "Hotovost", "to": "Spořicí", '
    '"amount": 500, "date": "2026-11-30", "time": "10:15", "note": "ATM"}';

String _expense({String amount = '120', String? record}) =>
    '{"wallet": "Hotovost", "category": "cat-food", "amount": $amount, '
    '"date": "2026-11-30", "time": "18:30", "note": "Lunch"'
    '${record == null ? '' : ', "record": $record'}}';

Future<Map<String, Object?>> _create(
  Harness h,
  String json, {
  String batch = 'b1',
  bool dryRun = false,
  int expectCode = 0,
}) async {
  h.files['in.json'] = json;
  final (code, out) = await h.run([
    'create',
    '--file',
    'in.json',
    '--batch',
    batch,
    if (dryRun) '--dry-run',
  ]);
  expect(code, expectCode, reason: h.lines.single);
  return out;
}

/// Makes the documents of the last commit's writes exist in the fake, so a
/// later `find` reads back what `create` wrote.
void _storeLastCommit(FakeSpendee fake) {
  for (final w in fake.commits.last['writes']! as List) {
    final update = (w as Map)['update'] as Map?;
    if (update == null) continue;
    final name = update['name']! as String;
    fake.documents[name] = {'name': name, 'fields': update['fields']};
  }
}

Future<List<EntryRecord>> _all(Harness h) =>
    h.records.entries(const EntryQuery(includeDeleted: true));

void main() {
  group('create', () {
    test('records every transaction and transfer as committed', () async {
      final h = await _harness();
      final out = await _create(
        h,
        '[${_expense(record: '{"paymentSource": "test-card", '
            '"payee": " Example Shop ", "jointOverride": true}')}, '
        '${_expense(amount: '"80,50"')}, $_transfer]',
      );
      final lines = listOf(out, 'transactions');
      expect(lines[0]['record'], {
        'paymentSource': {'id': _card, 'nickname': 'test-card', 'kind': 'card'},
        'jointOverride': true,
        'joint': true,
        'payee': 'Example Shop',
      });
      expect(lines[1].containsKey('record'), isFalse);
      expect(out.containsKey('warnings'), isFalse);

      final records = await _all(h);
      expect(records, hasLength(3));
      expect(records.every((e) => e.status == EntryStatus.committed), isTrue);
      expect(records.every((e) => e.batchId == 'b1'), isTrue);
      final first = records.firstWhere(
        (e) => e.spendeeTransactionId == lines[0]['id'],
      );
      expect(first.type, EntryType.expense);
      expect(first.amount, -12000);
      expect(first.currency, 'CZK');
      expect(first.date, '2026-11-30');
      expect(first.time, '18:30');
      expect(first.note, 'Lunch');
      expect(first.payee, 'Example Shop');
      expect(first.paymentSourceId, _card);
      expect(first.jointOverride, isTrue);
      expect(first.spendeeCategoryId, 'cat-food');
      expect(first.categoryName, 'Jídlo a pití');
      expect(first.walletName, 'Hotovost');
      expect(first.spendeeUserId, 'user-1');

      final from = (lines[2]['from']! as Map).cast<String, Object?>();
      final to = (lines[2]['to']! as Map).cast<String, Object?>();
      final transfer = records.singleWhere((e) => e.isTransfer);
      expect(transfer.spendeeTransactionId, from['id']);
      expect(transfer.spendeeWalletId, 'wallet-cash');
      expect(transfer.transferTransactionId, to['id']);
      expect(transfer.transferWalletId, 'wallet-savings');
      expect(transfer.transferWalletName, 'Spořicí');
      expect(transfer.amount, 50000);
      expect(transfer.spendeeCategoryId, isNull);
      expect(await h.records.isJoint(transfer.id), isFalse);

      // The journal keeps the transactions without the record data.
      final journal = h.journal.records['b1']!;
      expect(journal.transactions.any((t) => t.containsKey('record')), isFalse);
    });

    test('keeps foreign currency and shared-expense fields', () async {
      final h = await _harness();
      final out = await _create(
        h,
        '[${_expense(amount: '"370.35"', record: '{"paymentSource": "test-card", '
            '"originalCurrency": "eur", "originalAmount": 14.74, '
            '"exchangeRate": "25,125", "paidAmount": 740.70, '
            '"settlementSource": "test-app"}')}, '
        '${_expense(amount: '15', record: '{"originalCurrency": "JPY", '
            '"originalAmount": "100", "exchangeRate": 0.15}')}]',
      );
      expect(listOf(out, 'transactions')[0]['record'], {
        'paymentSource': {'id': _card, 'nickname': 'test-card', 'kind': 'card'},
        'jointOverride': null,
        'joint': false,
        'original': {
          'currency': 'EUR',
          'amount': '-14.74',
          'exchangeRate': '25.125',
        },
        'paidAmount': '-740.7',
        'settlementSource': {'id': _app, 'nickname': 'test-app'},
      });
      final records = await _all(h);
      final shared = records.firstWhere((e) => e.paidAmount != null);
      expect(shared.originalCurrency, 'EUR');
      expect(shared.originalAmount, -1474);
      expect(shared.exchangeRate, '25.125');
      expect(shared.paidAmount, -74070);
      expect(shared.settlementSourceId, _app);
      final yen = records.firstWhere((e) => e.originalCurrency == 'JPY');
      expect(yen.originalAmount, -100, reason: 'JPY has no minor unit');
      expect(yen.exchangeRate, '0.15');

      // record show renders them.
      final (code, shown) = await h.run(['record', 'show', '--id', shared.id]);
      expect(code, 0, reason: h.lines.single);
      final record = (shown['record']! as Map).cast<String, Object?>();
      expect(record['original'], {
        'currency': 'EUR',
        'amount': '-14.74',
        'exchangeRate': '25.125',
      });
      expect(record['paidAmount'], '-740.7');
      expect((record['settlementSource']! as Map)['nickname'], 'test-app');
    });

    test('a dry run checks the record data and writes nothing', () async {
      final h = await _harness();
      final out = await _create(
        h,
        '[${_expense(record: '{"paymentSource": "test-joint"}')}, $_transfer]',
        dryRun: true,
      );
      expect(
        (listOf(out, 'transactions')[0]['record']! as Map)['joint'],
        isTrue,
      );
      expect(await _all(h), isEmpty);
      expect(h.journal.records, isEmpty);
      expect(h.fake.commits, isEmpty);
    });

    test('invalid record data is reported per item; nothing is written', () async {
      final h = await _harness();
      final bad = [
        '{"paymentSource": "nobody"}',
        '{"paymentSource": "old-card"}',
        '{"originalCurrency": "EUR", "originalAmount": 5}',
        '{"originalCurrency": "CZK", "originalAmount": 5, "exchangeRate": 1}',
        '{"originalCurrency": "EUR", "originalAmount": 5, '
            '"exchangeRate": "abc"}',
        '{"paidAmount": 150, "settlementSource": "test-app"}',
        '{"paidAmount": 100, "settlementSource": "test-app"}',
        '{"paidAmount": 300, "settlementSource": "test-card"}',
        '{"paidAmount": 300}',
        '{"payee": "  "}',
        '{"jointOverride": "yes"}',
        '{"attachments": "receipt.jpg"}',
        '{"colour": "red"}',
      ];
      final out = await _create(
        h,
        '[${[for (final r in bad) _expense(amount: '"150"', record: r)].join(', ')}, '
        '${_transfer.replaceFirst('}', ', "record": {"payee": "Bank"}}')}, '
        '${_transfer.replaceFirst('}', ', "record": {"jointOverride": false}}')}, '
        '{"wallet": "Hotovost", "category": "cat-salary", "amount": 10, '
        '"date": "2026-11-30", "record": {"paidAmount": 20, '
        '"settlementSource": "test-app"}}, '
        '${_expense(record: '"not an object"')}]',
        expectCode: 1,
      );
      final error = errorOf(out);
      expect(error['code'], 'invalid_input');
      final details = [
        for (final d in error['details']! as List)
          (d as Map).cast<String, Object?>(),
      ];
      // The non-object record fails while parsing, before the records are
      // checked; the others are reported together once parsing passes.
      expect(details.single['index'], bad.length + 3);

      final out2 = await _create(
        h,
        '[${[for (final r in bad) _expense(amount: '"150"', record: r)].join(', ')}, '
        '${_transfer.replaceFirst('}', ', "record": {"payee": "Bank"}}')}, '
        '${_transfer.replaceFirst('}', ', "record": {"jointOverride": false}}')}, '
        '{"wallet": "Hotovost", "category": "cat-salary", "amount": 10, '
        '"date": "2026-11-30", "record": {"paidAmount": 20, '
        '"settlementSource": "test-app"}}]',
        expectCode: 1,
      );
      final codes = {
        for (final d in errorOf(out2)['details']! as List)
          (d as Map)['index']: d['code'],
      };
      expect(codes, {
        0: 'unknown_payment_source',
        1: 'payment_source_inactive',
        2: 'missing_field',
        3: 'invalid_record',
        4: 'invalid_record',
        5: 'invalid_record',
        6: 'invalid_record',
        7: 'invalid_settlement_source',
        8: 'missing_field',
        9: 'invalid_input',
        10: 'invalid_input',
        11: 'invalid_input',
        12: 'unknown_field',
        13: 'invalid_input',
        14: 'invalid_input',
        15: 'invalid_input',
      });
      expect(await _all(h), isEmpty);
      expect(h.journal.records, isEmpty);
      expect(h.fake.commits, isEmpty);
    });

    test('a store that cannot be opened stops create before Spendee', () async {
      final h = Harness()
        ..recordsError = const RecordStoreException(
          RecordStoreErrors.openFailed,
          'made-up open failure',
        );
      final out = await _create(h, '[${_expense()}]', expectCode: 1);
      expect(errorOf(out)['code'], 'store_open_failed');
      expect(h.fake.commits, isEmpty);
      expect(h.journal.records, isEmpty);
    });

    test(
      'a store failure before the commit writes nothing to Spendee',
      () async {
        final h = Harness();
        final store = _FlakyStore(h.records)..failAdd = true;
        h.recordsOverride = store;
        final out = await _create(h, '[${_expense()}]', expectCode: 1);
        final error = errorOf(out);
        expect(error['code'], 'record_write_failed');
        expect(error['details'], {'batch': 'b1', 'code': 'store_busy'});
        expect(h.fake.commits, isEmpty);
        expect(h.journal.records['b1']!.status, BatchStatus.failed);

        // The batch id is free again.
        store.failAdd = false;
        await _create(h, '[${_expense()}]');
        expect(h.journal.records['b1']!.status, BatchStatus.committed);
      },
    );

    test('an attachment that cannot be copied fails the batch', () async {
      final temp = Directory.systemTemp.createTempSync('spundee_entry_test');
      addTearDown(() => temp.deleteSync(recursive: true));
      final files = _FailingCopyFiles(
        DirectoryAttachmentFiles(
          RecordsLocation('${temp.path}${Platform.pathSeparator}home'),
        ),
      );
      final h = await _harness(attachments: files);
      final receipt = '${temp.path}${Platform.pathSeparator}receipt.jpg';
      File(receipt)
          .writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xE0, ...'x'.codeUnits]);
      final json =
          '[${_expense(record: '{"attachments": [${jsonEncode(receipt)}]}')}]';

      // The dry run shows the stored path, not the source path.
      final preview = await _create(h, json, dryRun: true);
      final shown =
          ((listOf(preview, 'transactions').single['record']!
                          as Map)['attachments']!
                      as List)
                  .single
              as Map;
      expect(shown['mediaType'], 'image/jpeg');
      expect(shown['originalName'], 'receipt.jpg');
      expect(shown['path'], isNot(contains('receipt.jpg')));

      files.fail = true;
      final out = await _create(h, json, expectCode: 1);
      expect(errorOf(out)['code'], 'record_write_failed');
      expect(
        (errorOf(out)['details']! as Map)['code'],
        'attachment_write_failed',
      );
      expect(h.fake.commits, isEmpty);
      expect((await _all(h)).single.status, EntryStatus.failed);

      files.fail = false;
      await _create(h, json, batch: 'b2');
      final live = await h.records.entries(const EntryQuery(batchId: 'b2'));
      expect(await h.records.attachmentsOf(live.single.id), hasLength(1));
    });

    test('a refused commit marks the records failed', () async {
      final h = Harness();
      h.fake.commitStatus = 400;
      final out = await _create(h, '[${_expense()}]', expectCode: 1);
      expect(errorOf(out)['code'], 'write_failed');
      expect((await _all(h)).single.status, EntryStatus.failed);

      // A retry with the same batch id adds new records; the failed ones
      // stay as they are.
      h.fake.commitStatus = 200;
      await _create(h, '[${_expense()}]');
      final statuses = [for (final e in await _all(h)) e.status];
      expect(
        statuses,
        unorderedEquals([EntryStatus.failed, EntryStatus.committed]),
      );
    });

    test(
      'write_unknown leaves pending records; list --batch confirms them',
      () async {
        final h = Harness();
        h.fake.dropCommit = true;
        final out = await _create(
          h,
          '[${_expense()}, $_transfer]',
          expectCode: 1,
        );
        expect(errorOf(out)['code'], 'write_unknown');
        expect(
          (await _all(h)).every((e) => e.status == EntryStatus.pending),
          isTrue,
        );
        h.fake.dropCommit = false;
        _storeLastCommit(h.fake);
        final (code, listed) = await h.run(['list', '--batch', 'b1']);
        expect(code, 0, reason: h.lines.single);
        expect(listed['status'], 'committed');
        expect(
          (await _all(h)).every((e) => e.status == EntryStatus.committed),
          isTrue,
        );
      },
    );

    test(
      'a store failure after the commit is a warning; repair fixes it',
      () async {
        final h = Harness();
        final store = _FlakyStore(h.records)..failStatus = true;
        h.recordsOverride = store;
        final out = await _create(h, '[${_expense()}]');
        final warning = listOf(out, 'warnings').single;
        expect(warning['code'], 'record_update_failed');
        expect(warning['message'], contains('record repair'));
        expect(h.journal.records['b1']!.status, BatchStatus.committed);
        expect((await _all(h)).single.status, EntryStatus.pending);

        store.failStatus = false;
        final (code, repaired) = await h.run(['record', 'repair']);
        expect(code, 0, reason: h.lines.single);
        expect((repaired['counts']! as Map)['committed'], 1);
        expect((await _all(h)).single.status, EntryStatus.committed);
      },
    );
  });

  group('undo and delete', () {
    test('undo-batch marks the records undone and deleted', () async {
      final h = await _harness();
      await _create(h, '[${_expense()}, $_transfer]');
      // Another batch stays as it is.
      await _create(h, '[${_expense(amount: '5')}]', batch: 'b2');
      _storeLastCommit(h.fake);
      h.fake.commits.clear();
      final (code, out) = await h.run(['undo-batch', '--batch', 'b1']);
      expect(code, 0, reason: h.lines.single);
      expect(out['recordsUndone'], 2);
      final b1 = await h.records.entries(
        const EntryQuery(batchId: 'b1', includeDeleted: true),
      );
      expect(b1.every((e) => e.status == EntryStatus.undone), isTrue);
      expect(b1.every((e) => e.isDeleted), isTrue);
      final b2 = await h.records.entries(const EntryQuery(batchId: 'b2'));
      expect(b2.single.status, EntryStatus.committed);

      // Repeating the undo changes nothing more.
      final (again, out2) = await h.run(['undo-batch', '--batch', 'b1']);
      expect(again, 0, reason: h.lines.single);
      expect(out2['recordsUndone'], 0);
    });

    test('undo-batch reports a store failure as a warning', () async {
      final h = Harness();
      await _create(h, '[${_expense()}]');
      _storeLastCommit(h.fake);
      h.recordsError = const RecordStoreException(
        RecordStoreErrors.storeBusy,
        'made-up lock',
      );
      final (code, out) = await h.run(['undo-batch', '--batch', 'b1']);
      expect(code, 0, reason: h.lines.single);
      expect(out.containsKey('recordsUndone'), isFalse);
      expect(listOf(out, 'warnings').single['code'], 'record_update_failed');
      expect(h.journal.records['b1']!.undoneAt, isNotNull);

      h.recordsError = null;
      final (_, repaired) = await h.run(['record', 'repair']);
      expect((repaired['counts']! as Map)['undone'], 1);
      expect((await _all(h)).single.isDeleted, isTrue);
    });

    test('delete marks the records of both transfer legs undone', () async {
      final h = await _harness();
      final created = await _create(h, '[${_expense()}, $_transfer]');
      _storeLastCommit(h.fake);
      final lines = listOf(created, 'transactions');
      final into = (lines[1]['to']! as Map).cast<String, Object?>();
      // Delete by the target leg: the source leg goes too.
      final (code, out) = await h.run([
        'delete',
        '--wallet',
        'Spořicí',
        '--id',
        into['id']! as String,
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['recordsUndone'], 1);
      final transfer = (await _all(h)).singleWhere((e) => e.isTransfer);
      expect(transfer.status, EntryStatus.undone);
      expect(transfer.isDeleted, isTrue);
      final expense = (await _all(h)).singleWhere((e) => !e.isTransfer);
      expect(expense.isDeleted, isFalse);
    });

    test('delete reports a store failure with the record delete fix', () async {
      final h = await _harness();
      final created = await _create(h, '[${_expense()}, $_transfer]');
      _storeLastCommit(h.fake);
      final lines = listOf(created, 'transactions');
      final expenseId = lines[0]['id']! as String;
      final from = (lines[1]['from']! as Map)['id']! as String;
      final into = (lines[1]['to']! as Map)['id']! as String;
      h.recordsError = const RecordStoreException(
        RecordStoreErrors.storeBusy,
        'made-up lock',
      );
      final (code, out) = await h.run([
        'delete',
        '--wallet',
        'Spořicí',
        '--id',
        into,
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out.containsKey('recordsUndone'), isFalse);
      final warning = listOf(out, 'warnings').single;
      expect(warning['code'], 'record_update_failed');
      expect(warning['message'], contains('record delete --transaction'));
      expect(warning['message'], isNot(contains('Run `record repair`')));
      // Only the source leg keys the transfer record.
      expect(warning['transactions'], [from]);

      // The suggested fix works; repair would leave the record live.
      h.recordsError = null;
      final (_, repaired) = await h.run(['record', 'repair']);
      expect((repaired['counts']! as Map)['undone'], 0);
      final (fixed, _) = await h.run([
        'record',
        'delete',
        '--transaction',
        from,
      ]);
      expect(fixed, 0, reason: h.lines.last);
      final live = await h.records.entries(const EntryQuery());
      expect(live.single.spendeeTransactionId, expenseId);
    });

    test('a dry run delete does not touch the records', () async {
      final h = Harness();
      final created = await _create(h, '[${_expense()}]');
      _storeLastCommit(h.fake);
      final id = listOf(created, 'transactions').single['id']! as String;
      final (code, out) = await h.run([
        'delete',
        '--wallet',
        'Hotovost',
        '--id',
        id,
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out.containsKey('recordsUndone'), isFalse);
      expect((await _all(h)).single.status, EntryStatus.committed);
    });
  });

  group('record repair', () {
    Map<String, Object?> regular(String id, {String amount = '-120'}) => {
      'id': id,
      'wallet': 'wallet-cash',
      'walletName': 'Hotovost',
      'type': 'regular',
      'category': 'cat-food',
      'categoryName': 'Jídlo a pití',
      'amount': amount,
      'currency': 'CZK',
      'date': '2026-11-30',
      'time': '18:30',
      'madeAt': '2026-11-30T17:30:00.000Z',
      'note': 'Lunch',
    };

    final transfer = <String, Object?>{
      'type': 'transfer',
      'from': {
        'id': 'tx-out',
        'wallet': 'wallet-cash',
        'walletName': 'Hotovost',
      },
      'to': {
        'id': 'tx-in',
        'wallet': 'wallet-savings',
        'walletName': 'Spořicí',
      },
      'amount': '500',
      'currency': 'CZK',
      'date': '2026-11-30',
      'time': '10:15',
      'madeAt': '2026-11-30T09:15:00.000Z',
    };

    Future<void> journal(
      Harness h,
      String batch,
      List<Map<String, Object?>> transactions, {
      BatchStatus status = BatchStatus.committed,
      bool undone = false,
      int minute = 0,
    }) => h.journal.save(
      BatchRecord(
        batch: batch,
        createdAt: DateTime.utc(2026, 11, 30, 12, minute),
        userId: 'user-1',
        transactions: transactions,
        status: status,
        undoneAt: undone ? DateTime.utc(2026, 11, 30, 13) : null,
      ),
    );

    Future<Map<String, Object?>> repair(
      Harness h, [
      List<String> extra = const [],
    ]) async {
      final (code, out) = await h.run(['record', 'repair', ...extra]);
      expect(code, 0, reason: h.lines.single);
      return out;
    }

    Map<String, Object?> counts(Map<String, Object?> out) =>
        (out['counts']! as Map).cast<String, Object?>();

    test(
      'backfills committed batches, skips the rest, and is idempotent',
      () async {
        final h = Harness();
        await journal(h, 'b-old', [regular('tx-1'), transfer], minute: 1);
        await journal(h, 'b-income', [
          regular('tx-2', amount: '2500'),
        ], minute: 2);
        await journal(
          h,
          'b-undone',
          [regular('tx-3')],
          undone: true,
          minute: 3,
        );
        await journal(
          h,
          'b-failed',
          [regular('tx-4')],
          status: BatchStatus.failed,
          minute: 4,
        );
        await journal(
          h,
          'b-pending',
          [regular('tx-5')],
          status: BatchStatus.pending,
          minute: 5,
        );
        await journal(h, 'b-bad', [
          {'type': 'regular', 'amount': '-1'},
          {...regular('tx-6'), 'currency': null},
        ], minute: 6);
        // The owner deleted the record of tx-7 on purpose.
        await journal(h, 'b-deleted', [regular('tx-7')], minute: 7);
        await h.records.addEntries([
          EntryRecord(
            id: _id(707),
            createdAt: _t0,
            updatedAt: _t0,
            deletedAt: _t0,
            status: EntryStatus.committed,
            spendeeUserId: 'user-1',
            batchId: 'b-deleted',
            spendeeWalletId: 'wallet-cash',
            spendeeTransactionId: 'tx-7',
            type: EntryType.expense,
            amount: -12000,
            currency: 'CZK',
            date: '2026-11-30',
            spendeeCategoryId: 'cat-food',
          ),
        ]);

        final preview = await repair(h, ['--dry-run']);
        expect(preview['dryRun'], isTrue);
        expect(counts(preview), {
          'created': 3,
          'committed': 0,
          'failed': 0,
          'undone': 0,
          'unchanged': 2,
          'skipped_deleted': 1,
          'skipped_pending': 1,
          'mismatch': 0,
          'invalid': 2,
        });
        expect(preview['batches'], 7);
        expect(
          (await _all(h)),
          hasLength(1),
          reason: 'the dry run writes nothing',
        );

        final out = await repair(h);
        expect(counts(out), counts(preview));
        expect(
          listOf(
            out,
            'actions',
          ).where((a) => a['action'] == 'created').map((a) => a['transaction']),
          ['tx-1', 'tx-out', 'tx-2'],
        );
        final live = await h.records.entries();
        expect(live, hasLength(3));
        final expense = live.singleWhere(
          (e) => e.spendeeTransactionId == 'tx-1',
        );
        expect(expense.status, EntryStatus.committed);
        expect(expense.amount, -12000);
        expect(expense.paymentSourceId, isNull);
        expect(expense.categoryName, 'Jídlo a pití');
        expect(expense.batchId, 'b-old');
        final income = live.singleWhere(
          (e) => e.spendeeTransactionId == 'tx-2',
        );
        expect(income.type, EntryType.income);
        final moved = live.singleWhere((e) => e.isTransfer);
        expect(moved.transferTransactionId, 'tx-in');
        expect(moved.transferWalletId, 'wallet-savings');
        expect(moved.amount, 50000);

        // Running it again changes nothing.
        final again = await repair(h);
        expect(counts(again)['created'], 0);
        expect(counts(again)['unchanged'], 5);
        expect(await h.records.entries(), hasLength(3));
      },
    );

    test('brings pending records in step with the journal', () async {
      final h = Harness();
      EntryRecord pending(String tx, String batch) => EntryRecord(
        id: _id(800 + int.parse(tx.substring(3))),
        createdAt: _t0,
        updatedAt: _t0,
        status: EntryStatus.pending,
        spendeeUserId: 'user-1',
        batchId: batch,
        spendeeWalletId: 'wallet-cash',
        spendeeTransactionId: tx,
        type: EntryType.expense,
        amount: -12000,
        currency: 'CZK',
        date: '2026-11-30',
        spendeeCategoryId: 'cat-food',
      );
      await journal(h, 'b-ok', [regular('tx-1')]);
      await journal(h, 'b-failed', [
        regular('tx-2'),
      ], status: BatchStatus.failed);
      await journal(h, 'b-undone', [regular('tx-3')], undone: true);
      await journal(h, 'b-unknown', [
        regular('tx-4'),
      ], status: BatchStatus.pending);
      await journal(h, 'b-odd', [regular('tx-5')]);
      await h.records.addEntries([
        pending('tx-1', 'b-ok'),
        pending('tx-2', 'b-failed'),
        pending('tx-3', 'b-undone'),
        pending('tx-4', 'b-unknown'),
        pending('tx-5', 'b-odd').copyWith(status: EntryStatus.failed),
      ]);

      final one = await repair(h, ['--batch', 'b-ok']);
      expect(one['batches'], 1);
      expect(counts(one)['committed'], 1);

      final out = await repair(h);
      expect(counts(out), containsPair('failed', 1));
      expect(counts(out), containsPair('undone', 1));
      expect(counts(out), containsPair('skipped_pending', 1));
      expect(counts(out), containsPair('mismatch', 1));
      expect(counts(out), containsPair('unchanged', 1));
      Future<EntryRecord> byTx(String tx) async => (await h.records.entries(
        EntryQuery(spendeeTransactionId: tx, includeDeleted: true),
      )).single;
      expect((await byTx('tx-1')).status, EntryStatus.committed);
      expect((await byTx('tx-2')).status, EntryStatus.failed);
      expect((await byTx('tx-3')).status, EntryStatus.undone);
      expect((await byTx('tx-3')).isDeleted, isTrue);
      expect((await byTx('tx-4')).status, EntryStatus.pending);
      expect((await byTx('tx-5')).status, EntryStatus.failed);
    });

    test('an unknown batch is an error; it needs no login', () async {
      final h = Harness(token: null);
      final (code, out) = await h.run(['record', 'repair', '--batch', 'nope']);
      expect(code, 1);
      expect(errorOf(out)['code'], 'unknown_batch');
      final (ok, _) = await h.run(['record', 'repair']);
      expect(ok, 0, reason: h.lines.single);
    });
  });

  test(
    'record update refuses a payee on a transfer, also in a dry run',
    () async {
      final h = Harness();
      await _create(h, '[$_transfer]');
      final transfer = (await _all(h)).single;
      final (code, out) = await h.run([
        'record',
        'update',
        '--id',
        transfer.id,
        '--payee',
        'Bank',
        '--dry-run',
      ]);
      expect(code, 1);
      expect(errorOf(out)['code'], 'invalid_record');
      final (_, shown) = await h.run(['record', 'show', '--id', transfer.id]);
      final record = (shown['record']! as Map).cast<String, Object?>();
      expect(record['type'], 'transfer');
      expect(record.containsKey('category'), isFalse);
      expect(record['transfer'], {
        'wallet': 'wallet-savings',
        'walletName': 'Spořicí',
        'transaction': transfer.transferTransactionId,
      });
      expect(record['joint'], isFalse);
    },
  );
}

/// A record store that fails some writes on demand, to test the failure
/// handling of create, undo-batch and delete.
class _FlakyStore implements RecordStore {
  _FlakyStore(this.inner);

  final RecordStore inner;

  /// Fail [addEntries] with `store_busy`.
  bool failAdd = false;

  /// Fail [setBatchStatus] with `store_busy`.
  bool failStatus = false;

  Never _busy() => throw const RecordStoreException(
    RecordStoreErrors.storeBusy,
    'made-up lock',
  );

  @override
  Future<void> addEntries(List<EntryRecord> entries) async {
    if (failAdd) _busy();
    return inner.addEntries(entries);
  }

  @override
  Future<int> setBatchStatus(
    String batchId, {
    required Set<EntryStatus> from,
    required EntryStatus to,
    bool softDelete = false,
  }) async {
    if (failStatus) _busy();
    return inner.setBatchStatus(
      batchId,
      from: from,
      to: to,
      softDelete: softDelete,
    );
  }

  @override
  Future<void> addAttachment(Attachment attachment) =>
      inner.addAttachment(attachment);

  @override
  Future<void> addPaymentSource(PaymentSource source) =>
      inner.addPaymentSource(source);

  @override
  Future<Attachment?> attachment(String id) => inner.attachment(id);

  @override
  Future<Attachment?> attachmentBySha256(String sha256) =>
      inner.attachmentBySha256(sha256);

  @override
  Future<List<Attachment>> attachmentsOf(String entryId) =>
      inner.attachmentsOf(entryId);

  @override
  Future<void> close() => inner.close();

  @override
  Future<bool> deleteEntry(String id) => inner.deleteEntry(id);

  @override
  Future<List<EntryRecord>> entries([EntryQuery query = const EntryQuery()]) =>
      inner.entries(query);

  @override
  Future<EntryRecord?> entry(String id) => inner.entry(id);

  @override
  Future<bool> isJoint(String entryId) => inner.isJoint(entryId);

  @override
  Future<EntryAttachment> linkAttachment(String entryId, String attachmentId) =>
      inner.linkAttachment(entryId, attachmentId);

  @override
  Future<PaymentSource?> paymentSource(String id) => inner.paymentSource(id);

  @override
  Future<PaymentSource?> paymentSourceByNickname(String nickname) =>
      inner.paymentSourceByNickname(nickname);

  @override
  Future<List<PaymentSource>> paymentSources({
    bool includeRetired = false,
    bool includeDeleted = false,
  }) => inner.paymentSources(
    includeRetired: includeRetired,
    includeDeleted: includeDeleted,
  );

  @override
  Future<bool> unlinkAttachment(String entryId, String attachmentId) =>
      inner.unlinkAttachment(entryId, attachmentId);

  @override
  Future<EntryRecord> updateEntry(EntryRecord entry) =>
      inner.updateEntry(entry);

  @override
  Future<PaymentSource> updatePaymentSource(PaymentSource source) =>
      inner.updatePaymentSource(source);
}

/// Attachment folder whose copy fails while [fail] is set.
class _FailingCopyFiles implements AttachmentFiles {
  _FailingCopyFiles(this.inner);

  final AttachmentFiles inner;
  bool fail = false;

  @override
  Future<AttachmentFile> inspect(String sourcePath) =>
      inner.inspect(sourcePath);

  @override
  Future<CopiedAttachmentFile> copyIn(String sourcePath) async {
    if (fail) {
      throw const RecordStoreException(
        AttachmentErrors.writeFailed,
        'made-up disk full',
      );
    }
    return inner.copyIn(sourcePath);
  }

  @override
  String pathOf(String sha256, String mediaType) =>
      inner.pathOf(sha256, mediaType);
}
