import 'package:spundee_records/spundee_records.dart';
import 'package:test/test.dart';

import 'fixtures.dart';
import 'store_contract.dart';

void main() {
  group('MemoryRecordStore', () {
    runStoreContract(
      (clock, newId) async => MemoryRecordStore(clock: clock, newId: newId),
    );
  });

  group('isJointEntry', () {
    test('override wins, then the source, then false', () {
      final joint = fakeSource(1, joint: true);
      expect(isJointEntry(fakeEntry(1), joint), isTrue);
      expect(isJointEntry(fakeEntry(1, jointOverride: false), joint), isFalse);
      expect(isJointEntry(fakeEntry(1, jointOverride: true), null), isTrue);
      expect(isJointEntry(fakeEntry(1), null), isFalse);
    });
  });

  test('newRecordId gives distinct lowercase v4 UUIDs', () {
    final pattern = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    );
    final ids = List.generate(200, (_) => newRecordId());
    expect(ids.every(pattern.hasMatch), isTrue);
    expect(ids.toSet(), hasLength(200));
  });
}
