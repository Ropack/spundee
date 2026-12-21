// Behaviour every RecordStore implementation must have. Run from the memory
// and SQLite test files. Made-up data only.

import 'package:spundee_records/spundee_records.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

typedef StoreFactory = Future<RecordStore> Function(
  DateTime Function() clock,
  String Function() newId,
);

Matcher throwsStoreError(String code) =>
    throwsA(isA<RecordStoreException>().having((e) => e.code, 'code', code));

void runStoreContract(StoreFactory open) {
  late RecordStore store;
  late TickingClock clock;
  var nextLink = 0;

  setUp(() async {
    clock = TickingClock();
    nextLink = 0;
    store = await open(clock.call, () => fakeId(9000 + nextLink++));
  });

  tearDown(() => store.close());

  group('payment sources', () {
    test('add and read back', () async {
      final bank = fakeSource(1, kind: PaymentSourceKind.bankAccount);
      final card = fakeSource(2, fundingSourceId: bank.id, joint: true);
      await store.addPaymentSource(bank);
      await store.addPaymentSource(card);

      expect(await store.paymentSource(card.id), card);
      expect(await store.paymentSourceByNickname(bank.nickname), bank);
      expect(await store.paymentSources(), [bank, card]);
    });

    test('rejects duplicate ids and active nicknames', () async {
      await store.addPaymentSource(fakeSource(1, nickname: 'same'));
      expect(
        () => store.addPaymentSource(fakeSource(1, nickname: 'other')),
        throwsStoreError(RecordStoreErrors.duplicateId),
      );
      expect(
        () => store.addPaymentSource(fakeSource(2, nickname: 'same')),
        throwsStoreError(RecordStoreErrors.nicknameTaken),
      );
    });

    test('a retired source frees its nickname', () async {
      final old = fakeSource(1, nickname: 'same');
      await store.addPaymentSource(old);
      await store.updatePaymentSource(old.copyWith(retiredAt: () => t0));
      await store.addPaymentSource(fakeSource(2, nickname: 'same'));

      expect((await store.paymentSourceByNickname('same'))!.id, fakeId(2));
      expect(await store.paymentSources(), hasLength(1));
      expect(await store.paymentSources(includeRetired: true), hasLength(2));
    });

    test('rejects an unknown funding source', () async {
      expect(
        () => store.addPaymentSource(fakeSource(2, fundingSourceId: fakeId(1))),
        throwsStoreError(RecordStoreErrors.notFound),
      );
    });

    test('update keeps createdAt and sets updatedAt from the clock', () async {
      final source = fakeSource(1);
      await store.addPaymentSource(source);
      final updated = await store.updatePaymentSource(
        source.copyWith(nickname: 'renamed', joint: true),
      );

      expect(updated.createdAt, source.createdAt);
      expect(updated.updatedAt, isNot(source.updatedAt));
      expect(updated.nickname, 'renamed');
      expect(await store.paymentSource(source.id), updated);
    });

    test('rejects funding cycles', () async {
      final a = fakeSource(1, kind: PaymentSourceKind.bankAccount);
      final b = fakeSource(2, fundingSourceId: a.id);
      final c = fakeSource(3, fundingSourceId: b.id);
      await store.addPaymentSource(a);
      await store.addPaymentSource(b);
      await store.addPaymentSource(c);

      expect(
        () =>
            store.updatePaymentSource(a.copyWith(fundingSourceId: () => c.id)),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
      expect(
        () =>
            store.updatePaymentSource(a.copyWith(fundingSourceId: () => b.id)),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
      expect((await store.paymentSource(a.id))!.fundingSourceId, isNull);
    });

    test('keeps currency and the wallet default', () async {
      final cash = fakeSource(
        1,
        kind: PaymentSourceKind.cash,
      ).copyWith(currency: () => 'EUR', walletDefault: true);
      await store.addPaymentSource(cash);
      expect(await store.paymentSource(cash.id), cash);
    });

    test('allows one active default per wallet', () async {
      final a = fakeSource(1).copyWith(walletDefault: true);
      final b = fakeSource(2).copyWith(walletDefault: true);
      final other = fakeSource(
        3,
      ).copyWith(spendeeWalletId: () => 'wallet-test-2', walletDefault: true);
      await store.addPaymentSource(a);
      await store.addPaymentSource(other);
      expect(
        () => store.addPaymentSource(b),
        throwsStoreError(RecordStoreErrors.walletDefaultTaken),
      );
      await store.addPaymentSource(b.copyWith(walletDefault: false));
      expect(
        () => store.updatePaymentSource(b),
        throwsStoreError(RecordStoreErrors.walletDefaultTaken),
      );
      // A retired default no longer counts.
      await store.updatePaymentSource(a.copyWith(retiredAt: () => t0));
      final moved = await store.updatePaymentSource(b);
      expect(moved.walletDefault, isTrue);
    });

    test('a wallet default needs a wallet; currency must be ISO', () async {
      expect(
        () => store.addPaymentSource(
          fakeSource(1)
              .copyWith(spendeeWalletId: () => null, walletDefault: true),
        ),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
      expect(
        () => store.addPaymentSource(
          fakeSource(1).copyWith(currency: () => 'eur'),
        ),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
    });

    test('update of a missing source fails', () async {
      expect(
        () => store.updatePaymentSource(fakeSource(1)),
        throwsStoreError(RecordStoreErrors.notFound),
      );
    });

    test('validates fields', () async {
      expect(
        () => store.addPaymentSource(fakeSource(1, nickname: ' padded')),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
      final local = PaymentSource(
        id: fakeId(1),
        createdAt: DateTime(2030),
        updatedAt: t0,
        nickname: 'local-time',
        kind: PaymentSourceKind.cash,
        joint: false,
      );
      expect(
        () => store.addPaymentSource(local),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
    });
  });

  group('entries', () {
    test('add a batch and read it back in date order', () async {
      final late = fakeEntry(1, date: '2030-01-20');
      final noTime = fakeEntry(2, date: '2030-01-10', time: null);
      final early = fakeEntry(3, date: '2030-01-10', time: '09:00');
      await store.addEntries([late, noTime, early]);

      expect(await store.entry(late.id), late);
      expect(await store.entries(), [noTime, early, late]);
    });

    test('adds all entries or none', () async {
      await store.addEntries([fakeEntry(1)]);
      final clash = fakeEntry(3, transactionId: 'tx-test-1');
      expect(
        () => store.addEntries([fakeEntry(2), clash]),
        throwsStoreError(RecordStoreErrors.duplicateTransaction),
      );
      expect(await store.entries(), hasLength(1));
    });

    test('rejects duplicate ids within one call', () async {
      expect(
        () => store.addEntries([
          fakeEntry(1),
          fakeEntry(1, transactionId: 'tx-other'),
        ]),
        throwsStoreError(RecordStoreErrors.duplicateId),
      );
      expect(await store.entries(), isEmpty);
    });

    test('rejects an unknown payment source', () async {
      expect(
        () => store.addEntries([fakeEntry(1, paymentSourceId: fakeId(1))]),
        throwsStoreError(RecordStoreErrors.notFound),
      );
    });

    test('validates fields', () async {
      for (final bad in [
        fakeEntry(1, amount: 100),
        fakeEntry(1, type: EntryType.income, amount: -100),
        fakeEntry(1, date: '2030-02-30'),
        fakeEntry(1, date: '15.1.2030'),
        fakeEntry(1, time: '24:00'),
      ]) {
        expect(
          () => store.addEntries([bad]),
          throwsStoreError(RecordStoreErrors.invalidRecord),
          reason: '$bad',
        );
      }
    });

    test('filters by query', () async {
      final source = fakeSource(1);
      await store.addPaymentSource(source);
      await store.addEntries([
        fakeEntry(1, date: '2030-01-01'),
        fakeEntry(2, date: '2030-02-01', paymentSourceId: source.id),
        fakeEntry(3, date: '2030-03-01', batchId: 'batch-test-2'),
      ]);
      Future<List<String>> ids(EntryQuery q) async => [
        for (final e in await store.entries(q)) e.spendeeTransactionId,
      ];

      expect(await ids(const EntryQuery(batchId: 'batch-test-2')), [
        'tx-test-3',
      ]);
      expect(await ids(EntryQuery(paymentSourceId: source.id)), ['tx-test-2']);
      expect(
        await ids(
          const EntryQuery(dateFrom: '2030-01-15', dateTo: '2030-02-01'),
        ),
        ['tx-test-2'],
      );
      expect(await ids(const EntryQuery(spendeeTransactionId: 'tx-test-1')), [
        'tx-test-1',
      ]);
      expect(
        await ids(const EntryQuery(status: EntryStatus.committed)),
        isEmpty,
      );
    });

    test('update changes only editable fields', () async {
      final source = fakeSource(1);
      await store.addPaymentSource(source);
      final entry = fakeEntry(1);
      await store.addEntries([entry]);

      final updated = await store.updateEntry(
        EntryRecord(
          id: entry.id,
          createdAt: t0.add(const Duration(days: 9)),
          updatedAt: t0,
          status: EntryStatus.committed,
          spendeeUserId: 'ignored',
          batchId: 'ignored',
          spendeeWalletId: 'ignored',
          spendeeTransactionId: 'ignored',
          type: EntryType.income,
          amount: 999,
          currency: 'EUR',
          date: '2031-01-01',
          spendeeCategoryId: 'ignored',
          payee: 'Example Cafe',
          paymentSourceId: source.id,
          jointOverride: false,
        ),
      );

      expect(updated.status, EntryStatus.committed);
      expect(updated.payee, 'Example Cafe');
      expect(updated.note, isNull);
      expect(updated.paymentSourceId, source.id);
      expect(updated.jointOverride, isFalse);
      expect(updated.createdAt, entry.createdAt);
      expect(updated.batchId, entry.batchId);
      expect(updated.amount, entry.amount);
      expect(updated.date, entry.date);
      expect(updated.updatedAt, isNot(entry.updatedAt));
      expect(await store.entry(entry.id), updated);
    });

    test('setBatchStatus updates live entries of one batch', () async {
      await store.addEntries([
        fakeEntry(1),
        fakeEntry(2),
        fakeEntry(3, batchId: 'batch-test-2'),
      ]);

      expect(
        await store.setBatchStatus(
          'batch-test-1',
          from: {EntryStatus.pending},
          to: EntryStatus.committed,
        ),
        2,
      );
      final committed = await store.entries(
        const EntryQuery(status: EntryStatus.committed),
      );
      expect(committed.map((e) => e.batchId).toSet(), {'batch-test-1'});
      expect(
        await store.setBatchStatus(
          'batch-test-1',
          from: const {},
          to: EntryStatus.failed,
        ),
        0,
      );
    });

    test('undo marks the batch undone and soft-deletes it', () async {
      await store.addEntries([fakeEntry(1), fakeEntry(2)]);
      await store.setBatchStatus(
        'batch-test-1',
        from: {EntryStatus.pending},
        to: EntryStatus.committed,
      );
      expect(
        await store.setBatchStatus(
          'batch-test-1',
          from: {EntryStatus.committed},
          to: EntryStatus.undone,
          softDelete: true,
        ),
        2,
      );

      expect(await store.entries(), isEmpty);
      final all = await store.entries(const EntryQuery(includeDeleted: true));
      expect(all, hasLength(2));
      expect(all.every((e) => e.status == EntryStatus.undone), isTrue);
      expect(all.every((e) => e.deletedAt != null), isTrue);
      expect(
        await store.setBatchStatus(
          'batch-test-1',
          from: EntryStatus.values.toSet(),
          to: EntryStatus.committed,
        ),
        0,
      );
    });

    test(
      'a retry reusing a failed batch id leaves the failed entries',
      () async {
        // First attempt fails; its entries stay live with status failed.
        await store.addEntries([
          fakeEntry(1, transactionId: 'tx-test-first-1'),
          fakeEntry(2, transactionId: 'tx-test-first-2'),
        ]);
        await store.setBatchStatus(
          'batch-test-1',
          from: {EntryStatus.pending},
          to: EntryStatus.failed,
        );

        // The retry uses the same batch id with new transaction ids.
        await store.addEntries([
          fakeEntry(3, transactionId: 'tx-test-retry-1'),
          fakeEntry(4, transactionId: 'tx-test-retry-2'),
        ]);
        expect(
          await store.setBatchStatus(
            'batch-test-1',
            from: {EntryStatus.pending},
            to: EntryStatus.committed,
          ),
          2,
        );
        Future<Map<String, EntryStatus>> statuses() async => {
          for (final e in await store.entries(
            const EntryQuery(batchId: 'batch-test-1', includeDeleted: true),
          ))
            e.spendeeTransactionId: e.status,
        };
        expect(await statuses(), {
          'tx-test-first-1': EntryStatus.failed,
          'tx-test-first-2': EntryStatus.failed,
          'tx-test-retry-1': EntryStatus.committed,
          'tx-test-retry-2': EntryStatus.committed,
        });

        // Undo of the retry touches only the committed entries.
        expect(
          await store.setBatchStatus(
            'batch-test-1',
            from: {EntryStatus.committed},
            to: EntryStatus.undone,
            softDelete: true,
          ),
          2,
        );
        expect(await statuses(), {
          'tx-test-first-1': EntryStatus.failed,
          'tx-test-first-2': EntryStatus.failed,
          'tx-test-retry-1': EntryStatus.undone,
          'tx-test-retry-2': EntryStatus.undone,
        });
        final live = await store.entries(
          const EntryQuery(batchId: 'batch-test-1'),
        );
        expect(live.map((e) => e.status).toSet(), {EntryStatus.failed});
      },
    );

    test('an entry whose source was deleted can still be updated', () async {
      final source = fakeSource(1);
      await store.addPaymentSource(source);
      final entry = fakeEntry(1, paymentSourceId: source.id);
      await store.addEntries([entry]);
      await store.updatePaymentSource(source.copyWith(deletedAt: () => t0));

      final updated = await store.updateEntry(
        entry.copyWith(payee: () => 'Example Bakery'),
      );
      expect(updated.payee, 'Example Bakery');
      expect(updated.paymentSourceId, source.id);

      final other = await store
          .addEntries([fakeEntry(2)])
          .then((_) => store.entry(fakeId(1002)));
      expect(
        () => store.updateEntry(
          other!.copyWith(paymentSourceId: () => source.id),
        ),
        throwsStoreError(RecordStoreErrors.notFound),
      );
    });

    test('a deleted entry frees its Spendee transaction id', () async {
      final entry = fakeEntry(1);
      await store.addEntries([entry]);
      expect(await store.deleteEntry(entry.id), isTrue);
      expect(await store.deleteEntry(entry.id), isFalse);
      expect(await store.deleteEntry(fakeId(1)), isFalse);

      await store.addEntries([fakeEntry(2, transactionId: 'tx-test-1')]);
      expect(
        () => store.updateEntry(entry.copyWith(deletedAt: () => null)),
        throwsStoreError(RecordStoreErrors.duplicateTransaction),
      );
    });
  });

  group('transfers and ADR-0018 fields', () {
    test('a transfer is stored with both legs and is never joint', () async {
      await store.addPaymentSource(fakeSource(1, joint: true));
      final transfer = fakeTransfer(1, paymentSourceId: fakeId(1));
      await store.addEntries([transfer]);
      final read = await store.entry(transfer.id);
      expect(read, transfer);
      expect(read!.spendeeCategoryId, isNull);
      expect(await store.isJoint(transfer.id), isFalse);
    });

    test('a transfer leg id is unique among live entries', () async {
      await store.addEntries([fakeTransfer(1)]);
      // Another record for the target leg, as a regular transaction.
      expect(
        () => store.addEntries([fakeEntry(2, transactionId: 'tx-test-1-in')]),
        throwsStoreError(RecordStoreErrors.duplicateTransaction),
      );
      expect(
        () => store.addEntries([
          EntryRecord(
            id: fakeId(1003),
            createdAt: t0,
            updatedAt: t0,
            status: EntryStatus.pending,
            spendeeUserId: 'user-test-1',
            batchId: 'batch-test-2',
            spendeeWalletId: 'wallet-test-3',
            spendeeTransactionId: 'tx-test-3-out',
            type: EntryType.transfer,
            amount: 100,
            currency: 'CZK',
            date: '2030-01-15',
            transferWalletId: 'wallet-test-1',
            transferTransactionId: 'tx-test-1-out',
          ),
        ]),
        throwsStoreError(RecordStoreErrors.duplicateTransaction),
      );
      await store.deleteEntry(fakeId(1001));
      await store.addEntries([fakeEntry(2, transactionId: 'tx-test-1-in')]);
    });

    test('rejects invalid transfers', () async {
      for (final bad in [
        fakeTransfer(1, amount: -100),
        withExtras(fakeTransfer(1), spendeeCategoryId: 'category-test-1'),
        withExtras(fakeTransfer(1), payee: 'Example Shop'),
        fakeTransfer(1).copyWith(jointOverride: () => true),
        withExtras(
          fakeTransfer(1),
          originalCurrency: 'EUR',
          originalAmount: 100,
          exchangeRate: '25',
        ),
        // An expense with transfer fields, or without category.
        withExtras(fakeEntry(1), spendeeCategoryId: ''),
      ]) {
        expect(
          () => store.addEntries([bad]),
          throwsStoreError(RecordStoreErrors.invalidRecord),
          reason: '$bad',
        );
      }
    });

    test('keeps foreign currency and shared-expense fields', () async {
      await store.addPaymentSource(fakeSource(1));
      await store.addPaymentSource(
        fakeSource(2, kind: PaymentSourceKind.other),
      );
      final entry = withExtras(
        fakeEntry(1, paymentSourceId: fakeId(1)),
        originalCurrency: 'EUR',
        originalAmount: -491,
        exchangeRate: '25.14',
        paidAmount: -37035,
        settlementSourceId: fakeId(2),
      );
      await store.addEntries([entry]);
      expect(await store.entry(entry.id), entry);
    });

    test('validates foreign currency and shared-expense fields', () async {
      await store.addPaymentSource(fakeSource(1));
      final e = fakeEntry(1, paymentSourceId: fakeId(1));
      for (final bad in [
        withExtras(e, originalCurrency: 'EUR'),
        withExtras(
          e,
          originalCurrency: 'CZK',
          originalAmount: -10,
          exchangeRate: '1',
        ),
        withExtras(
          e,
          originalCurrency: 'EUR',
          originalAmount: 10,
          exchangeRate: '25',
        ),
        withExtras(
          e,
          originalCurrency: 'EUR',
          originalAmount: -10,
          exchangeRate: '0.000',
        ),
        withExtras(
          e,
          originalCurrency: 'EUR',
          originalAmount: -10,
          exchangeRate: '25,1',
        ),
        withExtras(e, paidAmount: -20000),
        withExtras(e, paidAmount: -12345, settlementSourceId: fakeId(2)),
        withExtras(e, paidAmount: 20000, settlementSourceId: fakeId(2)),
        withExtras(e, paidAmount: -20000, settlementSourceId: fakeId(1)),
        withExtras(
          fakeEntry(2, type: EntryType.income, amount: 100),
          paidAmount: 200,
          settlementSourceId: fakeId(2),
        ),
      ]) {
        expect(
          () => store.addEntries([bad]),
          throwsStoreError(RecordStoreErrors.invalidRecord),
          reason: '$bad',
        );
      }
      expect(
        () => store.addEntries([
          withExtras(e, paidAmount: -20000, settlementSourceId: fakeId(9)),
        ]),
        throwsStoreError(RecordStoreErrors.notFound),
      );
    });

    test('update sets, changes and clears the ADR-0018 fields', () async {
      await store.addPaymentSource(
        fakeSource(2, kind: PaymentSourceKind.other),
      );
      final entry = fakeEntry(1);
      await store.addEntries([entry]);
      final set = await store.updateEntry(
        entry.copyWith(
          originalCurrency: () => 'EUR',
          originalAmount: () => -491,
          exchangeRate: () => '25.14',
          paidAmount: () => -20000,
          settlementSourceId: () => fakeId(2),
        ),
      );
      expect(await store.entry(entry.id), set);
      expect(set.originalCurrency, 'EUR');
      expect(set.settlementSourceId, fakeId(2));
      // A half-set group and an unknown settlement source are refused.
      expect(
        () => store.updateEntry(set.copyWith(exchangeRate: () => null)),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
      expect(
        () => store.updateEntry(
          set.copyWith(settlementSourceId: () => fakeId(9)),
        ),
        throwsStoreError(RecordStoreErrors.notFound),
      );
      expect(await store.entry(entry.id), set);
      final cleared = await store.updateEntry(
        set.copyWith(
          originalCurrency: () => null,
          originalAmount: () => null,
          exchangeRate: () => null,
          paidAmount: () => null,
          settlementSourceId: () => null,
        ),
      );
      expect(cleared.originalCurrency, isNull);
      expect(cleared.paidAmount, isNull);
      expect(cleared.settlementSourceId, isNull);
      expect((await store.entry(entry.id))!.originalAmount, isNull);
    });

    test('update keeps the ADR-0018 and transfer fields', () async {
      await store.addPaymentSource(
        fakeSource(2, kind: PaymentSourceKind.other),
      );
      final entry = withExtras(
        fakeEntry(1),
        originalCurrency: 'JPY',
        originalAmount: -1000,
        exchangeRate: '0.15',
        paidAmount: -20000,
        settlementSourceId: fakeId(2),
      );
      await store.addEntries([entry, fakeTransfer(2)]);
      final updated = await store.updateEntry(
        entry.copyWith(status: EntryStatus.committed),
      );
      expect(updated.originalAmount, -1000);
      expect(updated.settlementSourceId, fakeId(2));
      final transfer = await store.updateEntry(
        fakeTransfer(2).copyWith(status: EntryStatus.committed),
      );
      expect(transfer.transferTransactionId, 'tx-test-2-in');
    });
  });

  group('joint rule', () {
    test('follows the payment source unless overridden', () async {
      final personal = fakeSource(1);
      final shared = fakeSource(2, joint: true);
      await store.addPaymentSource(personal);
      await store.addPaymentSource(shared);
      await store.addEntries([
        fakeEntry(1, paymentSourceId: shared.id),
        fakeEntry(2, paymentSourceId: personal.id),
        fakeEntry(3, paymentSourceId: personal.id, jointOverride: true),
        fakeEntry(4, paymentSourceId: shared.id, jointOverride: false),
        fakeEntry(5),
        fakeEntry(6, jointOverride: true),
      ]);

      final joint = [
        for (var n = 1; n <= 6; n++) await store.isJoint(fakeId(1000 + n)),
      ];
      expect(joint, [true, false, true, false, false, true]);
    });

    test('unknown entry fails', () async {
      expect(
        () => store.isJoint(fakeId(1)),
        throwsStoreError(RecordStoreErrors.notFound),
      );
    });
  });

  group('attachments', () {
    test('add, find by hash and reject duplicates', () async {
      final a = fakeAttachment(1);
      await store.addAttachment(a);

      expect(await store.attachment(a.id), a);
      expect(await store.attachmentBySha256(a.sha256), a);
      expect(
        () => store.addAttachment(
          Attachment(
            id: fakeId(5999),
            createdAt: t0,
            updatedAt: t0,
            sha256: a.sha256,
            mediaType: 'image/png',
            sizeBytes: 1,
          ),
        ),
        throwsStoreError(RecordStoreErrors.duplicateAttachment),
      );
    });

    test('one receipt shared by two entries', () async {
      final a = fakeAttachment(1);
      final b = fakeAttachment(2);
      await store.addAttachment(a);
      await store.addAttachment(b);
      await store.addEntries([fakeEntry(1), fakeEntry(2)]);
      final e1 = fakeId(1001);
      final e2 = fakeId(1002);

      final link = await store.linkAttachment(e1, a.id);
      expect(await store.linkAttachment(e1, a.id), link);
      await store.linkAttachment(e1, b.id);
      await store.linkAttachment(e2, a.id);

      expect(await store.attachmentsOf(e1), [a, b]);
      expect(await store.attachmentsOf(e2), [a]);

      expect(await store.unlinkAttachment(e1, a.id), isTrue);
      expect(await store.unlinkAttachment(e1, a.id), isFalse);
      expect(await store.attachmentsOf(e1), [b]);
      expect(await store.attachmentsOf(e2), [a]);

      final relinked = await store.linkAttachment(e1, a.id);
      expect(relinked.id, isNot(link.id));
      expect(await store.attachmentsOf(e1), [b, a]);
    });

    test('linking needs a live entry and attachment', () async {
      await store.addAttachment(fakeAttachment(1));
      await store.addEntries([fakeEntry(1)]);
      expect(
        () => store.linkAttachment(fakeId(1999), fakeId(5001)),
        throwsStoreError(RecordStoreErrors.notFound),
      );
      expect(
        () => store.linkAttachment(fakeId(1001), fakeId(5999)),
        throwsStoreError(RecordStoreErrors.notFound),
      );
      expect(
        () => store.linkAttachment('not-a-uuid', fakeId(5001)),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
    });

    test('validates fields', () async {
      final bad = Attachment(
        id: fakeId(5001),
        createdAt: t0,
        updatedAt: t0,
        sha256: 'ABC',
        mediaType: 'image/jpeg',
        sizeBytes: 1,
      );
      expect(
        () => store.addAttachment(bad),
        throwsStoreError(RecordStoreErrors.invalidRecord),
      );
    });
  });

  test('a closed store refuses calls', () async {
    await store.close();
    expect(() => store.entries(), throwsStateError);
  });
}
