import 'dart:convert';
import 'dart:math';

import 'package:spundee_ledger/cli.dart';
import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:test/test.dart';

import 'fake_spendee.dart';

/// Runs the CLI against the fake Spendee backend.
class Harness {
  Harness({Map<String, String> env = const {}, String? token = 'refresh-0'})
    : store = MemoryTokenStore(token) {
    cli = LedgerCli(
      backend: SpendeeBackend(fake.client, store),
      journal: journal,
      io: CliIo(
        environment: env,
        readFile: (path) async => files[path] ?? (throw StateError(path)),
        readStdin: () async => stdinText,
        prompt: (_) => promptAnswer,
        promptSecret: (_) => secretAnswer,
      ),
      out: lines.add,
      clock: () => DateTime.utc(2026, 11, 30, 19, 5, 7),
      random: Random(1),
    );
  }

  final fake = FakeSpendee();
  final journal = MemoryBatchJournal();
  final MemoryTokenStore store;
  late final LedgerCli cli;
  final lines = <String>[];
  final files = <String, String>{};
  String stdinText = '';
  String? promptAnswer;
  String? secretAnswer;

  Future<(int, Map<String, Object?>)> run(List<String> args) async {
    lines.clear();
    final code = await cli.run(args);
    expect(lines, hasLength(1), reason: 'exactly one JSON line on stdout');
    expect(lines.single.codeUnits.every((c) => c < 128), isTrue);
    return (code, (jsonDecode(lines.single) as Map).cast<String, Object?>());
  }
}

Map<String, Object?> errorOf(Map<String, Object?> out) =>
    (out['error']! as Map).cast<String, Object?>();

List<Map<String, Object?>> listOf(Map<String, Object?> out, String key) => [
  for (final item in out[key]! as List) (item as Map).cast<String, Object?>(),
];

