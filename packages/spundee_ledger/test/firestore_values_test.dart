import 'package:spundee_ledger/src/spendee/firestore_values.dart';
import 'package:test/test.dart';

void main() {
  test('round-trips plain values', () {
    final value = <String, Object?>{
      's': 'text',
      'i': 3600,
      'b': true,
      'n': null,
      't': DateTime.utc(2026, 11, 30, 16, 23, 13),
      'm': {'user': 'u1'},
      'l': ['a', 1],
    };
    final encoded = encodeFields(value);
    expect(encoded['i'], {'integerValue': '3600'});
    expect(encoded['t'], {'timestampValue': '2026-11-30T16:23:13.000Z'});
    expect(decodeFields(encoded), value);
  });

  test('decodes server timestamps with fractional seconds', () {
    expect(
      decodeValue({'timestampValue': '2026-11-30T16:23:13.123456Z'}),
      DateTime.utc(2026, 11, 30, 16, 23, 13, 123, 456),
    );
  });
}
