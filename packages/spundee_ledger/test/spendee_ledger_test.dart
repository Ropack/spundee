import 'dart:convert';

import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:test/test.dart';

import 'fake_spendee.dart';

void main() {
  late FakeSpendee fake;
  late MemoryTokenStore store;

  setUp(() {
    fake = FakeSpendee();
    store = MemoryTokenStore();
  });

  group('SpendeeAuth', () {
    test(
      'signIn logs in to Spendee and stores only the refresh token',
      () async {
        final session = await SpendeeAuth(
          fake.client,
          store,
        ).signIn('test@example.com', 'secret');
        expect(session.userUuid, 'user-1');
        expect(fake.spendeeLoginCalled, isTrue);
        expect(store.token, 'refresh-1');
        final login = fake.requests.firstWhere(
          (r) => r.url.host == 'api.spendee.com',
        );
        expect(login.url.path, '/v3/auth/login');
        expect(login.headers['Spendee-Platform'], 'web');
        expect(
          jsonDecode(login.body),
          containsPair('timezone', 'Europe/Prague'),
        );
      },
    );

    test('signIn reports a wrong password', () async {
      await expectLater(
        SpendeeAuth(fake.client, store).signIn('test@example.com', 'wrong'),
        throwsA(
          isA<LedgerException>()
              .having((e) => e.code, 'code', 'login_failed')
              .having(
                (e) => e.message,
                'message',
                contains('INVALID_PASSWORD'),
              ),
        ),
      );
      expect(store.token, isNull);
    });

    test('session refreshes the stored token without a new login', () async {
      final fake = FakeSpendee(claimAfterLogin: false);
      store.token = 'refresh-0';
      final session = await SpendeeAuth(fake.client, store).session();
      expect(session.userUuid, 'user-1');
      expect(fake.spendeeLoginCalled, isFalse);
      expect(store.token, 'refresh-1', reason: 'rotated token is kept');
    });

    test(
      'session repeats the Spendee login when the claim is missing',
      () async {
        store.token = 'refresh-0';
        final session = await SpendeeAuth(fake.client, store).session();
        expect(session.userUuid, 'user-1');
        expect(fake.spendeeLoginCalled, isTrue);
        expect(fake.refreshCount, 2);
      },
    );

    test('session fails clearly without or with a revoked login', () async {
      await expectLater(
        SpendeeAuth(fake.client, store).session(),
        throwsA(
          isA<LedgerException>().having((e) => e.code, 'code', 'not_logged_in'),
        ),
      );
      store.token = 'revoked';
      await expectLater(
        SpendeeAuth(fake.client, store).session(),
        throwsA(
          isA<LedgerException>().having((e) => e.code, 'code', 'login_expired'),
        ),
      );
    });
  });

  group('SpendeeLedger', () {
    late SpendeeLedger ledger;

    setUp(() {
      var n = 0;
      ledger = SpendeeLedger(
        FirestoreClient(
          fake.client,
          const SpendeeSession(idToken: 'id-token', userUuid: 'user-1'),
        ),
        newId: () => 'new-${++n}',
      );
    });

    test('reads wallets and categories', () async {
      final wallets = await ledger.wallets();
      expect(wallets.map((w) => w.name), [
        'Hotovost',
        'Bank',
        'Spořicí',
        'Euro',
      ]);
      expect(wallets.map((w) => w.writable), [true, false, true, true]);
      final categories = await ledger.categories();
      expect(categories.first.name, 'Jídlo a pití');
      expect(categories.first.image, 2);
      expect(categories.last.isActive, isFalse);
      expect(fake.requests.first.headers['Authorization'], 'Bearer id-token');
    });

    test('queries transactions by madeAt range per wallet', () async {
      fake.queryResponses['wallet-cash'] = fixture(
        'run_query_transactions.json',
      );
      final txs = await ledger.transactions(
        from: DateTime.utc(2026, 11, 28, 23),
        to: DateTime.utc(2026, 11, 30, 23),
      );
      expect(fake.queries, hasLength(4), reason: 'one query per wallet');
      expect(
        fake.queries.first.url.path,
        endsWith('/users/user-1/wallets/wallet-cash:runQuery'),
      );
      final query = jsonDecode(fake.queries.first.body) as Map;
      final filters = at(query, [
        'structuredQuery',
        'where',
        'compositeFilter',
        'filters',
      ]) as List;
      expect(at(filters.first, ['fieldFilter', 'value']), {
        'timestampValue': '2026-11-28T23:00:00.000Z',
      });
      expect(txs.map((t) => t.id), [
        'tx-2',
        'tx-1',
      ], reason: 'sorted by madeAt');
      expect(txs.first.amount, '-42.5');
      expect(txs.last.note, 'Test oběd');
      expect(txs.last.walletId, 'wallet-cash');
    });

    test('creates transactions in exactly the web app shape', () async {
      final created = await ledger.create([
        NewTransaction(
          id: ledger.newId(),
          walletId: 'wallet-cash',
          categoryId: 'cat-food',
          amountMinor: -15000,
          madeAt: DateTime.utc(2026, 11, 30, 11),
          timezoneOffsetSeconds: 3600,
          note: 'Oběd',
        ),
        NewTransaction(
          id: ledger.newId(),
          walletId: 'wallet-cash',
          categoryId: 'cat-salary',
          amountMinor: 100000,
          madeAt: DateTime.utc(2026, 11, 30, 11),
          timezoneOffsetSeconds: 3600,
        ),
      ]);
      expect(created.map((t) => t.id), ['new-1', 'new-2']);
      expect(fake.commits, hasLength(1), reason: 'one atomic commit');
      final writes = fake.commits.single['writes'] as List;
      final first = writes.first as Map;
      expect(
        at(first, ['update', 'name']),
        'projects/spendee-app/databases/(default)/documents/users/user-1/'
        'wallets/wallet-cash/transactions/new-1',
      );
      expect(first['currentDocument'], {'exists': false});
      expect(first['updateTransforms'], [
        {'fieldPath': 'updatedAt', 'setToServerValue': 'REQUEST_TIME'},
      ]);
      final fields = at(first, ['update', 'fields']) as Map;
      expect(fields['type'], {'stringValue': 'regular'});
      expect(fields['amount'], {'stringValue': '-150'});
      expect(fields['note'], {'stringValue': 'Oběd'});
      expect(fields['madeAt'], {'timestampValue': '2026-11-30T11:00:00.000Z'});
      expect(fields['madeAtTimezone'], {'stringValue': 'Europe/Prague'});
      expect(fields['madeAtTimezoneOffset'], {'integerValue': '3600'});
      expect(fields['modelVersion'], {'integerValue': '1'});
      expect(fields['author'], {'stringValue': 'user-1'});
      // Spendee's security rules reject any field the web app does not
      // write (verified: HTTP 403), so the set of fields is fixed.
      expect(fields.keys.toSet(), {
        'type',
        'category',
        'note',
        'amount',
        'usdValue',
        'madeAt',
        'madeAtTimezone',
        'madeAtTimezoneOffset',
        'path',
        'author',
        'modelVersion',
      });
      expect(fields['usdValue'], {
        'mapValue': {
          'fields': {
            // 1 / 22.4 and -150 / 22.4, rounded to 8 decimals.
            'exchangeRate': {'stringValue': '0.04464286'},
            'amount': {'stringValue': '-6.69642857'},
          },
        },
      });
      expect(at(fields, ['path', 'mapValue', 'fields', 'transaction']), {
        'stringValue': 'new-1',
      });
      final second = at(writes.last, ['update', 'fields']) as Map;
      expect(
        second.containsKey('note'),
        isFalse,
        reason: 'empty fields are omitted',
      );
      expect(second['amount'], {'stringValue': '1000'});
    });

    test('refuses to write to a bank wallet', () async {
      await expectLater(
        ledger.create([
          NewTransaction(
            id: ledger.newId(),
            walletId: 'wallet-bank',
            categoryId: 'cat-food',
            amountMinor: -100,
            madeAt: DateTime.utc(2026, 11, 30),
            timezoneOffsetSeconds: 3600,
          ),
        ]),
        throwsA(
          isA<LedgerException>().having(
            (e) => e.code,
            'code',
            'wallet_read_only',
          ),
        ),
      );
      await expectLater(
        ledger.delete([const TransactionRef(walletId: 'wallet-bank', id: 'x')]),
        throwsA(
          isA<LedgerException>().having(
            (e) => e.code,
            'code',
            'wallet_read_only',
          ),
        ),
      );
      expect(fake.commits, isEmpty);
    });

    test('deletes with a delete write that requires the document', () async {
      await ledger.delete([
        const TransactionRef(walletId: 'wallet-cash', id: 'tx-1'),
        const TransactionRef(walletId: 'wallet-cash', id: 'tx-2'),
      ]);
      final writes = fake.commits.single['writes'] as List;
      expect(writes.first, {
        'delete':
            'projects/spendee-app/databases/(default)/documents/users/user-1/'
            'wallets/wallet-cash/transactions/tx-1',
        'currentDocument': {'exists': true},
      });
      expect(writes, hasLength(2));
    });

    test('finds existing transactions with one batchGet', () async {
      fake.existing.add('tx-1');
      final found = await ledger.find([
        const TransactionRef(walletId: 'wallet-cash', id: 'tx-1'),
        const TransactionRef(walletId: 'wallet-cash', id: 'gone'),
      ]);
      expect(found.map((t) => t.id), ['tx-1']);
      final request = fake.requests.single;
      expect(request.url.path, endsWith('/documents:batchGet'));
      expect(jsonDecode(request.body), {
        'documents': [
          'projects/spendee-app/databases/(default)/documents/users/user-1/'
              'wallets/wallet-cash/transactions/tx-1',
          'projects/spendee-app/databases/(default)/documents/users/user-1/'
              'wallets/wallet-cash/transactions/gone',
        ],
      });
    });

    test('reports a commit with an unknown outcome as write_unknown', () async {
      NewTransaction tx() => NewTransaction(
        id: ledger.newId(),
        walletId: 'wallet-cash',
        categoryId: 'cat-food',
        amountMinor: -100,
        madeAt: DateTime.utc(2026, 11, 30),
        timezoneOffsetSeconds: 3600,
      );
      fake.dropCommit = true;
      await expectLater(
        ledger.create([tx()]),
        throwsA(
          isA<LedgerException>().having((e) => e.code, 'code', 'write_unknown'),
        ),
      );
      fake
        ..dropCommit = false
        ..commitStatus = 503;
      await expectLater(
        ledger.create([tx()]),
        throwsA(
          isA<LedgerException>().having((e) => e.code, 'code', 'write_unknown'),
        ),
      );
      fake.commitStatus = 400;
      await expectLater(
        ledger.create([tx()]),
        throwsA(
          isA<LedgerException>().having((e) => e.code, 'code', 'write_failed'),
        ),
      );
    });

    test('reports transport errors on reads as network_error', () async {
      fake.offline = true;
      await expectLater(
        ledger.wallets(),
        throwsA(
          isA<LedgerException>().having((e) => e.code, 'code', 'network_error'),
        ),
      );
    });

    test('reads modelVersion for the delete safety check', () async {
      fake.existing.addAll(['tx-1', 'tx-t']);
      fake.overrides['tx-t'] = {
        'type': {'stringValue': 'transfer'},
      };
      final found = await ledger.find([
        const TransactionRef(walletId: 'wallet-cash', id: 'tx-1'),
        const TransactionRef(walletId: 'wallet-cash', id: 'tx-t'),
      ]);
      expect(found.first.modelVersion, 1);
      expect(found.first.safeToDelete, isTrue);
      expect(found.last.safeToDelete, isFalse);
    });

    test('reports Firestore errors with the HTTP status', () async {
      final ledger = SpendeeLedger(
        FirestoreClient(
          fake.client,
          const SpendeeSession(idToken: 'id-token', userUuid: 'other'),
        ),
      );
      await expectLater(
        ledger.wallets(),
        throwsA(
          isA<LedgerException>()
              .having((e) => e.code, 'code', 'read_failed')
              .having((e) => e.details, 'details', {'status': 404}),
        ),
      );
    });
  });
}
