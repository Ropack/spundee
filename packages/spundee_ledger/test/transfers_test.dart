/// Transfers between two wallets of the account: the adapter's document
/// shapes (the web app's `saveTransfer`, docs/research/spendee-api.md) and
/// the CLI contract. Made-up data only.
library;

import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:test/test.dart';

import 'fake_spendee.dart';
import 'harness.dart';

const _docs = 'projects/spendee-app/databases/(default)/documents';

NewTransaction _leg(
  String id,
  String wallet,
  int amount,
  String otherId,
  String otherWallet, {
  DateTime? madeAt,
  String? category,
  String? note,
}) => NewTransaction(
  id: id,
  walletId: wallet,
  categoryId: category,
  amountMinor: amount,
  madeAt: madeAt ?? DateTime.utc(2026, 11, 30, 11),
  timezoneOffsetSeconds: 3600,
  note: note,
  linked: TransactionRef(walletId: otherWallet, id: otherId),
);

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

void main() {
  group('SpendeeLedger', () {
    late FakeSpendee fake;
    late SpendeeLedger ledger;

    setUp(() {
      fake = FakeSpendee();
      ledger = SpendeeLedger(
        FirestoreClient(
          fake.client,
          const SpendeeSession(idToken: 'id-token', userUuid: 'user-1'),
        ),
        newId: () => 'unused',
      );
    });

    test('reads both legs of a transfer with their links', () async {
      fake.queryResponses['wallet-cash:'] = fixture('run_query_transfer.json');
      final txs = await ledger.transactions(
        from: DateTime.utc(2026, 11, 29, 23),
        to: DateTime.utc(2026, 11, 30, 23),
        walletId: 'wallet-cash',
      );
      final out = txs.first;
      expect(out.type, 'transfer');
      expect(out.isTransfer, isTrue);
      expect(out.categoryId, isNull);
      expect(out.amount, '-500');
      expect(
        out.linked,
        const TransactionRef(walletId: 'wallet-savings', id: 'tx-in'),
      );
      expect(out.safeToDelete, isTrue);
      final into = txs.last;
      expect(into.walletId, 'wallet-savings');
      expect(into.linked, out.ref);
    });

    test('a transfer without a link (one-way) is not safe to delete', () {
      final oneWay = LedgerTransaction(
        id: 't',
        walletId: 'wallet-cash',
        type: 'transfer',
        amount: '-5',
        madeAt: DateTime.utc(2026),
        timezoneOffsetSeconds: 3600,
        modelVersion: 1,
      );
      expect(oneWay.safeToDelete, isFalse);
    });

    test('writes both legs in one commit in the web app shape', () async {
      await ledger.create([
        _leg('tx-out', 'wallet-cash', -50000, 'tx-in', 'wallet-savings'),
        _leg('tx-in', 'wallet-savings', 50000, 'tx-out', 'wallet-cash'),
      ]);
      final writes = fake.commits.single['writes']! as List;
      expect(writes, hasLength(2));
      expect(writes.first, {
        'update': {
          'name': '$_docs/users/user-1/wallets/wallet-cash/transactions/tx-out',
          'fields': {
            'type': {'stringValue': 'transfer'},
            'note': {'stringValue': ''},
            'linkedTransactionPath': {
              'stringValue':
                  'users/user-1/wallets/wallet-savings/transactions/'
                  'tx-in',
            },
            'amount': {'stringValue': '-500'},
            'usdValue': {
              'mapValue': {
                'fields': {
                  'exchangeRate': {'stringValue': '0.04464286'},
                  'amount': {'stringValue': '-22.32142857'},
                },
              },
            },
            'madeAt': {'timestampValue': '2026-11-30T11:00:00.000Z'},
            'madeAtTimezone': {'stringValue': 'Europe/Prague'},
            'madeAtTimezoneOffset': {'integerValue': '3600'},
            'path': {
              'mapValue': {
                'fields': {
                  'user': {'stringValue': 'user-1'},
                  'wallet': {'stringValue': 'wallet-cash'},
                  'transaction': {'stringValue': 'tx-out'},
                },
              },
            },
            'author': {'stringValue': 'user-1'},
            'modelVersion': {'integerValue': '1'},
          },
        },
        'currentDocument': {'exists': false},
        'updateTransforms': [
          {'fieldPath': 'updatedAt', 'setToServerValue': 'REQUEST_TIME'},
        ],
      });
      final into = at(writes.last, ['update', 'fields'])! as Map;
      expect(at(into, ['amount', 'stringValue']), '500');
      expect(
        at(into, ['linkedTransactionPath', 'stringValue']),
        'users/user-1/wallets/wallet-cash/transactions/tx-out',
      );
      expect(into.containsKey('category'), isFalse);
      expect(into.containsKey('targetWallet'), isFalse);
    });

    test('writes the note on both legs', () async {
      await ledger.create([
        _leg('a', 'wallet-cash', -100, 'b', 'wallet-savings', note: 'ATM'),
        _leg('b', 'wallet-savings', 100, 'a', 'wallet-cash', note: 'ATM'),
      ]);
      final writes = fake.commits.single['writes']! as List;
      for (final w in writes) {
        expect(at(w, ['update', 'fields', 'note', 'stringValue']), 'ATM');
      }
    });

    test('refuses inconsistent transfer legs without writing', () async {
      Future<String> codeOf(List<NewTransaction> txs) async {
        try {
          await ledger.create(txs);
        } on LedgerException catch (e) {
          return e.code;
        }
        return 'ok';
      }

      final out = _leg('a', 'wallet-cash', -100, 'b', 'wallet-savings');
      final into = _leg('b', 'wallet-savings', 100, 'a', 'wallet-cash');
      expect(await codeOf([out]), 'invalid_transfer', reason: 'one leg');
      expect(
        await codeOf([
          out,
          _leg('b', 'wallet-savings', 90, 'a', 'wallet-cash'),
        ]),
        'invalid_transfer',
        reason: 'amounts',
      );
      expect(
        await codeOf([
          out,
          _leg(
            'b',
            'wallet-savings',
            100,
            'a',
            'wallet-cash',
            madeAt: DateTime.utc(2026, 11, 30, 12),
          ),
        ]),
        'invalid_transfer',
        reason: 'times',
      );
      expect(
        await codeOf([
          _leg('a', 'wallet-cash', -100, 'b', 'wallet-savings', category: 'c'),
          _leg('b', 'wallet-savings', 100, 'a', 'wallet-cash', category: 'c'),
        ]),
        'invalid_transfer',
        reason: 'category',
      );
      expect(
        await codeOf([
          _leg('a', 'wallet-cash', -100, 'b', 'wallet-eur'),
          _leg('b', 'wallet-eur', 100, 'a', 'wallet-cash'),
        ]),
        'currency_mismatch',
      );
      expect(
        await codeOf([
          _leg('a', 'wallet-cash', -100, 'b', 'wallet-bank'),
          _leg('b', 'wallet-bank', 100, 'a', 'wallet-cash'),
        ]),
        'wallet_read_only',
      );
      expect(fake.commits, isEmpty);
      expect(await codeOf([out, into]), 'ok');
    });
  });

  group('CLI', () {
    const transfer =
        '{"type": "transfer", "from": "Hotovost", "to": "Spořicí", '
        '"amount": 500, "date": "2026-11-30", "time": "12:00", '
        '"note": " ATM "}';

    test('create previews a transfer as one entry from -> to', () async {
      final h = Harness()..files['in.json'] = transfer;
      final (code, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['count'], 1);
      expect(listOf(out, 'transactions').single, {
        'type': 'transfer',
        'from': {'wallet': 'wallet-cash', 'walletName': 'Hotovost'},
        'to': {'wallet': 'wallet-savings', 'walletName': 'Spořicí'},
        'amount': '500',
        'currency': 'CZK',
        'date': '2026-11-30',
        'time': '12:00',
        'madeAt': '2026-11-30T11:00:00.000Z',
        'note': 'ATM',
      });
      expect(h.fake.commits, isEmpty);
      expect(h.journal.records, isEmpty);
    });

    test('create writes both legs with regular transactions and journals '
        'them; undo-batch deletes both legs', () async {
      final h = Harness()
        ..files['in.json'] =
            '[{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
            '"date": "2026-11-30"}, $transfer]';
      final (code, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--batch',
        'bt',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['count'], 2);
      final shown = listOf(out, 'transactions').last;
      final from = (shown['from']! as Map).cast<String, Object?>();
      final to = (shown['to']! as Map).cast<String, Object?>();
      final writes = h.fake.commits.single['writes']! as List;
      expect(writes, hasLength(3), reason: 'regular + two transfer legs');
      expect(
        at(writes[1], ['update', 'name']),
        '$_docs/users/user-1/wallets/wallet-cash/transactions/${from['id']}',
      );
      expect(
        at(writes[2], ['update', 'name']),
        '$_docs/users/user-1/wallets/wallet-savings/transactions/${to['id']}',
      );
      final record = h.journal.records['bt']!;
      expect(record.status, BatchStatus.committed);
      expect(record.refs, hasLength(3));
      expect(
        record.refs.last,
        TransactionRef(walletId: 'wallet-savings', id: to['id']! as String),
      );

      _storeLastCommit(h.fake);
      final (listed, batch) = await h.run(['list', '--batch', 'bt']);
      expect(listed, 0, reason: h.lines.single);
      final legs = listOf(batch, 'transactions').skip(1).toList();
      expect(legs.first['transfer'], {
        'direction': 'out',
        'otherWallet': 'wallet-savings',
        'otherWalletName': 'Spořicí',
        'otherId': to['id'],
      });
      expect((legs.last['transfer']! as Map)['direction'], 'in');

      final (undone, result) = await h.run(['undo-batch', '--batch', 'bt']);
      expect(undone, 0, reason: h.lines.single);
      expect(result['count'], 3);
      final deletes = [
        for (final w in h.fake.commits.last['writes']! as List)
          (w as Map)['delete'],
      ];
      expect(deletes, [
        for (final w in writes) at(w, ['update', 'name']),
      ]);
    });

    test('delete of one leg deletes the other leg too', () async {
      final h = Harness();
      h.fake.addDocuments('run_query_transfer.json');
      final (code, out) = await h.run([
        'delete',
        '--wallet',
        'Spořicí',
        '--id',
        'tx-in',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['count'], 2);
      expect(out['deleted'], [
        {'wallet': 'wallet-savings', 'id': 'tx-in'},
        {'wallet': 'wallet-cash', 'id': 'tx-out'},
      ]);
      expect(listOf(out, 'otherTransferLegs').single['amount'], '-500');
      expect(h.fake.commits, isEmpty);

      final (deleted, _) = await h.run([
        'delete',
        '--wallet',
        'Spořicí',
        '--id',
        'tx-in',
      ]);
      expect(deleted, 0, reason: h.lines.single);
      expect(h.fake.commits.single['writes'], [
        {
          'delete':
              '$_docs/users/user-1/wallets/wallet-savings/transactions/'
              'tx-in',
          'currentDocument': {'exists': true},
        },
        {
          'delete':
              '$_docs/users/user-1/wallets/wallet-cash/transactions/'
              'tx-out',
          'currentDocument': {'exists': true},
        },
      ]);
    });

    test('a leg whose other leg is gone is not deleted', () async {
      final h = Harness();
      h.fake.addDocuments('run_query_transfer.json');
      h.fake.documents.remove(
        '$_docs/users/user-1/wallets/wallet-cash/transactions/tx-out',
      );
      final (code, out) = await h.run([
        'delete',
        '--wallet',
        'Spořicí',
        '--id',
        'tx-in',
      ]);
      expect(code, 1);
      expect(errorOf(out)['code'], 'unpaired_transfer');
      expect(h.fake.commits, isEmpty);
    });

    test('list marks both legs of a transfer', () async {
      final h = Harness();
      h.fake.queryResponses['wallet-cash:'] = fixture(
        'run_query_transfer.json',
      );
      final (code, out) = await h.run([
        'list',
        '--from',
        '2026-11-30',
        '--to',
        '2026-11-30',
        '--wallet',
        'Hotovost',
      ]);
      expect(code, 0, reason: h.lines.single);
      final legs = listOf(out, 'transactions');
      expect(legs.first['type'], 'transfer');
      expect(legs.first['transfer'], {
        'direction': 'out',
        'otherWallet': 'wallet-savings',
        'otherWalletName': 'Spořicí',
        'otherId': 'tx-in',
      });
      expect(legs.first.containsKey('note'), isFalse, reason: 'empty note');
    });

    test('rejects invalid transfers without writing', () async {
      Future<Object?> errorFor(String json) async {
        final h = Harness()..files['in.json'] = json;
        final (code, out) = await h.run(['create', '--file', 'in.json']);
        expect(code, 1);
        expect(h.fake.commits, isEmpty);
        final details = errorOf(out)['details']! as List;
        return (details.single as Map)['code'];
      }

      expect(
        await errorFor(
          '{"type": "transfer", "from": "Hotovost", "to": "Euro", '
          '"amount": 5, "date": "2026-11-30"}',
        ),
        'currency_mismatch',
      );
      expect(
        await errorFor(
          '{"type": "transfer", "from": "Hotovost", "to": "Hotovost", '
          '"amount": 5, "date": "2026-11-30"}',
        ),
        'invalid_transfer',
      );
      expect(
        await errorFor(
          '{"type": "transfer", "from": "Bank", "to": "Hotovost", '
          '"amount": 5, "date": "2026-11-30"}',
        ),
        'wallet_read_only',
      );
      expect(
        await errorFor(
          '{"type": "transfer", "to": "Hotovost", "amount": 5, '
          '"date": "2026-11-30"}',
        ),
        'missing_field',
      );
      expect(
        await errorFor(
          '{"type": "transfer", "from": "Hotovost", "to": "Spořicí", '
          '"amount": -5, "date": "2026-11-30"}',
        ),
        'invalid_amount',
      );
      expect(
        await errorFor(
          '{"type": "transfer", "from": "Hotovost", "to": "Spořicí", '
          '"amount": 5, "date": "2026-11-30", "labels": ["work"]}',
        ),
        'invalid_input',
      );
      expect(
        await errorFor(
          '{"type": "transfer", "from": "Hotovost", "to": "Spořicí", '
          '"amount": 5, "date": "2026-11-30", "wallet": "Hotovost"}',
        ),
        'unknown_field',
      );
      expect(
        await errorFor(
          '{"type": "move", "wallet": "Hotovost", "category": "cat-food", '
          '"amount": 5, "date": "2026-11-30"}',
        ),
        'invalid_input',
      );
    });
  });
}
