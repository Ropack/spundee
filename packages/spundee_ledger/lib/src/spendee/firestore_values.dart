/// Conversion between plain Dart values and Firestore REST typed values
/// (`{"stringValue": "x"}`, `{"mapValue": {"fields": {...}}}`, ...).
library;

import '../ledger.dart';

/// Decodes a Firestore REST `fields` map into plain Dart values.
Map<String, Object?> decodeFields(Object? fields) {
  if (fields == null) return {};
  final map = _asMap(fields);
  return {for (final e in map.entries) e.key: decodeValue(e.value)};
}

/// Decodes one Firestore REST typed value.
///
/// Timestamps become UTC [DateTime]s, integers become [int]s.
Object? decodeValue(Object? value) {
  final v = _asMap(value);
  if (v.isEmpty) return null;
  final MapEntry(:key, value: raw) = v.entries.first;
  switch (key) {
    case 'nullValue':
      return null;
    case 'stringValue':
    case 'referenceValue':
    case 'bytesValue':
      return raw as String;
    case 'booleanValue':
      return raw as bool;
    case 'integerValue':
      return int.parse('$raw');
    case 'doubleValue':
      return (raw as num).toDouble();
    case 'timestampValue':
      return DateTime.parse(raw as String).toUtc();
    case 'mapValue':
      return decodeFields(_asMap(raw)['fields']);
    case 'arrayValue':
      final values = _asMap(raw)['values'] as List<Object?>? ?? const [];
      return [for (final item in values) decodeValue(item)];
    case 'geoPointValue':
      return _asMap(raw);
  }
  throw LedgerException(
    'unexpected_response',
    'Unknown Firestore value type "$key".',
  );
}

/// Encodes a plain Dart value as a Firestore REST typed value.
///
/// Supported: `null`, [String], [bool], [int], [double], [DateTime] (as a
/// timestamp), [Map] with [String] keys and [List].
Map<String, Object?> encodeValue(Object? value) => switch (value) {
  null => {'nullValue': null},
  final String s => {'stringValue': s},
  final bool b => {'booleanValue': b},
  final int i => {'integerValue': '$i'},
  final double d => {'doubleValue': d},
  final DateTime t => {'timestampValue': _timestamp(t)},
  final Map<String, Object?> m => {
    'mapValue': {'fields': encodeFields(m)},
  },
  final List<Object?> l => {
    'arrayValue': {
      'values': [for (final item in l) encodeValue(item)],
    },
  },
  _ => throw ArgumentError.value(value, 'value', 'unsupported type'),
};

/// Encodes a map of plain Dart values as a Firestore REST `fields` map.
Map<String, Object?> encodeFields(Map<String, Object?> fields) => {
  for (final e in fields.entries) e.key: encodeValue(e.value),
};

String _timestamp(DateTime t) {
  final u = t.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  final ms = u.millisecond.toString().padLeft(3, '0');
  return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}'
      'T${two(u.hour)}:${two(u.minute)}:${two(u.second)}.${ms}Z';
}

Map<String, Object?> _asMap(Object? value) {
  if (value == null) return const {};
  if (value is Map<String, Object?>) return value;
  if (value is Map) return value.cast<String, Object?>();
  throw LedgerException(
    'unexpected_response',
    'Expected a JSON object, got: $value',
  );
}
