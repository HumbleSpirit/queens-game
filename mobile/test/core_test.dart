import 'package:flutter_test/flutter_test.dart';
import 'package:queens_game/core.dart';
import 'package:queens_game/rating.dart';
import 'package:queens_game/themes.dart';

void main() {
  test('generator: unique solution for all sizes', () {
    for (var size = minSize; size <= maxSize; size++) {
      // 11/12 generation takes seconds; one seed keeps CI fast.
      for (final seed in size <= 10 ? [1, 42, 2026] : [42]) {
        final p = generate(size: size, seed: seed);
        final sols = findSolutions(size, p.regions, limit: 2);
        expect(sols.length, 1, reason: 'size=$size seed=$seed');
        expect(sols.single, p.solution);
      }
    }
  });

  test('shared RNG golden vector matches Python', () {
    // Same vector pinned in tests/test_queens.py: if either side changes
    // its PRNG/shuffle/seed, desktop and mobile daily boards diverge.
    final rng = SharedRng(42);
    expect([for (var i = 0; i < 5; i++) rng.nextU32()],
        [2581720956, 1925393290, 3661312704, 2876485805, 750819978]);
    expect(dailySeed(DateTime(2026, 12, 18), size: 8), 2892483288);
    final p = dailyPuzzle(day: DateTime(2026, 12, 18), size: 8);
    expect(p.solution, [1, 6, 0, 2, 5, 3, 7, 4]);
    expect(p.regions[0], [0, 0, 1, 1, 1, 1, 1, 1]);
    expect(p.regions[7], [3, 3, 3, 7, 7, 6, 6, 6]);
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

  test('deadUnits: empty board and partial solution are not dead', () {
    final p = generate(size: 8, seed: 7);
    expect(deadUnits(p, {}, {}).isEmpty, isTrue);
    final crowns = {for (var r = 0; r < 4; r++) r * 8 + p.solution[r]};
    expect(deadUnits(p, crowns, {}).isEmpty, isTrue);
  });

  test('deadUnits: row / column / region all X are dead', () {
    final p = generate(size: 8, seed: 7);
    final rowX = {for (var c = 0; c < 8; c++) 3 * 8 + c};
    expect(deadUnits(p, {}, rowX).rows, contains(3));
    expect(deadUnits(p, {}, rowX).cells, containsAll(rowX));
    final colX = {for (var r = 0; r < 8; r++) r * 8 + 5};
    expect(deadUnits(p, {}, colX).cols, contains(5));
    final rid = p.regions[0][0];
    final regX = {
      for (var r = 0; r < 8; r++)
        for (var c = 0; c < 8; c++)
          if (p.regions[r][c] == rid) r * 8 + c,
    };
    expect(deadUnits(p, {}, regX).regions, contains(rid));
  });

  test('deadUnits: crown blocking + X, crown unit never dead', () {
    final p = generate(size: 8, seed: 7);
    final crownCol = p.solution[0];
    final xs = {
      for (var c = 0; c < 8; c++)
        if ((c - crownCol).abs() > 1 &&
            p.regions[1][c] != p.regions[0][crownCol])
          8 + c,
    };
    final d = deadUnits(p, {crownCol}, xs);
    expect(d.rows, contains(1));
    expect(d.rows, isNot(contains(0)));
    expect(d.cols, isNot(contains(crownCol)));
    // One available cell left -> not dead.
    final almost = {for (var c = 0; c < 8; c++) if (c != 2) 3 * 8 + c};
    expect(deadUnits(p, {}, almost).rows, isNot(contains(3)));
  });

  test('lighting theme switches at local noon', () {
    expect(themeForTime(DateTime(2026, 12, 18, 0, 0)), coldTheme);
    expect(themeForTime(DateTime(2026, 12, 18, 11, 59)), coldTheme);
    expect(themeForTime(DateTime(2026, 12, 18, 12, 0)), goldenTheme);
    expect(themeForTime(DateTime(2026, 12, 18, 23, 59)), goldenTheme);
    expect(coldTheme.zones.length, greaterThanOrEqualTo(12));
    expect(coldTheme.zones.toSet().length, coldTheme.zones.length);
    expect(goldenTheme.zones.length, greaterThanOrEqualTo(12));
    expect(goldenTheme.zones.toSet().length, goldenTheme.zones.length);
  });

  test('random size + prefill weights (91% no given queens)', () {
    expect(randomSizeWeights, [
      [8, 30], [9, 25], [10, 20], [11, 15], [12, 10],
    ]);
    expect(prefillWeights, [
      [0, 910], [1, 50], [2, 26], [3, 14],
    ]);
    final rng = SharedRng(20261218);
    final sizes = [for (var i = 0; i < 20000; i++) randomSize(rng)];
    for (final w in randomSizeWeights) {
      final share = sizes.where((s) => s == w[0]).length / sizes.length * 100;
      expect(share, closeTo(w[1].toDouble(), 2.0), reason: 'size ${w[0]}');
    }
    final rng2 = SharedRng(20261218);
    final counts = [for (var i = 0; i < 20000; i++) prefillCount(rng2, 10)];
    for (final w in prefillWeights) {
      final share =
          counts.where((c) => c == w[0]).length / counts.length * 1000;
      expect(share, closeTo(w[1].toDouble(), 25), reason: 'prefill ${w[0]}');
    }
    expect(counts.where((c) => c > 0).length / counts.length,
        closeTo(0.09, 0.02));
  });

  test('prefill cells are solution cells, capped, scoring penalty', () {
    final p = generate(size: 8, seed: 7);
    final given = choosePrefill(p, SharedRng(1), 3);
    expect(given.length, 3);
    for (final i in given) {
      expect(p.isSolutionCell(i ~/ 8, i % 8), isTrue);
    }
    for (var s = 0; s < 200; s++) {
      expect(prefillCount(SharedRng(s), 5), lessThanOrEqualTo(3));
    }
    expect(scoreResult(size: 8, seconds: 60, given: 2),
        lessThan(scoreResult(size: 8, seconds: 60)));
    expect(scoreResult(size: 12, seconds: 60),
        greaterThan(scoreResult(size: 10, seconds: 60)));
  });
}
