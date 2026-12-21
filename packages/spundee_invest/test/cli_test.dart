import 'dart:convert';
import 'dart:io';

import 'package:spundee_invest/spundee_invest.dart';
import 'package:test/test.dart';

import 'fake_t212.dart';

void main() {
  late FakeT212 api;
  late MemoryCredentialStore credentials;
  late InvestStore store;
  late List<String> lines;
  late List<String?> answers;

  InvestCli cli() => InvestCli(
    credentials: credentials,
    openStore: () => store,
    httpClient: api.client,
    io: InvestIo(
      readFile: (path) async {
        final f = File(path);
        if (!f.existsSync()) {
          throw InvestException('file_not_found', 'File "$path" not found.');
        }
        return f.readAsBytes();
      },
      promptSecret: (_) => answers.isEmpty ? null : answers.removeAt(0),
    ),
    out: lines.add,
    buildClient: (http, c) => T212Client(http, c, sleep: (_) async {}),
  );

  Future<Map<String, Object?>> run(List<String> args) async {
    lines.clear();
    await cli().run(args);
    expect(lines, hasLength(1), reason: 'exactly one JSON line');
    return jsonDecode(lines.single) as Map<String, Object?>;
  }

  setUp(() {
    api = FakeT212(
      orders: [orderItem(orderId: 1, fillId: 1)],
      transactions: [transactionItem(reference: 'T1')],
    );
    credentials = MemoryCredentialStore();
    store = InvestStore.memory();
    lines = [];
    answers = [];
  });

  tearDown(() => store.close());

  test('key set refuses without an interactive terminal', () async {
    final r = await run(['key', 'set']);
    expect(r['ok'], isFalse);
    expect((r['error'] as Map)['code'], 'no_terminal');
    expect(await credentials.exists(), isFalse);
  });

  test('key set stores the prompted key and never prints it', () async {
    answers = ['  the-key-123 ', 'the-secret-456'];
    final r = await run(['key', 'set']);
    expect(r['ok'], isTrue);
    expect(lines.single, isNot(contains('the-key')));
    expect(lines.single, isNot(contains('the-secret')));
    final c = (await credentials.read())!;
    expect((c.key, c.secret), ('the-key-123', 'the-secret-456'));
  });

  test('key set with an empty secret stores nothing', () async {
    answers = ['k', ''];
    final r = await run(['key', 'set']);
    expect((r['error'] as Map)['code'], 'key_empty');
    expect(await credentials.exists(), isFalse);
  });

  test('the key is never accepted as an argument', () async {
    final r = await run(['key', 'set', 'abc']);
    expect((r['error'] as Map)['code'], 'usage');
  });

  test('key check reports scopes per endpoint', () async {
    credentials = MemoryCredentialStore(T212Credentials('k', 's'));
    api.queued.add((403, {}, 'Scope( history:orders ) missing for API key'));
    final r = await run(['key', 'check']);
    expect(r['scopes'], {
      'history:orders': 'scope_missing',
      'history:dividends': 'ok',
      'history:transactions': 'ok',
      'portfolio': 'scope_missing', // the fake has no positions set
    });
  });

  test('sync without a key tells the owner how to set it', () async {
    final r = await run(['sync']);
    expect((r['error'] as Map)['code'], 'no_key');
    expect((r['error'] as Map)['message'], contains('key set'));
    expect(api.requests, isEmpty);
  });

  test('sync, status and list', () async {
    credentials = MemoryCredentialStore(T212Credentials('k', 's'));
    final s = await run(['sync']);
    expect(s['ok'], isTrue);
    expect((s['trade'] as Map)['added'], 1);
    expect((s['requests'] as Map)['requests'], 3);

    final again = await run(['sync']);
    expect((again['trade'] as Map)['added'], 0);
    expect((again['trade'] as Map)['unchanged'], 1);

    final status = await run(['status']);
    expect(status['keyStored'], isTrue);
    expect(((status['transactions'] as Map)['byType'] as Map), {'DEPOSIT': 1});

    final list = await run(['list', 'trades', '--year', '2030']);
    expect(list['count'], 1);
    expect(((list['items'] as List).single as Map)['isin'], 'XS0000000001');

    final bad = await run(['list', 'trades', '--side', 'HOLD']);
    expect((bad['error'] as Map)['code'], 'usage');
  });

  test('import-csv with --dry-run keeps nothing', () async {
    final r = await run([
      'import-csv',
      'test/fixtures/activity_statement.csv',
      '--dry-run',
    ]);
    expect(r['dryRun'], isTrue);
    expect(r['rows'], 7);
    expect(r['trade'], {'added': 2, 'matched': 0, 'already': 0});
    expect(store.list(HistoryKind.trade), isEmpty);
    final missing = await run(['import-csv', 'no/such.csv']);
    expect((missing['error'] as Map)['code'], 'file_not_found');
  });

  test('unknown command is a usage error with exit code 2', () async {
    lines.clear();
    expect(await cli().run(['order', 'buy']), 2);
  });

  test('the client makes GET requests only', () {
    // Read the source: no write verb is called on anything, whatever the
    // receiver is named, and no request object is built by hand. `delete`
    // is allowed only on receivers that are not HTTP clients (the key
    // store has a `delete`).
    final writeVerb = RegExp(
      r'\.\s*(post|put|patch|head|send|postUrl|putUrl|patchUrl|deleteUrl|'
      r'headUrl|openUrl)\s*\(',
    );
    final httpDelete = RegExp(
      r'\b\w*(http|client)\w*\s*\.\s*delete\s*\(',
      caseSensitive: false,
    );
    final handBuilt = RegExp(
      r'\b(Request|StreamedRequest|MultipartRequest|HttpClient)\s*\(',
    );
    for (final f in [
      ...Directory('lib').listSync(recursive: true),
      ...Directory('bin').listSync(recursive: true),
    ].whereType<File>()) {
      final text = f.readAsStringSync();
      for (final re in [writeVerb, httpDelete, handBuilt]) {
        expect(
          re.allMatches(text).map((m) => m.group(0)).toList(),
          isEmpty,
          reason: '${f.path}: ${re.pattern}',
        );
      }
    }
    // The patterns do catch the calls they are meant to catch.
    for (final bad in [
      'httpClient.post(uri)',
      'http.post(uri)',
      'client . put(uri)',
      '_http.send(request)',
      'http.delete(uri)',
      'http.StreamedRequest(\'POST\', uri)',
      'HttpClient()',
    ]) {
      expect(
        [writeVerb, httpDelete, handBuilt].any((re) => re.hasMatch(bad)),
        isTrue,
        reason: bad,
      );
    }
    expect(httpDelete.hasMatch('credentials.delete()'), isFalse);
  });
}
