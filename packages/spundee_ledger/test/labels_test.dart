/// Labels (Spendee's tags): the adapter's document shapes and the CLI
/// contract. Made-up data only.
library;

import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:test/test.dart';

import 'fake_spendee.dart';
import 'harness.dart';

const _docs = 'projects/spendee-app/databases/(default)/documents';

void main() {
  group('SpendeeLedger', () {
    late FakeSpendee fake;
    late SpendeeLedger ledger;

    setUp(() {
      fake = FakeSpendee();
      var n = 0;
      ledger = SpendeeLedger(
        FirestoreClient(
          fake.client,
          const SpendeeSession(idToken: 'id-token', userUuid: 'user-1'),
        ),
        newId: () => 'new-${++n}',
      );
    });

    test('reads labels', () async {
      final labels = await ledger.labels();
      expect(labels.map((l) => l.id), [
        'label-trip',
        'label-work',
        'label-car-1',
        'label-car-2',
      ]);
      expect(labels.first.name, 'Dovolená');
    });

    test('writes new labels, transactions and links in one commit', () async {
      await ledger.create(
        [
          NewTransaction(
            id: 'tx-a',
            walletId: 'wallet-cash',
            categoryId: 'cat-food',
            amountMinor: -15000,
            madeAt: DateTime.utc(2026, 11, 30, 11),
            timezoneOffsetSeconds: 3600,
            labelIds: const ['label-trip', 'label-new', 'label-trip'],
          ),
        ],
        newLabels: const [NewLabel(id: 'label-new', name: 'Chata')],
      );
      final writes = fake.commits.single['writes']! as List;
      expect(writes, hasLength(4), reason: 'label, transaction, 2 links');
      expect(writes.first, {
        'update': {
          'name': '$_docs/users/user-1/labels/label-new',
          'fields': {
            'text': {'stringValue': 'Chata'},
            'path': {
              'mapValue': {
                'fields': {
                  'user': {'stringValue': 'user-1'},
                  'label': {'stringValue': 'label-new'},
                },
              },
            },
            'modelVersion': {'integerValue': '1'},
          },
        },
        'currentDocument': {'exists': false},
        'updateTransforms': [
          {'fieldPath': 'updatedAt', 'setToServerValue': 'REQUEST_TIME'},
        ],
      });
      expect(
        at(writes[1], ['update', 'name']),
        '$_docs/users/user-1/wallets/wallet-cash/transactions/tx-a',
      );
      expect(writes[2], {
        'update': {
          'name':
              '$_docs/users/user-1/wallets/wallet-cash/transactions/tx-a/'
              'transactionLabels/new-1',
          'fields': {
            'label': {'stringValue': 'label-trip'},
            'author': {'stringValue': 'user-1'},
            'path': {
              'mapValue': {
                'fields': {
                  'user': {'stringValue': 'user-1'},
                  'wallet': {'stringValue': 'wallet-cash'},
                  'transaction': {'stringValue': 'tx-a'},
                  'transactionLabel': {'stringValue': 'new-1'},
                },
              },
            },
            'modelVersion': {'integerValue': '1'},
          },
        },
        'currentDocument': {'exists': false},
        'updateTransforms': [
          {'fieldPath': 'createdAt', 'setToServerValue': 'REQUEST_TIME'},
        ],
      });
      expect(
        at(writes[3], ['update', 'fields', 'label', 'stringValue']),
        'label-new',
      );
    });

    test('delete removes the label links in the same commit', () async {
      fake.labelled.add('tx-1');
      await ledger.delete([
        const TransactionRef(walletId: 'wallet-cash', id: 'tx-1'),
        const TransactionRef(walletId: 'wallet-cash', id: 'tx-2'),
      ]);
      final writes = fake.commits.single['writes']! as List;
      expect(writes, [
        {
          'delete':
              '$_docs/users/user-1/wallets/wallet-cash/transactions/tx-1/'
              'transactionLabels/link-tx-1',
        },
        {
          'delete': '$_docs/users/user-1/wallets/wallet-cash/transactions/tx-1',
          'currentDocument': {'exists': true},
        },
        {
          'delete': '$_docs/users/user-1/wallets/wallet-cash/transactions/tx-2',
          'currentDocument': {'exists': true},
        },
      ]);
    });

    test('refuses a commit over 500 writes', () async {
      final txs = [
        for (var i = 0; i < 200; i++)
          NewTransaction(
            id: 'tx-$i',
            walletId: 'wallet-cash',
            categoryId: 'cat-food',
            amountMinor: -100,
            madeAt: DateTime.utc(2026, 11, 30, 11),
            timezoneOffsetSeconds: 3600,
            labelIds: const ['label-trip', 'label-work'],
          ),
      ];
      await expectLater(
        ledger.check(txs),
        throwsA(
          isA<LedgerException>().having(
            (e) => e.code,
            'code',
            'batch_too_large',
          ),
        ),
      );
    });
  });

  group('CLI', () {
    test('labels lists id and name sorted by name', () async {
      final h = Harness();
      final (code, out) = await h.run(['labels']);
      expect(code, 0, reason: h.lines.single);
      expect(listOf(out, 'labels').map((l) => l['name']), [
        'auto',
        'Auto',
        'Dovolená',
        'work',
      ]);
      expect(listOf(out, 'labels').first['id'], 'label-car-1');
    });

    test('create resolves labels by id and name and journals them', () async {
      final h = Harness()
        ..files['in.json'] = '''
{"wallet": "Hotovost", "transactions": [
  {"category": "cat-food", "amount": 150, "date": "2026-11-29",
   "labels": ["dovolená", "label-work", "Dovolená"]},
  {"category": "cat-food", "amount": 20, "date": "2026-11-29"}
]}''';
      final (code, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--batch',
        'b1',
      ]);
      expect(code, 0, reason: h.lines.single);
      final txs = listOf(out, 'transactions');
      expect(txs.first['labels'], ['Dovolená', 'work']);
      expect(txs.last.containsKey('labels'), isFalse);
      expect(out.containsKey('newLabels'), isFalse);
      expect(h.journal.records['b1']!.transactions.first['labels'], [
        'Dovolená',
        'work',
      ]);
      final writes = h.fake.commits.single['writes']! as List;
      expect(writes, hasLength(4), reason: '2 transactions, 2 links');
    });

    test('create does not read labels when none are used', () async {
      final h = Harness()
        ..files['in.json'] =
            '{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
            '"date": "2026-11-29"}';
      final (code, _) = await h.run(['create', '--file', 'in.json']);
      expect(code, 0, reason: h.lines.single);
      expect(
        h.fake.requests.where((r) => r.url.path.endsWith('/labels')),
        isEmpty,
      );
    });

    test('an exact name wins over a case-insensitive duplicate', () async {
      final h = Harness()
        ..files['in.json'] =
            '{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
            '"date": "2026-11-29", "labels": ["Auto"]}';
      final (code, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(listOf(out, 'transactions').single['labels'], ['Auto']);

      h.files['in.json'] =
          '{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
          '"date": "2026-11-29", "labels": ["AUTO"]}';
      final (failed, error) = await h.run([
        'create',
        '--file',
        'in.json',
        '--dry-run',
      ]);
      expect(failed, 1);
      final details = errorOf(error)['details']! as List;
      expect((details.single as Map)['code'], 'ambiguous_label');
    });

    test('an unknown label fails unless named with --new-label', () async {
      final h = Harness()
        ..files['in.json'] =
            '{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
            '"date": "2026-11-29", "labels": ["chata", "work"]}';
      var (code, out) = await h.run(['create', '--file', 'in.json']);
      expect(code, 1);
      final details = errorOf(out)['details']! as List;
      expect((details.single as Map)['code'], 'unknown_label');
      expect(h.fake.commits, isEmpty);
      expect(h.journal.records, isEmpty);

      (code, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--new-label',
        ' Chata ',
        '--new-label',
        'unused',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['newLabels'], ['Chata']);
      expect(listOf(out, 'transactions').single['labels'], ['Chata', 'work']);
      expect(h.fake.commits, isEmpty);

      (code, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--new-label',
        'Chata',
        '--batch',
        'b2',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['newLabels'], ['Chata']);
      expect(h.journal.records['b2']!.newLabels, ['Chata']);
      final writes = h.fake.commits.single['writes']! as List;
      expect(at(writes.first, ['update', 'name']), contains('/labels/'));
      expect(writes, hasLength(4), reason: 'label, transaction, 2 links');
    });

    test('--new-label naming an existing label uses it', () async {
      final h = Harness()
        ..files['in.json'] =
            '{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
            '"date": "2026-11-29", "labels": ["Work"]}';
      final (code, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--new-label',
        'Work',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out.containsKey('newLabels'), isFalse);
      expect(listOf(out, 'transactions').single['labels'], ['work']);
    });

    test('labels must be an array of strings', () async {
      final h = Harness()
        ..files['in.json'] =
            '{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
            '"date": "2026-11-29", "labels": "work"}';
      final (code, out) = await h.run(['create', '--file', 'in.json']);
      expect(code, 1);
      final details = errorOf(out)['details']! as List;
      expect((details.single as Map)['code'], 'invalid_input');
    });

    test('undo-batch deletes the label links too', () async {
      final h = Harness()
        ..files['in.json'] =
            '{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
            '"date": "2026-11-29", "labels": ["work"]}';
      final (_, created) = await h.run([
        'create',
        '--file',
        'in.json',
        '--batch',
        'b3',
      ]);
      final id = listOf(created, 'transactions').single['id']! as String;
      h.fake.existing.add(id);
      h.fake.labelled.add(id);
      final (code, _) = await h.run(['undo-batch', '--batch', 'b3']);
      expect(code, 0, reason: h.lines.single);
      final writes = h.fake.commits.last['writes']! as List;
      expect(writes.first, {
        'delete':
            '$_docs/users/user-1/wallets/wallet-cash/transactions/$id/'
            'transactionLabels/link-$id',
      });
      expect(writes, hasLength(2));
    });
  });
}
