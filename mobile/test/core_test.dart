import 'package:flutter_test/flutter_test.dart';
import 'package:queens_game/core.dart';
import 'package:queens_game/rating.dart';

void main() {
  test('generator: unique solution for all sizes', () {
    for (var size = minSize; size <= maxSize; size++) {
      for (final seed in [1, 42, 2026]) {
        final p = generate(size: size, seed: seed);
        final sols = findSolutions(size, p.regions, limit: 2);
        expect(sols.length, 1, reason: 'size=$size seed=$seed');
        expect(sols.single, p.solution);
      }
    }
  });

  test('daily puzzle is deterministic', () {
    final a = dailyPuzzle(day: DateTime(2026, 12, 18));
    final b = dailyPuzzle(day: DateTime(2026, 12, 18));
    expect(a.solution, b.solution);
    expect(a.regions, b.regions);
  });

  test('checkPlacement detects conflicts and completion', () {
    final p = generate(size: 6, seed: 7);
    final crowns = {for (var r = 0; r < 6; r++) r * 6 + p.solution[r]};
    expect(checkPlacement(p, crowns).complete, isTrue);
    final bad = {...crowns, 0};
    expect(checkPlacement(p, bad).ok, isFalse);
  });

  test('rating resets daily and league derives from today', () {
    final rating = DailyRating();
    rating.add(250, day: DateTime(2026, 12, 18));
    expect(rating.todayPoints(day: DateTime(2026, 12, 18)), 250);
    expect(rating.league(day: DateTime(2026, 12, 18)), 'Bronze');
    expect(rating.todayPoints(day: DateTime(2026, 12, 19)), 0);
    expect(rating.league(day: DateTime(2026, 12, 19)), 'Wood');
  });

  test('score: daily bonus and penalties', () {
    final plain = scoreResult(size: 8, seconds: 60);
    final daily = scoreResult(size: 8, seconds: 60, daily: true);
    expect(daily, greaterThan(plain));
    expect(scoreResult(size: 8, seconds: 60, hints: 2), lessThan(plain));
  });
}
