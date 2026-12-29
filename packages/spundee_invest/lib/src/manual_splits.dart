/// Stock splits the owner adds by hand because the broker history lacks
/// them (ADR-0022). They live in a local file outside the repository.
library;

import 'decimal.dart';
import 'errors.dart';
import 'tax_calendar.dart';

/// One split from the owner's file: from [day] on, every [oldShares] shares
/// of [isin] became [newShares] shares (10:1 means ten new for one old).
class ManualSplit {
  ManualSplit(this.isin, this.day, this.newShares, this.oldShares) {
    if (!newShares.isPositive || !oldShares.isPositive) {
      throw ArgumentError('A split ratio needs two positive numbers.');
    }
  }

  final String isin;

  /// The first trade day (Europe/Prague) on the new share count. The split
  /// applies before every fill of that day.
  final Day day;
  final Dec newShares;
  final Dec oldShares;

  String get ratio => '$newShares:$oldShares';

  Map<String, Object?> toJson() => {
    'isin': isin,
    'day': '$day',
    'ratio': ratio,
  };
}

/// Parses the owner's splits file: one split per line as
/// `ISIN,YYYY-MM-DD,NEW:OLD` (for example `XS0000000001,2030-06-10,10:1`).
/// Blank lines, lines starting with `#` and a header line starting with
/// `isin` are skipped. Throws `splits_file_invalid` naming the line number
/// (never its content) when a line does not parse.
List<ManualSplit> parseManualSplits(String text) {
  final result = <ManualSplit>[];
  final lines = text.replaceAll('\r', '').split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.toLowerCase().startsWith('isin')) continue;
    Never invalid(String why) => throw InvestException(
      'splits_file_invalid',
      'Line ${i + 1} of the splits file: $why. Expected '
          '"ISIN,YYYY-MM-DD,NEW:OLD".',
    );
    final parts = line.split(',').map((p) => p.trim()).toList();
    if (parts.length != 3) invalid('three comma-separated fields needed');
    final isin = parts[0];
    if (!RegExp(r'^[A-Z]{2}[A-Z0-9]{9}[0-9]$').hasMatch(isin)) {
      invalid('not an ISIN');
    }
    final Day day;
    try {
      day = Day.parse(parts[1]);
    } on Object {
      invalid('not a date');
    }
    final ratio = parts[2].split(':');
    final Dec newShares;
    final Dec oldShares;
    try {
      if (ratio.length != 2) throw const FormatException();
      newShares = Dec.parse(ratio[0].trim());
      oldShares = Dec.parse(ratio[1].trim());
    } on Object {
      invalid('the ratio is not NEW:OLD');
    }
    if (!newShares.isPositive || !oldShares.isPositive) {
      invalid('the ratio needs two positive numbers');
    }
    if (newShares == oldShares) invalid('the ratio changes nothing');
    result.add(ManualSplit(isin, day, newShares, oldShares));
  }
  return result;
}
