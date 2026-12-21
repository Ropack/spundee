/// ČNB exchange rates for the gains report (TREK-104, ADR-0022): the daily
/// foreign exchange market rates from api.cnb.cz, cached outside the
/// repository, and the uniform yearly rate (jednotný kurz, § 38 odst. 7
/// ZDP).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'decimal.dart';
import 'errors.dart';
import 'tax_calendar.dart';
import 'values.dart';

/// The ČNB API that serves a whole year of daily rates.
final cnbBaseUri = Uri.parse('https://api.cnb.cz');

const _cnbYearPath = '/cnbapi/exrates/daily-year';

/// Uniform rates published by GFŘ (CZK per unit). They win over the value
/// computed from the daily rates; the computed value is shown next to them.
/// Sources: Pokyn GFŘ-D-66 (tax year 2024), Pokyn GFŘ-D-75 (2025);
/// docs/research/cz-securities-tax.md section 5.
const publishedUniformRates = <int, Map<String, String>>{
  2024: {'EUR': '25.16', 'USD': '23.28', 'GBP': '29.78'},
  2025: {'EUR': '24.66', 'USD': '21.84', 'GBP': '28.80'},
};

const publishedUniformSources = <int, String>{
  2024: 'Pokyn GFŘ-D-66',
  2025: 'Pokyn GFŘ-D-75',
};

/// A uniform rate of one currency and tax year.
class UniformRate {
  UniformRate({
    required this.currency,
    required this.year,
    required this.rate,
    required this.source,
    required this.computed,
    required this.months,
  });

  final String currency;
  final int year;

  /// CZK per unit, the rate the report uses.
  final Dec rate;

  /// The GFŘ pokyn, or `computed` when GFŘ has not published it (yet).
  final String source;

  /// The average of the month-end rates, rounded to 2 places like the
  /// published rates; `null` when no month-end rate is known yet.
  final Dec? computed;

  /// Months whose month-end rate was known for [computed]; fewer than 12
  /// means the computed rate is provisional.
  final int months;

  bool get provisional => source == 'computed' && months < 12;

  Map<String, Object?> toJson() => {
    'currency': currency,
    'year': year,
    'rate': rate.toString(),
    'source': source,
    'computed': computed?.toString(),
    'monthsKnown': months,
    'provisional': provisional,
  };
}

/// Daily ČNB rates of the loaded years, CZK per one unit.
class CnbRates {
  CnbRates(Map<String, Map<Day, Dec>> rates, {required this.years})
    : _rates = {
        for (final e in rates.entries)
          e.key: (e.value.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key))),
      },
      latest = rates.values
          .expand((m) => m.keys)
          .fold<Day?>(null, (a, b) => a == null || b > a ? b : a);

  /// Rates from the ČNB API's `daily-year` responses (`{"rates": [...]}`).
  factory CnbRates.fromApiYears(Map<int, Map<String, Object?>> responses) {
    final rates = <String, Map<Day, Dec>>{};
    for (final response in responses.values) {
      final list = response['rates'];
      if (list is! List) _badResponse('no "rates" list');
      for (final item in list) {
        if (item is! Map) _badResponse('a rate is not an object');
        final code = item['currencyCode'];
        final amount = item['amount'];
        final rate = item['rate'];
        final validFor = item['validFor'];
        if (code is! String ||
            amount is! num ||
            rate is! num ||
            validFor is! String) {
          _badResponse('a rate lacks currencyCode, amount, rate or validFor');
        }
        rates.putIfAbsent(code, () => {})[Day.parse(validFor)] =
            Dec.from(rate) / Dec.from(amount);
      }
    }
    return CnbRates(rates, years: responses.keys.toSet());
  }

  final Map<String, List<MapEntry<Day, Dec>>> _rates;

  /// Years whose daily rates were loaded.
  final Set<int> years;

  /// The newest day with a published rate.
  final Day? latest;

  /// The ČNB rate valid on [day]: the rate published that working day, or
  /// for a Saturday, Sunday or public holiday the rate of the last working
  /// day before it (ČNB: rates are published each working day at about
  /// 14:30 "s platností pro aktuální pracovní den a pro případnou
  /// následující sobotu, neděli či státní svátek"). CZK is 1; GBX (pence)
  /// is the GBP rate / 100.
  Dec daily(String currency, Day day) {
    if (currency == 'CZK') return Dec.one;
    if (currency == 'GBX') return daily('GBP', day) / Dec.fromInt(100);
    if (!years.contains(day.year)) {
      throw InvestException(
        'rate_missing',
        'ČNB rates of ${day.year} were not loaded.',
      );
    }
    final list = _rates[currency];
    if (list == null || list.isEmpty) {
      throw InvestException(
        'rate_missing',
        'ČNB publishes no daily rate for $currency.',
      );
    }
    final last = latest!;
    if (day > last) {
      // Valid only if every day after the newest rate is a weekend: a
      // working day without a rate means it is not published yet.
      for (var d = last.addDays(1); d <= day; d = d.addDays(1)) {
        if (!d.isWeekend) {
          throw InvestException(
            'rate_missing',
            'The ČNB rate for $day is not published yet (newest: $last). '
                'Run the report again after 14:30 on a working day.',
          );
        }
      }
    }
    // Last entry on or before [day].
    var lo = 0;
    var hi = list.length - 1;
    var found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (list[mid].key <= day) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (found < 0) {
      throw InvestException(
        'rate_missing',
        'No ČNB rate for $currency on or before $day was loaded.',
      );
    }
    return list[found].value;
  }

  /// The uniform rate of [currency] for tax [year] (§ 38 odst. 7: the
  /// average of the rates for the last day of each month). The published
  /// GFŘ value is used when known; otherwise the computed one, rounded to 2
  /// places, which is provisional while some month-end rates are missing.
  UniformRate uniform(String currency, int year) {
    if (currency == 'CZK') {
      return UniformRate(
        currency: currency,
        year: year,
        rate: Dec.one,
        source: 'CZK',
        computed: Dec.one,
        months: 12,
      );
    }
    if (currency == 'GBX') {
      final gbp = uniform('GBP', year);
      final hundred = Dec.fromInt(100);
      return UniformRate(
        currency: currency,
        year: year,
        rate: gbp.rate / hundred,
        source: gbp.source,
        computed: gbp.computed == null ? null : gbp.computed! / hundred,
        months: gbp.months,
      );
    }
    final values = <Dec>[];
    for (var month = 1; month <= 12; month++) {
      final lastDay = Day.fromUtcDate(DateTime.utc(year, month + 1, 0));
      if (latest == null || lastDay > latest!) break;
      values.add(daily(currency, lastDay));
    }
    final computed = values.isEmpty
        ? null
        : (sumDec(values) / Dec.fromInt(values.length)).round(2);
    final published = publishedUniformRates[year]?[currency];
    if (published != null) {
      return UniformRate(
        currency: currency,
        year: year,
        rate: Dec.parse(published),
        source: publishedUniformSources[year]!,
        computed: computed,
        months: values.length,
      );
    }
    if (computed == null) {
      throw InvestException(
        'rate_missing',
        'No month-end ČNB rate of $year is known yet for $currency.',
      );
    }
    return UniformRate(
      currency: currency,
      year: year,
      rate: computed,
      source: 'computed',
      computed: computed,
      months: values.length,
    );
  }
}

