/// Made-up ČNB `daily-year` responses for tests.
library;

import 'package:spundee_invest/spundee_invest.dart';

/// A made-up `daily-year` response: every weekday of [year] until [until]
/// (except [skip]) with USD = 20 + month / 10, GBP = 30, EUR = 25, HUF 100 = 6.
Map<String, Object?> yearResponse(
  int year, {
  Day? until,
  Set<Day> skip = const {},
}) => {
  'rates': [
    for (var day = Day(year, 1, 1); day.year == year; day = day.addDays(1))
      if (!day.isWeekend &&
          !skip.contains(day) &&
          (until == null || day <= until)) ...[
        {
          'currencyCode': 'USD',
          'amount': 1,
          'validFor': '$day',
          'rate': 20 + day.month / 10,
        },
        {'currencyCode': 'GBP', 'amount': 1, 'validFor': '$day', 'rate': 30},
        {'currencyCode': 'EUR', 'amount': 1, 'validFor': '$day', 'rate': 25},
        {'currencyCode': 'HUF', 'amount': 100, 'validFor': '$day', 'rate': 6},
      ],
  ],
};
