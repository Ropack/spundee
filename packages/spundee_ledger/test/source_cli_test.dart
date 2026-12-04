// Tests of the `source` commands (payment source registry, ADR-0018)
// against the in-memory record store. Made-up data only: no real accounts,
// banks, cards or wallets.

import 'package:spundee_records/spundee_records.dart';
import 'package:test/test.dart';

import 'harness.dart';

Map<String, Object?> _source(
  Map<String, Object?> out, [
  String key = 'source',
]) => out[key]! as Map<String, Object?>;

List<String> _nicknames(Map<String, Object?> out) => [
  for (final s in listOf(out, 'sources')) s['nickname']! as String,
];

/// Runs [args] and expects success; returns the output.
Future<Map<String, Object?>> _ok(Harness h, List<String> args) async {
  final (code, out) = await h.run(args);
  expect(code, 0, reason: '$out');
  return out;
}

/// Runs [args] and expects [error]; returns the output.
Future<Map<String, Object?>> _fails(
  Harness h,
  List<String> args,
  String error, {
  int exitCode = 1,
}) async {
  final (code, out) = await h.run(args);
  expect(errorOf(out)['code'], error, reason: '$out');
  expect(code, exitCode);
  return out;
}

/// A bank account, a card drawing from it (wallet default), and cash in
/// another wallet with a foreign currency.
Future<Harness> _seeded() async {
  final h = Harness();
  await _ok(h, [
    'source', 'add', '--nickname', 'Test Bank', '--kind', 'bank_account', //
    '--wallet', 'wallet-test-1',
  ]);
  await _ok(h, [
    'source', 'add', '--nickname', 'Test Card', '--kind', 'card', //
    '--funding', 'test bank', '--wallet', 'wallet-test-1', '--default',
  ]);
  await _ok(h, [
    'source', 'add', '--nickname', 'Test Cash EUR', '--kind', 'cash', //
    '--wallet', 'wallet-test-2', '--currency', 'eur', '--default',
  ]);
  return h;
}

