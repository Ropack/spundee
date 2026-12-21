import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:spundee_invest/spundee_invest.dart';
import 'package:test/test.dart';

import 'fake_t212.dart';

String fixture(String name) => File('test/fixtures/$name').readAsStringSync();

void main() {
  late FakeT212 api;
  late InvestStore store;

  T212Client client() =>
      T212Client(api.client, T212Credentials('k', 's'), sleep: (_) async {});

  setUp(() {
    store = InvestStore.memory(clock: () => DateTime.utc(2030, 6, 1));
    api = FakeT212(
      orders: [
        // Newest first, as the API returns them.
        for (var i = 120; i > 0; i--)
          orderItem(
            orderId: 5000 + i,
            fillId: 9000 + i,
            filledAt: '2029-01-01T00:00:00.000Z',
            quantity: i,
          ),
        {
          // An order that was never filled.
          'order': {'id': 4999, 'side': 'BUY', 'status': 'CANCELLED'},
          'fill': null,
        },
      ],
      dividends: [dividendItem(reference: 'D1')],
      transactions: [
        transactionItem(reference: 'T2', type: 'WITHDRAW', amount: -50),
        transactionItem(reference: 'T1'),
      ],
    );
  });

  tearDown(() => store.close());

  group('sync', () {
    test('first sync pulls everything; a second adds nothing', () async {
      final first = await syncHistory(client(), store);
      expect(first[HistoryKind.trade]!.toJson(), containsPair('added', 120));
      expect(first[HistoryKind.trade]!.notFilled, 1);
      expect(first[HistoryKind.trade]!.pages, 3);
      expect(first[HistoryKind.trade]!.full, isTrue);
      expect(first[HistoryKind.dividend]!.toJson(), containsPair('added', 1));
      expect(
        first[HistoryKind.transaction]!.toJson(),
        containsPair('added', 2),
      );

      api.requests.clear();
      final second = await syncHistory(client(), store);
      for (final counts in second.values) {
        expect(counts.full, isFalse);
        expect(counts.outcomes[PutOutcome.added], isNull);
        expect(counts.outcomes[PutOutcome.updated], isNull);
      }
      // Incremental: stops after the first, fully known page.
      expect(second[HistoryKind.trade]!.pages, 1);
      expect(store.list(HistoryKind.trade), hasLength(120));
      expect(store.list(HistoryKind.transaction), hasLength(2));
    });

    test('incremental sync picks up new items at the top', () async {
      await syncHistory(client(), store);
      api.data['/api/v0/equity/history/transactions']!.insert(
        0,
        transactionItem(
          reference: 'T3',
          type: 'INTEREST_ON_FREE_CASH',
          amount: 0.5,
          dateTime: '2030-05-01T00:00:00Z',
        ),
      );
      final r = await syncHistory(client(), store);
      expect(r[HistoryKind.transaction]!.outcomes[PutOutcome.added], 1);
      expect(store.list(HistoryKind.transaction), hasLength(3));
    });

    test('an interrupted incremental sync leaves no gap', () async {
      await syncHistory(client(), store, kinds: [HistoryKind.trade]);
      expect(store.list(HistoryKind.trade), hasLength(120));
      // 70 new orders: more than one page (50) between two syncs.
      api.data['/api/v0/equity/history/orders']!.insertAll(0, [
        for (var i = 70; i > 0; i--)
          orderItem(
            orderId: 7000 + i,
            fillId: 8000 + i,
            filledAt: '2029-06-01T00:00:00.000Z',
          ),
      ]);
      // The incremental sync stores page 1, then page 2 fails.
      api.intercept = (r) => r.url.queryParameters['cursor'] == '50'
          ? http.Response('gone', 404)
          : null;
      await expectLater(
        syncHistory(client(), store, kinds: [HistoryKind.trade]),
        throwsA(isA<InvestException>()),
      );
      expect(store.list(HistoryKind.trade), hasLength(170));
      expect(store.syncState(HistoryKind.trade).syncStartedAt, isNotNull);

      // Page 1 is now fully known, but the next run must not stop there.
      api.intercept = null;
      final r = await syncHistory(client(), store, kinds: [HistoryKind.trade]);
      expect(r[HistoryKind.trade]!.full, isTrue);
      expect(r[HistoryKind.trade]!.outcomes[PutOutcome.added], 20);
      expect(store.list(HistoryKind.trade), hasLength(190));
      expect(store.syncState(HistoryKind.trade).syncStartedAt, isNull);

      // Back to incremental once a sync finished.
      final again = await syncHistory(
        client(),
        store,
        kinds: [HistoryKind.trade],
      );
      expect(again[HistoryKind.trade]!.full, isFalse);
      expect(again[HistoryKind.trade]!.pages, 1);
    });

    test('a changed API item updates its row', () async {
      await syncHistory(client(), store);
      api.data['/api/v0/equity/history/dividends']![0] = dividendItem(
        reference: 'D1',
        amount: 1.5,
      );
      final r = await syncHistory(client(), store, full: true);
      expect(r[HistoryKind.dividend]!.outcomes[PutOutcome.updated], 1);
      expect(store.list(HistoryKind.dividend).single['amount'], '1.5');
    });

    test('an unmappable item is kept raw and counted, not fatal', () async {
      api.data['/api/v0/equity/history/transactions']!.add({
        'reference': 'T9',
        'type': 'DEPOSIT',
        'amount': 'not a number',
        'dateTime': '2030-01-01T00:00:00Z',
      });
      final r = await syncHistory(client(), store);
      expect(r[HistoryKind.transaction]!.unmapped, 1);
      expect(store.hasRawApiItem(HistoryKind.transaction, 'T9'), isTrue);
    });

    test(
      'trade rows carry the itemised charges and normalised values',
      () async {
        api.data['/api/v0/equity/history/orders'] = [
          orderItem(orderId: 1, fillId: 2, side: 'SELL', quantity: 1.5),
        ];
        await syncHistory(client(), store, kinds: [HistoryKind.trade]);
        final t = store.list(HistoryKind.trade).single;
        expect(t['side'], 'SELL');
        expect(t['quantity'], '1.5');
        expect(t['price'], '100.5');
        expect(t['fxRate'], '0.92');
        expect(t['accountCurrency'], 'EUR');
        expect(t['instrumentCurrency'], 'USD');
        expect(t['apiOrderId'], '1');
        expect(t['filledAt'], '2030-03-01T14:30:05.120Z');
        expect(t['source'], 'api');
        expect(t['charges'], [
          {
            'name': 'CURRENCY_CONVERSION_FEE',
            'amount': '-0.28',
            'currency': 'EUR',
          },
        ]);
      },
    );
  });

  group('CSV', () {
    test('parses the fixture by header, skipping unknown actions', () {
      final r = parseActivityCsv(fixture('activity_statement.csv'));
      expect(r.rows.map((x) => x.kind), [
        HistoryKind.transaction,
        HistoryKind.trade,
        HistoryKind.trade,
        HistoryKind.dividend,
        HistoryKind.transaction,
        HistoryKind.transaction,
      ]);
      expect(r.skippedActions, {'Stock split open': 1});
      expect(r.rowCount, 7);
      expect(r.unusedColumns, containsAll(['Notes', 'Merchant name']));

      final sell = r.rows[2];
      expect(sell.fields['side'], 'SELL');
      expect(sell.fields['orderType'], 'LIMIT');
      expect(sell.fields['name'], 'Fake "Two" Inc');
      expect(sell.fields['realisedPnl'], '3.1');
      expect(sell.altApiMatch, ('apiOrderId', '1002'));

      final dividend = r.rows[3];
      expect(dividend.fields['type'], 'ORDINARY');
      expect(dividend.fields['withholdingTax'], '0.21');
      expect(dividend.fields['withholdingTaxCurrency'], 'USD');

      expect(r.rows[4].fields['type'], 'CARD_DEBIT');
      expect(r.rows[4].fields['amount'], '-12.5');
    });

    test('reads currencies from headers like "Total (EUR)"', () {
      final r = parseActivityCsv(
        fixture('activity_statement_header_currency.csv'),
      );
      final buy = r.rows.first;
      expect(buy.fields['name'], 'Fake, Three plc');
      expect(buy.fields['netValue'], '14.62');
      expect(buy.fields['accountCurrency'], 'EUR');
      expect(buy.charges.map((c) => (c.name, c.amount, c.currency)), [
        ('CURRENCY_CONVERSION_FEE', '0.02', 'EUR'),
        ('STAMP_DUTY_RESERVE_TAX', '0.07', 'EUR'),
      ]);
      expect(r.rows[1].fields['type'], 'WITHDRAW');
    });

    test('parseCsv handles CRLF, a BOM, quotes and line breaks in cells', () {
      expect(parseCsv('﻿a,b\r\n1,"x\r\ny ""q"""\r\n,\r\n'), [
        ['a', 'b'],
        ['1', 'x\r\ny "q"'],
        ['', ''],
      ]);
      expect(parseCsv('a\nb'), [
        ['a'],
        ['b'],
      ]);
      expect(() => parseCsv('a,"b'), throwsA(isA<InvestException>()));
    });

    test('rejects files that are not an activity statement', () {
      expect(
        () => parseActivityCsv('a,b\n1,2\n'),
        throwsA(
          isA<InvestException>().having((e) => e.code, 'code', 'csv_invalid'),
        ),
      );
      expect(
        () => parseActivityCsv('Action,Time\nDeposit\n'),
        throwsA(
          isA<InvestException>().having((e) => e.code, 'code', 'csv_invalid'),
        ),
      );
    });

    test('re-importing the same file adds nothing', () {
      final text = fixture('activity_statement.csv');
      final first = importCsv(store, text, fileName: 'a.csv');
      expect(first.toJson()['trade'], {'added': 2, 'matched': 0, 'already': 0});
      final second = importCsv(store, text, fileName: 'a.csv');
      expect(second.toJson()['trade'], {
        'added': 0,
        'matched': 0,
        'already': 2,
      });
      expect(second.toJson()['transaction'], {
        'added': 0,
        'matched': 0,
        'already': 3,
      });
      expect(store.list(HistoryKind.trade), hasLength(2));
    });

    test('dry run reports counts but keeps nothing', () {
      final r = importCsv(
        store,
        fixture('activity_statement.csv'),
        fileName: 'a.csv',
        dryRun: true,
      );
      expect(r.toJson()['trade'], {'added': 2, 'matched': 0, 'already': 0});
      expect(store.list(HistoryKind.trade), isEmpty);
      expect(store.status()['csvImports'], 0);
    });
  });

  group('API and CSV together do not double count', () {
    void useMatchingApiData() {
      api.data['/api/v0/equity/history/orders'] = [
        // Same fill as the CSV's "Market buy" (matched by match key).
        orderItem(orderId: 777, fillId: 1),
        // Same order as the CSV's "Limit sell" EOF1002 (matched by id),
        // with a fill time one second off.
        orderItem(
          orderId: 1002,
          fillId: 2,
          side: 'SELL',
          quantity: 1.5,
          isin: 'XS0000000002',
          filledAt: '2030-03-05T15:00:01.000Z',
        ),
      ];
      api.data['/api/v0/equity/history/dividends'] = [
        dividendItem(reference: 'D1'),
      ];
      api.data['/api/v0/equity/history/transactions'] = [
        transactionItem(
          reference: 'INT-1',
          type: 'INTEREST_ON_FREE_CASH',
          amount: 0.05,
          dateTime: '2030-04-04T01:00:00Z',
        ),
        transactionItem(reference: 'X-OTHER-REF'),
      ];
    }

    void expectMerged() {
      final trades = store.list(HistoryKind.trade);
      expect(trades, hasLength(2));
      expect(trades.map((t) => t['source']), everyElement('api+csv'));
      // API values win.
      expect(trades.first['fxRate'], '0.92');
      expect(trades.first['charges'], [
        {
          'name': 'CURRENCY_CONVERSION_FEE',
          'amount': '-0.28',
          'currency': 'EUR',
        },
      ]);
      expect(store.list(HistoryKind.dividend).single['source'], 'api+csv');
      final cash = store.list(HistoryKind.transaction);
      // Deposit (by match key), interest (by id), card debit (CSV only).
      expect(cash.map((t) => t['source']), ['api+csv', 'csv', 'api+csv']);
      expect(cash.map((t) => t['type']), [
        'DEPOSIT',
        'CARD_DEBIT',
        'INTEREST_ON_FREE_CASH',
      ]);
    }

    test('API first, then CSV', () async {
      useMatchingApiData();
      await syncHistory(client(), store);
      final r = importCsv(
        store,
        fixture('activity_statement.csv'),
        fileName: 'a.csv',
      );
      expect(r.toJson()['trade'], {'added': 0, 'matched': 2, 'already': 0});
      expect(r.toJson()['dividend'], {'added': 0, 'matched': 1, 'already': 0});
      expectMerged();
    });

    test('CSV first, then API', () async {
      useMatchingApiData();
      importCsv(store, fixture('activity_statement.csv'), fileName: 'a.csv');
      final r = await syncHistory(client(), store);
      // The sell's fill time differs by a second: it is found by the CSV
      // ID EOF1002, the buy by its match key.
      expect(r[HistoryKind.trade]!.outcomes[PutOutcome.matched], 2);
      expect(r[HistoryKind.dividend]!.outcomes[PutOutcome.matched], 1);
      expect(r[HistoryKind.transaction]!.outcomes[PutOutcome.matched], 2);
      expectMerged();
    });
  });

  test('list filters by year, ISIN and side', () async {
    importCsv(store, fixture('activity_statement.csv'), fileName: 'a.csv');
    importCsv(
      store,
      fixture('activity_statement_header_currency.csv'),
      fileName: 'b.csv',
    );
    expect(store.list(HistoryKind.trade, year: 2030), hasLength(3));
    expect(store.list(HistoryKind.trade, year: 2029), isEmpty);
    expect(
      store.list(HistoryKind.trade, isin: 'XS0000000003').single['ticker'],
      'FAKE3',
    );
    expect(store.list(HistoryKind.trade, side: 'SELL'), hasLength(1));
    expect(
      store.list(HistoryKind.transaction, type: 'CARD_DEBIT'),
      hasLength(1),
    );
  });

  test('status shows counts and API field names, never values', () async {
    await syncHistory(client(), store);
    final s = store.status();
    expect(s['transactions'], {
      'bySource': {'api': 2},
      'byType': {'DEPOSIT': 1, 'WITHDRAW': 1},
    });
    final names = (s['apiFieldNames'] as Map)['transaction'] as List;
    expect(names, ['amount', 'currency', 'dateTime', 'reference', 'type']);
    expect(s.toString(), isNot(contains('500')));
  });

  test('a file store survives reopening', () {
    final dir = Directory.systemTemp.createTempSync('invest_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}t.db';
    final s1 = InvestStore.open(path);
    importCsv(s1, fixture('activity_statement.csv'), fileName: 'a.csv');
    s1.close();
    final s2 = InvestStore.open(path);
    expect(s2.schemaVersion, 2);
    expect(s2.list(HistoryKind.trade), hasLength(2));
    s2.close();
  });
}
