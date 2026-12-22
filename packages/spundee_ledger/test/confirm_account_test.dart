import 'package:test/test.dart';

import 'harness.dart';

void main() {
  const input =
      '{"wallet": "Hotovost", "category": "cat-food", "amount": "10", '
      '"date": "2026-11-30"}';

  test('create needs a confirmed account, a dry run does not', () async {
    final h = Harness()..files['t.json'] = input;
    h.confirmedAccount.account = null;

    final (dryCode, _) = await h.run([
      'create',
      '--file',
      't.json',
      '--dry-run',
    ]);
    expect(dryCode, 0, reason: h.lines.single);

    final (code, out) = await h.run(['create', '--file', 't.json']);
    expect(code, 1);
    expect(errorOf(out)['code'], 'account_not_confirmed');
    expect(await h.journal.list(), isEmpty);
  });

  test('one confirmation covers later writes', () async {
    final h = Harness()..files['t.json'] = input;
    h.confirmedAccount.account = null;
    expect((await h.run(['whoami'])).$2['confirmation'], isNull);

    final (code, out) = await h.run([
      'confirm-account',
      '--user-id',
      'user-1',
      '--mode',
      'test',
    ]);
    expect(code, 0, reason: h.lines.single);
    expect(out['confirmed'], containsPair('email', 'test@example.com'));
    expect(
      (await h.run(['whoami'])).$2['confirmation'],
      containsPair('mode', 'test'),
    );
    for (var i = 0; i < 2; i++) {
      final (createCode, _) = await h.run(['create', '--file', 't.json']);
      expect(createCode, 0, reason: h.lines.single);
    }
  });

  test('another login is not covered', () async {
    final h = Harness()..secretAnswer = 'google-pasted';
    await h.run(['login', '--google']);
    expect((await h.run(['whoami'])).$2['confirmation'], isNull);
  });

  test('refuses another account and incomplete arguments', () async {
    final h = Harness();
    h.confirmedAccount.account = null;
    final (code, out) = await h.run([
      'confirm-account',
      '--user-id',
      'user-g',
      '--mode',
      'real',
    ]);
    expect(code, 1);
    expect(errorOf(out)['code'], 'wrong_account');
    expect(h.confirmedAccount.account, isNull);
    expect((await h.run(['confirm-account', '--mode', 'test'])).$1, 2);
    expect(
      (await h.run(['confirm-account', '--user-id', 'user-1', '--mode', 'x']))
          .$1,
      2,
    );
  });
}