void main() {
  test('usage text lists the source commands', () async {
    final (_, out) = await Harness().run(['help']);
    expect(out['usage'], contains('source add'));
    expect(out['usage'], contains('source retire'));
  });

  test('source needs a known subcommand', () async {
    final h = Harness();
    await _fails(h, ['source'], 'usage', exitCode: 2);
    await _fails(h, ['source', 'frobnicate'], 'usage', exitCode: 2);
  });

  group('source add', () {
    test('adds a source and shows it', () async {
      final h = await _seeded();
      final card = (await h.records.paymentSources()).firstWhere(
        (s) => s.nickname == 'Test Card',
      );
      final bank = (await h.records.paymentSourceByNickname('Test Bank'))!;
      expect(card.kind, PaymentSourceKind.card);
      expect(card.fundingSourceId, bank.id);
      expect(card.walletDefault, isTrue);
      expect(card.joint, isFalse);

      final cash = (await h.records.paymentSourceByNickname('Test Cash EUR'))!;
      expect(cash.currency, 'EUR');
      expect(cash.spendeeWalletId, 'wallet-test-2');
    });

    test('the result renders the source with its funding', () async {
      final h = await _seeded();
      final out = await _ok(h, [
        'source', 'add', '--nickname', 'Test Joint Card', '--kind', 'card', //
        '--funding', 'Test Bank', '--joint',
      ]);
      final s = _source(out);
      expect(out['dryRun'], isFalse);
      expect(out['store'], 'memory:records');
      expect(s['nickname'], 'Test Joint Card');
      expect(s['kind'], 'card');
      expect(s['joint'], isTrue);
      expect((s['funding']! as Map)['nickname'], 'Test Bank');
      expect(s['wallet'], isNull);
      expect(s['walletDefault'], isFalse);
      expect(s['currency'], isNull);
      expect(s['active'], isTrue);
      expect(s.containsKey('retiredAt'), isFalse);
    });

    test(
      'a bank account alone is a valid source; cards are optional',
      () async {
        final h = Harness();
        await _ok(h, [
          'source',
          'add',
          '--nickname',
          'Test Account',
          '--kind',
          'bank_account',
        ]);
        // A credit card draws from no account of the owner's.
        await _ok(h, [
          'source',
          'add',
          '--nickname',
          'Test Credit',
          '--kind',
          'card',
        ]);
        expect(await h.records.paymentSources(), hasLength(2));
      },
    );

    test('--dry-run stores nothing', () async {
      final h = Harness();
      final out = await _ok(h, [
        'source', 'add', '--nickname', 'Test Bank', '--kind', 'other', //
        '--dry-run',
      ]);
      expect(out['dryRun'], isTrue);
      expect(_source(out)['kind'], 'other');
      expect(await h.records.paymentSources(), isEmpty);
    });

    test('needs a nickname and a known kind', () async {
      final h = Harness();
      await _fails(
        h,
        ['source', 'add', '--kind', 'cash'],
        'usage',
        exitCode: 2,
      );
      await _fails(
        h,
        ['source', 'add', '--nickname', 'x'],
        'usage',
        exitCode: 2,
      );
      await _fails(
        h,
        ['source', 'add', '--nickname', 'x', '--kind', 'crypto'],
        'usage',
        exitCode: 2,
      );
    });

    test('nicknames are unique among active sources, ignoring case', () async {
      final h = await _seeded();
      await _fails(h, [
        'source',
        'add',
        '--nickname',
        'test bank',
        '--kind',
        'cash',
      ], 'nickname_taken');
    });

    test('refuses nicknames that look like account or card numbers', () async {
      final h = Harness();
      for (final nickname in ['123456', 'Card 1234 5678', 'Acc 12-3456-78']) {
        await _fails(h, [
          'source',
          'add',
          '--nickname',
          nickname,
          '--kind',
          'card',
        ], 'invalid_input');
      }
      await _fails(h, [
        'source',
        'add',
        '--nickname',
        '   ',
        '--kind',
        'card',
      ], 'invalid_input');
      await _fails(h, [
        'source',
        'add',
        '--nickname',
        'x' * 61,
        '--kind',
        'card',
      ], 'invalid_input');
      // Short numbers are fine.
      await _ok(h, [
        'source',
        'add',
        '--nickname',
        'Test Card 2',
        '--kind',
        'card',
      ]);
    });

    test('only a card draws from a bank account or other source', () async {
      final h = await _seeded();
      await _fails(h, [
        'source', 'add', '--nickname', 'Test Savings', '--kind', //
        'bank_account', '--funding', 'Test Bank',
      ], 'invalid_funding_source');
      await _fails(h, [
        'source', 'add', '--nickname', 'Test Card 2', '--kind', 'card', //
        '--funding', 'Test Card',
      ], 'invalid_funding_source');
      await _fails(h, [
        'source', 'add', '--nickname', 'Test Card 2', '--kind', 'card', //
        '--funding', 'Test Cash EUR',
      ], 'invalid_funding_source');
      await _fails(h, [
        'source', 'add', '--nickname', 'Test Card 2', '--kind', 'card', //
        '--funding', 'no such source',
      ], 'unknown_payment_source');
    });

    test('a retired source cannot fund a card', () async {
      final h = await _seeded();
      await _ok(h, ['source', 'retire', '--source', 'Test Card']);
      await _ok(h, ['source', 'retire', '--source', 'Test Bank']);
      await _fails(h, [
        'source', 'add', '--nickname', 'Test Card 2', '--kind', 'card', //
        '--funding', 'Test Bank',
      ], 'payment_source_inactive');
    });

    test('checks currency and that a default has a wallet', () async {
      final h = Harness();
      await _fails(h, [
        'source', 'add', '--nickname', 'Test Cash', '--kind', 'cash', //
        '--currency', 'euro',
      ], 'unknown_currency');
      await _fails(h, [
        'source', 'add', '--nickname', 'Test Cash', '--kind', 'cash', //
        '--default',
      ], 'invalid_input');
      await _fails(h, [
        'source', 'add', '--nickname', 'Test Cash', '--kind', 'cash', //
        '--wallet', ' ',
      ], 'invalid_input');
    });

    test('a new default replaces the wallet default', () async {
      final h = await _seeded();
      final out = await _ok(h, [
        'source', 'add', '--nickname', 'Test Other', '--kind', 'other', //
        '--wallet', 'wallet-test-1', '--default',
      ]);
      expect(_source(out, 'previousDefault')['nickname'], 'Test Card');
      expect(_source(out, 'previousDefault')['walletDefault'], isFalse);
      final card = (await h.records.paymentSourceByNickname('Test Card'))!;
      expect(card.walletDefault, isFalse);
      final other = (await h.records.paymentSourceByNickname('Test Other'))!;
      expect(other.walletDefault, isTrue);
    });

    test('a dry-run default changes no other source', () async {
      final h = await _seeded();
      final out = await _ok(h, [
        'source', 'add', '--nickname', 'Test Other', '--kind', 'other', //
        '--wallet', 'wallet-test-1', '--default', '--dry-run',
      ]);
      expect(_source(out, 'previousDefault')['nickname'], 'Test Card');
      final card = (await h.records.paymentSourceByNickname('Test Card'))!;
      expect(card.walletDefault, isTrue);
    });
  });

  group('source list', () {
    test('lists active sources by nickname with wallet defaults', () async {
      final h = await _seeded();
      await _ok(h, ['source', 'retire', '--source', 'Test Cash EUR']);
      final out = await _ok(h, ['source', 'list']);
      expect(_nicknames(out), ['Test Bank', 'Test Card']);
      expect(out['count'], 2);
      final card = (await h.records.paymentSourceByNickname('Test Card'))!;
      expect(out['defaults'], {'wallet-test-1': card.id});
    });

    test('--all adds retired sources', () async {
      final h = await _seeded();
      await _ok(h, ['source', 'retire', '--source', 'Test Cash EUR']);
      final out = await _ok(h, ['source', 'list', '--all']);
      expect(_nicknames(out), ['Test Bank', 'Test Card', 'Test Cash EUR']);
      final retired = listOf(out, 'sources').last;
      expect(retired['active'], isFalse);
      expect(retired['retiredAt'], isNotNull);
    });

    test('--wallet filters sources and defaults', () async {
      final h = await _seeded();
      final out = await _ok(h, ['source', 'list', '--wallet', 'wallet-test-2']);
      expect(_nicknames(out), ['Test Cash EUR']);
      expect(out['wallet'], 'wallet-test-2');
      expect((out['defaults']! as Map).keys, ['wallet-test-2']);
    });

    test('an empty store lists nothing', () async {
      final out = await _ok(Harness(), ['source', 'list']);
      expect(out['sources'], isEmpty);
      expect(out['defaults'], isEmpty);
    });
  });

  group('source update', () {
    test('changes the given fields only', () async {
      final h = await _seeded();
      final out = await _ok(h, [
        'source', 'update', '--source', 'test card', '--nickname', //
        'Test Debit', '--joint', 'yes', '--currency', 'CZK',
      ]);
      expect(_source(out, 'before')['nickname'], 'Test Card');
      final s = _source(out);
      expect(s['nickname'], 'Test Debit');
      expect(s['joint'], isTrue);
      expect(s['currency'], 'CZK');
      expect(s['walletDefault'], isTrue);
      expect((s['funding']! as Map)['nickname'], 'Test Bank');
      final stored = (await h.records.paymentSourceByNickname('Test Debit'))!;
      expect(stored.joint, isTrue);
    });

    test('clears funding, wallet and currency', () async {
      final h = await _seeded();
      await _ok(h, [
        'source', 'update', '--source', 'Test Card', '--no-funding', //
        '--default', 'no', '--no-wallet',
      ]);
      await _ok(h, [
        'source',
        'update',
        '--source',
        'Test Cash EUR',
        '--no-currency',
      ]);
      final card = (await h.records.paymentSourceByNickname('Test Card'))!;
      expect(card.fundingSourceId, isNull);
      expect(card.spendeeWalletId, isNull);
      expect(card.walletDefault, isFalse);
      final cash = (await h.records.paymentSourceByNickname('Test Cash EUR'))!;
      expect(cash.currency, isNull);
    });

    test('--dry-run changes nothing', () async {
      final h = await _seeded();
      final out = await _ok(h, [
        'source', 'update', '--source', 'Test Bank', '--nickname', 'Renamed', //
        '--dry-run',
      ]);
      expect(out['dryRun'], isTrue);
      expect(_source(out)['nickname'], 'Renamed');
      expect(await h.records.paymentSourceByNickname('Test Bank'), isNotNull);
    });

    test('moves the wallet default', () async {
      final h = await _seeded();
      final out = await _ok(h, [
        'source',
        'update',
        '--source',
        'Test Bank',
        '--default',
        'yes',
      ]);
      expect(_source(out, 'previousDefault')['nickname'], 'Test Card');
      final bank = (await h.records.paymentSourceByNickname('Test Bank'))!;
      final listed = await _ok(h, ['source', 'list']);
      expect(listed['defaults'], {
        'wallet-test-1': bank.id,
        'wallet-test-2': isA<String>(),
      });
    });

    test('moving a default source to another wallet replaces that '
        "wallet's default", () async {
      final h = await _seeded();
      final out = await _ok(h, [
        'source', 'update', '--source', 'Test Card', '--wallet', //
        'wallet-test-2',
      ]);
      expect(_source(out, 'previousDefault')['nickname'], 'Test Cash EUR');
      final cash = (await h.records.paymentSourceByNickname('Test Cash EUR'))!;
      expect(cash.walletDefault, isFalse);
    });

    test('a default needs a wallet', () async {
      final h = await _seeded();
      await _fails(h, [
        'source',
        'update',
        '--source',
        'Test Card',
        '--no-wallet',
      ], 'invalid_input');
    });

    test('keeps nicknames unique and refuses number-like ones', () async {
      final h = await _seeded();
      await _fails(h, [
        'source',
        'update',
        '--source',
        'Test Card',
        '--nickname',
        'TEST BANK',
      ], 'nickname_taken');
      await _fails(h, [
        'source', 'update', '--source', 'Test Card', '--nickname', //
        '9876543210',
      ], 'invalid_input');
      // Renaming to itself in another case is fine.
      await _ok(h, [
        'source',
        'update',
        '--source',
        'Test Card',
        '--nickname',
        'TEST CARD',
      ]);
    });

    test('kind changes keep the funding rules', () async {
      final h = await _seeded();
      // A card with funding cannot become an account without --no-funding.
      await _fails(h, [
        'source',
        'update',
        '--source',
        'Test Card',
        '--kind',
        'bank_account',
      ], 'invalid_funding_source');
      // A source that a card draws from cannot become a card or cash.
      await _fails(h, [
        'source',
        'update',
        '--source',
        'Test Bank',
        '--kind',
        'cash',
      ], 'payment_source_in_use');
      await _ok(h, [
        'source',
        'update',
        '--source',
        'Test Bank',
        '--kind',
        'other',
      ]);
      await _ok(h, [
        'source', 'update', '--source', 'Test Card', '--kind', 'other', //
        '--no-funding',
      ]);
    });

    test('needs a source, a change and consistent flags', () async {
      final h = await _seeded();
      await _fails(
        h,
        ['source', 'update', '--nickname', 'x'],
        'usage',
        exitCode: 2,
      );
      await _fails(
        h,
        ['source', 'update', '--source', 'Test Bank'],
        'usage',
        exitCode: 2,
      );
      await _fails(
        h,
        [
          'source', 'update', '--source', 'Test Card', '--funding', //
          'Test Bank', '--no-funding',
        ],
        'usage',
        exitCode: 2,
      );
      await _fails(h, [
        'source',
        'update',
        '--source',
        'nothing',
        '--joint',
        'yes',
      ], 'unknown_payment_source');
    });

    test('refuses a retired source', () async {
      final h = await _seeded();
      await _ok(h, ['source', 'retire', '--source', 'Test Cash EUR']);
      await _fails(h, [
        'source',
        'update',
        '--source',
        'Test Cash EUR',
        '--joint',
        'yes',
      ], 'payment_source_inactive');
    });
  });

  group('source retire', () {
    test('retires, clears the default and frees the nickname', () async {
      final h = await _seeded();
      final out = await _ok(h, ['source', 'retire', '--source', 'Test Card']);
      final s = _source(out);
      expect(s['active'], isFalse);
      expect(s['walletDefault'], isFalse);
      expect(s['retiredAt'], isNotNull);
      expect(await h.records.paymentSourceByNickname('Test Card'), isNull);
      await _ok(h, [
        'source',
        'add',
        '--nickname',
        'Test Card',
        '--kind',
        'card',
      ]);
    });

    test('old records keep their link; new links are refused', () async {
      final h = await _seeded();
      final card = (await h.records.paymentSourceByNickname('Test Card'))!;
      await h.records.addEntries([_entry(card.id)]);
      await _ok(h, ['source', 'retire', '--source', 'Test Card']);

      final shown = await _ok(h, [
        'record',
        'show',
        '--transaction',
        'tx-test-1',
      ]);
      final source =
          (shown['record']! as Map)['paymentSource']! as Map<String, Object?>;
      expect(source['id'], card.id);
      expect(source['active'], isFalse);

      await _fails(h, [
        'record', 'update', '--transaction', 'tx-test-1', '--source', //
        'Test Card',
      ], 'payment_source_inactive');
    });

    test('refuses a source that active cards draw from', () async {
      final h = await _seeded();
      final out = await _fails(h, [
        'source',
        'retire',
        '--source',
        'Test Bank',
      ], 'payment_source_in_use');
      final card = (await h.records.paymentSourceByNickname('Test Card'))!;
      expect(errorOf(out)['details'], [card.id]);
    });

    test('--dry-run retires nothing; a retired source cannot retire', () async {
      final h = await _seeded();
      final out = await _ok(h, [
        'source',
        'retire',
        '--source',
        'Test Card',
        '--dry-run',
      ]);
      expect(_source(out)['active'], isFalse);
      expect(await h.records.paymentSourceByNickname('Test Card'), isNotNull);
      await _ok(h, ['source', 'retire', '--source', 'Test Card']);
      await _fails(h, [
        'source',
        'retire',
        '--source',
        'Test Card',
      ], 'payment_source_inactive');
    });
  });

  test('source commands open the record store', () async {
    final h = Harness()
      ..recordsError = const RecordStoreException(
        RecordStoreErrors.storeBusy,
        'made-up busy store',
      );
    await _fails(h, ['source', 'list'], 'store_busy');
    expect(h.recordsOpened, 1);
  });
}

EntryRecord _entry(String sourceId) {
  final t = DateTime.utc(2030, 1, 1, 8);
  return EntryRecord(
    id: '00000000-0000-4000-8000-000000000101',
    createdAt: t,
    updatedAt: t,
    status: EntryStatus.committed,
    spendeeUserId: 'user-test-1',
    batchId: 'batch-test-1',
    spendeeWalletId: 'wallet-test-1',
    spendeeTransactionId: 'tx-test-1',
    type: EntryType.expense,
    amount: -12345,
    currency: 'CZK',
    date: '2030-01-15',
    spendeeCategoryId: 'category-test-1',
    paymentSourceId: sourceId,
  );
}