Never _badResponse(String what) => throw InvestException(
  'unexpected_response',
  'The ČNB rates API returned an unexpected response ($what).',
);

/// Loads the ČNB `daily-year` files, cached as
/// `<directory>\daily-<year>.json` (outside the repository). A year that
/// ended before it was fetched is complete and never fetched again; the
/// current year is fetched again when the cached copy is older than
/// [maxAge].
class CnbRateLoader {
  CnbRateLoader({
    required this.httpClient,
    required this.directory,
    DateTime Function()? clock,
    Uri? baseUri,
    this.maxAge = const Duration(hours: 1),
  }) : _clock = clock ?? DateTime.now,
       _base = baseUri ?? cnbBaseUri;

  final http.Client httpClient;

  /// Cache folder; `null` keeps nothing (tests).
  final String? directory;
  final DateTime Function() _clock;
  final Uri _base;
  final Duration maxAge;

  int requests = 0;

  /// Loads [years] (later than the current year are skipped: no rates).
  Future<CnbRates> load(Iterable<int> years) async {
    final now = _clock().toUtc();
    final responses = <int, Map<String, Object?>>{};
    for (final year in years.toSet()) {
      if (year > now.year) continue;
      responses[year] = await _year(year, now);
    }
    return CnbRates.fromApiYears(responses);
  }

  Future<Map<String, Object?>> _year(int year, DateTime now) async {
    final file = directory == null
        ? null
        : File('$directory${Platform.pathSeparator}daily-$year.json');
    Map<String, Object?>? cached;
    if (file != null && file.existsSync()) {
      try {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map<String, Object?> && decoded['rates'] is List) {
          cached = decoded;
        }
      } on FormatException {
        cached = null; // A broken cache file is fetched again.
      }
    }
    if (cached != null) {
      final fetchedAt = DateTime.tryParse('${cached['fetchedAt']}');
      final complete =
          fetchedAt != null && pragueDay(fetchedAt) > Day(year, 12, 31);
      final fresh =
          fetchedAt != null && now.difference(fetchedAt.toUtc()) < maxAge;
      if (complete || fresh) return cached;
    }
    final Map<String, Object?> fetched;
    try {
      fetched = await _fetch(year);
    } on InvestException {
      if (cached != null) return cached; // Offline: use what is cached.
      rethrow;
    }
    final stored = {'fetchedAt': utcText(now), 'year': year, ...fetched};
    if (file != null) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode(stored));
    }
    return stored;
  }

  Future<Map<String, Object?>> _fetch(int year) async {
    final uri = _base.replace(
      path: _cnbYearPath,
      queryParameters: {'year': '$year', 'lang': 'EN'},
    );
    http.Response response;
    try {
      requests++;
      response = await httpClient
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 60));
    } on Object catch (e) {
      if (e is! http.ClientException && e is! TimeoutException) rethrow;
      throw InvestException(
        'network_error',
        'Could not reach the ČNB rates API (api.cnb.cz).',
      );
    }
    if (response.statusCode != 200) {
      throw InvestException(
        'http_error',
        'The ČNB rates API answered ${response.statusCode} for year $year.',
      );
    }
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      _badResponse('not JSON');
    }
    if (body is! Map<String, Object?> || body['rates'] is! List) {
      _badResponse('no "rates" list');
    }
    return {'rates': body['rates']};
  }
}
