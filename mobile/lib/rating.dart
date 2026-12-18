/// Scoring, daily rating and leagues, ported from queens/rating.py.
/// Rating resets daily by construction: points are bucketed by date.
library;

import 'dart:math';

const List<List<Object>> leagues = [
  [1500, 'Diamond'],
  [1000, 'Platinum'],
  [650, 'Gold'],
  [400, 'Silver'],
  [200, 'Bronze'],
  [0, 'Wood'],
];

String leagueFor(int points) {
  for (final entry in leagues) {
    if (points >= (entry[0] as int)) return entry[1] as String;
  }
  return 'Wood';
}

int scoreResult({
  required int size,
  required double seconds,
  int hints = 0,
  int mistakes = 0,
  bool daily = false,
  int given = 0,
}) {
  const base = {5: 60, 6: 90, 7: 130, 8: 180, 9: 240, 10: 320, 11: 410, 12: 510};
  final par = 45 * pow(size - 4, 1.35).toDouble();
  final speedBonus = max(0.0, min(0.5, (par - seconds) / par));
  var points = (base[size] ?? 100) * (1.0 + speedBonus);
  points -= 15 * hints + 10 * mistakes + 10 * given; // given = head start
  if (daily) points *= 1.5;
  return max(10, points.round());
}

String dayKey(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class DailyRating {
  final Map<String, int> byDay;
  DailyRating([Map<String, int>? byDay]) : byDay = Map.of(byDay ?? {});

  int add(int points, {DateTime? day}) {
    final key = dayKey(day ?? DateTime.now());
    byDay[key] = (byDay[key] ?? 0) + points;
    return byDay[key]!;
  }

  /// A new date has no bucket yet -> rating has "reset" to 0.
  int todayPoints({DateTime? day}) => byDay[dayKey(day ?? DateTime.now())] ?? 0;

  String league({DateTime? day}) => leagueFor(todayPoints(day: day));
}