void main() {
  test('help prints usage', () async {
    final (code, out) = await Harness().run(['help']);
    expect(code, 0);
    expect(out['usage'], contains('undo-batch'));
  });

  test('unknown command is a usage error', () async {
    final (code, out) = await Harness().run(['frobnicate']);
    expect(code, 2);
    expect(errorOf(out)['code'], 'usage');
  });

  test('not logged in is reported as JSON', () async {
    final (code, out) = await Harness(token: null).run(['wallets']);
    expect(code, 1);
    expect(errorOf(out)['code'], 'not_logged_in');
  });

  group('login', () {
    test('uses the terminal prompts and stores the token', () async {
      final h = Harness(token: null)
        ..promptAnswer = 'test@example.com'
        ..secretAnswer = 'secret';
      final (code, out) = await h.run(['login']);
      expect(code, 0);
      expect((out['account']! as Map)['userId'], 'user-1');
      expect(h.store.token, isNotNull);
      expect(h.lines.single, isNot(contains('secret')));
      expect(h.lines.single, isNot(contains(h.store.token)));
    });

    test('reads the test credentials from the environment', () async {
      final h = Harness(
        token: null,
        env: {
          'SPENDEE_TEST_EMAIL': 'test@example.com',
          'SPENDEE_TEST_PASSWORD': 'secret',
        },
      );
      final (code, _) = await h.run(['login']);
      expect(code, 0);
    });

    test('fails without a terminal or environment', () async {
      final (code, out) = await Harness(token: null).run(['login']);
      expect(code, 1);
      expect(errorOf(out)['code'], 'login_needs_terminal');
    });
  });

  test('wallets and categories', () async {
    final h = Harness();
    final (_, wallets) = await h.run(['wallets']);
    expect(listOf(wallets, 'wallets').map((w) => w['name']), [
      'Hotovost',
      'Bank',
    ]);
    final (_, active) = await h.run(['categories']);
    expect(listOf(active, 'categories'), hasLength(2));
    final (_, all) = await h.run(['categories', '--all']);
    expect(listOf(all, 'categories'), hasLength(3));
    expect(h.lines.single, contains('J\\u00eddlo'));
  });

  group('list', () {
    test('converts the local date range and renders transactions', () async {
      final h = Harness();
      h.fake.queryResponses['wallet-cash'] = fixture(
        'run_query_transactions.json',
      );
      final (code, out) = await h.run([
        'list',
        '--from',
        '2026-11-29',
        '--to',
        '2026-11-30',
        '--wallet',
        'hotovost',
      ]);
      expect(code, 0);
      expect(out['wallet'], 'wallet-cash');
      expect(h.fake.queries, hasLength(1));
      final body = h.fake.queries.single.body;
      expect(body, contains('2026-11-28T23:00:00.000Z'));
      expect(body, contains('2026-11-30T23:00:00.000Z'));
      final txs = listOf(out, 'transactions');
      expect(txs.first, {
        'id': 'tx-2',
        'wallet': 'wallet-cash',
        'walletName': 'Hotovost',
        'type': 'regular',
        'category': 'cat-food',
        'categoryName': 'Jídlo a pití',
        'amount': '-42.5',
        'currency': 'CZK',
        'date': '2026-11-29',
        'time': '12:00',
        'madeAt': '2026-11-29T11:00:00.000Z',
      });
      expect(txs.last['time'], '17:23');
    });

    test('validates the range', () async {
      final h = Harness();
      var (code, out) = await h.run(['list', '--from', '2026-11-30']);
      expect(code, 2);
      (code, out) = await h.run([
        'list',
        '--from',
        '2026-12-01',
        '--to',
        '2026-11-30',
      ]);
      expect(errorOf(out)['code'], 'invalid_range');
      (code, out) = await h.run([
        'list',
        '--from',
        '2026-11-31',
        '--to',
        '2026-12-01',
      ]);
      expect(errorOf(out)['code'], 'invalid_date');
    });
  });

  group('create', () {
    const input = '''
{"wallet": "Hotovost", "transactions": [
  {"category": "jídlo a pití", "amount": 150, "date": "2026-11-29", "note": " Oběd "},
  {"category": "cat-salary", "amount": "1000,5", "date": "2026-11-30", "time": "08:15"}
]}''';

    test('dry run resolves names and writes nothing', () async {
      final h = Harness()..files['in.json'] = input;
      final (code, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['dryRun'], isTrue);
      expect(out['batch'], startsWith('b20261130-190507-'));
      final txs = listOf(out, 'transactions');
      expect(txs.first.containsKey('id'), isFalse);
      expect(txs.first['amount'], '-150');
      expect(txs.first['note'], 'Oběd');
      expect(txs.first['category'], 'cat-food');
      expect(txs.first['madeAt'], '2026-11-29T11:00:00.000Z');
      expect(txs.last['amount'], '1000.5');
      expect(txs.last['time'], '08:15');
      expect(h.fake.commits, isEmpty);
    });

    test('writes one commit with the given batch id', () async {
      final h = Harness()..stdinText = input;
      final (code, out) = await h.run([
        'create',
        '--file',
        '-',
        '--batch',
        'trip-1',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['batch'], 'trip-1');
      expect(listOf(out, 'transactions').first['id'], isNotEmpty);
      expect(h.fake.commits, hasLength(1));
      final record = h.journal.records['trip-1']!;
      expect(record.userId, 'user-1');
      expect(record.transactions, listOf(out, 'transactions'));

      h.stdinText = input;
      final (again, error) = await h.run([
        'create',
        '--file',
        '-',
        '--batch',
        'trip-1',
      ]);
      expect(again, 1);
      expect(errorOf(error)['code'], 'batch_exists');
      expect(h.fake.commits, hasLength(1));
    });

    test('dry run does not touch the journal', () async {
      final h = Harness()..files['in.json'] = input;
      await h.run(['create', '--file', 'in.json', '--dry-run']);
      expect(h.journal.records, isEmpty);
    });

    test('accepts a single object with --wallet', () async {
      final h = Harness()
        ..files['one.json'] =
            '{"category": "cat-food", "amount": 99.9, "date": "2026-11-30"}';
      final (code, out) = await h.run([
        'create',
        '--file',
        'one.json',
        '--wallet',
        'wallet-cash',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['count'], 1);
    });

    test('reports every invalid item and writes nothing', () async {
      final h = Harness()
        ..files['bad.json'] = jsonEncode([
          {
            'wallet': 'Hotovost',
            'category': 'cat-food',
            'amount': -5,
            'date': '2026-11-30',
          },
          {
            'wallet': 'Bank',
            'category': 'cat-food',
            'amount': 5,
            'date': '2026-11-30',
          },
          {
            'wallet': 'Hotovost',
            'category': 'Nope',
            'amount': 5,
            'date': '2026-11-30',
          },
          {
            'wallet': 'Hotovost',
            'category': 'Old',
            'amount': 5,
            'date': '2026-11-30',
          },
          {
            'wallet': 'Hotovost',
            'category': 'cat-food',
            'amount': 5,
            'date': '30.11.',
          },
          {
            'wallet': 'Hotovost',
            'category': 'cat-food',
            'amount': 5,
            'date': '2026-11-30',
            'payee': 'x',
          },
          {'category': 'cat-food', 'amount': 5, 'date': '2026-11-30'},
        ]);
      final (code, out) = await h.run(['create', '--file', 'bad.json']);
      expect(code, 1);
      final error = errorOf(out);
      expect(error['code'], 'invalid_input');
      final codes = [
        for (final d in error['details']! as List) (d as Map)['code'],
      ];
      expect(codes, [
        'invalid_amount',
        'wallet_read_only',
        'unknown_category',
        'unknown_category',
        'invalid_date',
        'unknown_field',
        'missing_field',
      ]);
      expect(h.fake.commits, isEmpty);
    });

    test('rejects invalid JSON and batch ids', () async {
      final h = Harness()..files['x.json'] = '{';
      var (_, out) = await h.run(['create', '--file', 'x.json']);
      expect(errorOf(out)['code'], 'invalid_json');
      h.files['x.json'] = input;
      (_, out) = await h.run(['create', '--file', 'x.json', '--batch', 'a b']);
      expect(errorOf(out)['code'], 'invalid_batch');
    });
  });

  group('delete', () {
    test('resolves the wallet and deletes the ids', () async {
      final h = Harness();
      h.fake.existing.addAll(['tx-1', 'tx-2']);
      final (code, out) = await h.run([
        'delete',
        '--wallet',
        'Hotovost',
        '--id',
        'tx-1',
        '--id',
        'tx-2',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(out['count'], 2);
      final writes = h.fake.commits.single['writes']! as List;
      expect(writes, hasLength(2));
    });

    test('reports missing ids and deletes nothing', () async {
      final h = Harness();
      h.fake.existing.add('tx-1');
      final (code, out) = await h.run([
        'delete',
        '--wallet',
        'Hotovost',
        '--id',
        'tx-1',
        '--id',
        'gone',
      ]);
      expect(code, 1);
      expect(errorOf(out)['code'], 'not_found');
      expect(errorOf(out)['details'], ['gone']);
      expect(h.fake.commits, isEmpty);
    });
  });

  group('batches', () {
    const input =
        '[{"wallet": "Hotovost", "category": "cat-food", "amount": 1, '
        '"date": "2026-11-30"}, {"wallet": "Hotovost", "category": '
        '"cat-food", "amount": 2, "date": "2026-11-30"}]';

    Future<(Harness, List<String>)> created() async {
      final h = Harness()..files['in.json'] = input;
      final (_, out) = await h.run([
        'create',
        '--file',
        'in.json',
        '--batch',
        'b1',
      ]);
      final ids = [
        for (final t in listOf(out, 'transactions')) t['id']! as String,
      ];
      return (h, ids);
    }

    test('list --batch shows what still exists', () async {
      final (h, ids) = await created();
      h.fake.existing.add(ids.first);
      final (code, out) = await h.run(['list', '--batch', 'b1']);
      expect(code, 0, reason: h.lines.single);
      expect(listOf(out, 'transactions').single['id'], ids.first);
      expect(listOf(out, 'missing').single['id'], ids.last);
    });

    test('undo-batch deletes the remaining transactions once', () async {
      final (h, ids) = await created();
      h.fake.existing.add(ids.first);
      var (code, out) = await h.run([
        'undo-batch',
        '--batch',
        'b1',
        '--dry-run',
      ]);
      expect(code, 0, reason: h.lines.single);
      expect(h.fake.commits, hasLength(1), reason: 'only the create');
      expect(h.journal.records['b1']!.undoneAt, isNull);

      (code, out) = await h.run(['undo-batch', '--batch', 'b1']);
      expect(code, 0, reason: h.lines.single);
      expect(listOf(out, 'deleted').single['id'], ids.first);
      expect(listOf(out, 'alreadyGone').single['id'], ids.last);
      final deletes = h.fake.commits.last['writes']! as List;
      expect(deletes, hasLength(1));
      expect(h.journal.records['b1']!.undoneAt, isNotNull);

      final (_, listed) = await h.run(['batches']);
      final batch = listOf(listed, 'batches').single;
      expect(batch['batch'], 'b1');
      expect(batch['count'], 2);
      expect(batch['undoneAt'], isNotNull);
    });

    test('unknown batch and foreign account are refused', () async {
      final (h, _) = await created();
      var (code, out) = await h.run(['undo-batch', 'nope']);
      expect(code, 1);
      expect(errorOf(out)['code'], 'unknown_batch');
      final record = h.journal.records['b1']!;
      h.journal.records['b1'] = BatchRecord(
        batch: 'b1',
        createdAt: record.createdAt,
        userId: 'someone-else',
        transactions: record.transactions,
      );
      (code, out) = await h.run(['undo-batch', 'b1']);
      expect(errorOf(out)['code'], 'wrong_account');
      expect(h.fake.commits, hasLength(1));
    });
  });
}
