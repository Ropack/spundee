@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:spundee_invest/spundee_invest.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late DpapiCredentialStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('invest_dpapi');
    store = DpapiCredentialStore(File('${dir.path}\\sub\\key.dpapi'));
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('round trip; the file holds no plain text', () async {
    expect(await store.exists(), isFalse);
    expect(await store.read(), isNull);
    await store.write(T212Credentials('made-up-key', 'made-up-secret'));
    expect(await store.exists(), isTrue);
    final bytes = store.file.readAsBytesSync();
    final asText = latin1.decode(bytes);
    expect(asText, isNot(contains('made-up')));
    expect(utf8.decode(bytes, allowMalformed: true), isNot(contains('made')));
    final back = (await store.read())!;
    expect((back.key, back.secret), ('made-up-key', 'made-up-secret'));

    await store.write(T212Credentials('second-key', 'second-secret'));
    expect((await store.read())!.key, 'second-key');

    await store.delete();
    expect(await store.exists(), isFalse);
  });

  test('a damaged file is reported, its content never shown', () async {
    store.file.parent.createSync(recursive: true);
    store.file.writeAsBytesSync([1, 2, 3, 4]);
    await expectLater(
      store.read(),
      throwsA(
        isA<InvestException>().having(
          (e) => e.code,
          'code',
          'key_store_corrupt',
        ),
      ),
    );
  });
}
