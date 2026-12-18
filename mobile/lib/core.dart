/// Queens puzzle core, ported from queens/core.py.
///
/// Rules: exactly one crown per row, column and colour region;
/// crowns may not touch, not even diagonally.
/// Generator proves a unique solution with the solver before returning.
library;

import 'dart:math' show Random;

const int minSize = 5;
const int maxSize = 10;

class Puzzle {
  final int size;
  final List<List<int>> regions; // region id per cell
  final List<int> solution; // solution[row] = crown column
  final int? seed;
  const Puzzle(this.size, this.regions, this.solution, [this.seed]);
  int regionOf(int r, int c) => regions[r][c];
  bool isSolutionCell(int r, int c) => solution[r] == c;
}


/// Mulberry32 PRNG, implemented identically in queens/core.py (SharedRng).
///
/// Dart's Random and Python's random.Random produce different streams for
/// the same seed, which made the desktop and mobile daily boards differ.
/// Every random choice in generation therefore goes through this tiny
/// 32-bit generator plus the shared shuffle below, so a seed yields the
/// exact same board on every platform. Golden-vector tests on both sides
/// pin the stream.
/// Exact low-32-bits multiply via 16-bit halves (safe even where ints
/// are backed by doubles, e.g. Flutter web).
int _mul32(int a, int b) {
  final aLo = a & 0xffff, aHi = (a >> 16) & 0xffff;
  final bLo = b & 0xffff, bHi = (b >> 16) & 0xffff;
  return (aLo * bLo + ((aLo * bHi + aHi * bLo) << 16)) & 0xffffffff;
}

class SharedRng {
  int _state;
  SharedRng(int seed) : _state = seed & 0xffffffff;

  int nextU32() {
    _state = (_state + 0x6d2b79f5) & 0xffffffff;
    var t = _state;
    t = _mul32(t ^ (t >> 15), t | 1);
    t ^= (t + _mul32(t ^ (t >> 7), t | 61)) & 0xffffffff;
    return (t ^ (t >> 14)) & 0xffffffff;
  }

  /// Rejection sampling, identical in Python: no modulo bias.
  int nextInt(int bound) {
    final limit = 4294967296 - (4294967296 % bound);
    while (true) {
      final x = nextU32();
      if (x < limit) return x % bound;
    }
  }

  void shuffle<T>(List<T> items) {
    for (var i = items.length - 1; i > 0; i--) {
      final j = nextInt(i + 1);
      final tmp = items[i];
      items[i] = items[j];
      items[j] = tmp;
    }
  }
}

List<int> _placeCrowns(int n, SharedRng rng) {
  final cols = <int>[];
  final used = <int>{};
  bool bt(int row) {
    if (row == n) return true;
    final cand = [
      for (var c = 0; c < n; c++)
        if (!used.contains(c) && (row == 0 || (c - cols.last).abs() > 1)) c,
    ];
    rng.shuffle(cand);
    for (final c in cand) {
      cols.add(c);
      used.add(c);
      if (bt(row + 1)) return true;
      cols.removeLast();
      used.remove(c);
    }
    return false;
  }

  bt(0);
  return cols;
}

List<List<int>> _growRegions(int n, List<int> cols, SharedRng rng) {
  final reg = List.generate(n, (_) => List.filled(n, -1));
  for (var r = 0; r < n; r++) {
    reg[r][cols[r]] = r;
  }
  final frontier = <List<int>>[]; // [r, c, regionId]
  void push(int r, int c, int rid) {
    for (final d in const [
      [1, 0],
      [-1, 0],
      [0, 1],
      [0, -1],
    ]) {
      final nr = r + d[0], nc = c + d[1];
      if (nr >= 0 && nr < n && nc >= 0 && nc < n && reg[nr][nc] < 0) {
        frontier.add([nr, nc, rid]);
      }
    }
  }

  for (var r = 0; r < n; r++) {
    push(r, cols[r], r);
  }
  var remaining = n * n - n;
  while (remaining > 0) {
    final cell = frontier.removeAt(rng.nextInt(frontier.length));
    final r = cell[0], c = cell[1], rid = cell[2];
    if (reg[r][c] >= 0) continue;
    reg[r][c] = rid;
    remaining--;
    push(r, c, rid);
  }
  return reg;
}

/// Backtracking solver; returns up to [limit] solutions.
List<List<int>> findSolutions(int n, List<List<int>> regions, {int limit = 2}) {
  final sols = <List<int>>[];
  final usedCol = <int>{};
  final usedReg = <int>{};
  final placed = <int>[];
  void bt(int row) {
    if (sols.length >= limit) return;
    if (row == n) {
      sols.add(List.of(placed));
      return;
    }
    for (var c = 0; c < n; c++) {
      final rid = regions[row][c];
      if (usedCol.contains(c) || usedReg.contains(rid)) continue;
      if (placed.isNotEmpty && (c - placed.last).abs() <= 1) continue;
      usedCol.add(c);
      usedReg.add(rid);
      placed.add(c);
      bt(row + 1);
      placed.removeLast();
      usedCol.remove(c);
      usedReg.remove(rid);
      if (sols.length >= limit) return;
    }
  }

  bt(0);
  return sols;
}

bool _regionConnected(
  int n,
  List<List<int>> reg,
  int rid, {
  List<int>? exclude,
}) {
  final cells = <int>{}; // encoded r * n + c
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      if (reg[r][c] == rid &&
          !(exclude != null && exclude[0] == r && exclude[1] == c)) {
        cells.add(r * n + c);
      }
    }
  }
  if (cells.isEmpty) return false;
  final seen = <int>{cells.first};
  final stack = [cells.first];
  while (stack.isNotEmpty) {
    final cur = stack.removeLast();
    final r = cur ~/ n, c = cur % n;
    for (final d in const [
      [1, 0],
      [-1, 0],
      [0, 1],
      [0, -1],
    ]) {
      final nr = r + d[0], nc = c + d[1];
      if (nr < 0 || nr >= n || nc < 0 || nc >= n) continue;
      final nb = nr * n + nc;
      if (cells.contains(nb) && seen.add(nb)) stack.add(nb);
    }
  }
  return seen.length == cells.length;
}

bool _sameSolution(List<int> a, List<int> b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Generate a puzzle of [size] with a provably unique solution.
Puzzle generate({int size = 8, int? seed}) {
  if (size < minSize || size > maxSize) {
    throw ArgumentError('size must be $minSize..$maxSize');
  }
  final effectiveSeed = seed ?? Random().nextInt(1 << 31);
  final rng = SharedRng(effectiveSeed);
  final n = size;
  for (var restart = 0; restart < 200; restart++) {
    final cols = _placeCrowns(n, rng);
    final reg = _growRegions(n, cols, rng);
    for (var repair = 0; repair < 250; repair++) {
      final sols = findSolutions(n, reg, limit: 2);
      if (sols.length == 1) {
        return Puzzle(n, reg, List.of(cols), effectiveSeed);
      }
      List<int>? alt;
      for (final s in sols) {
        // First alternative, exactly as in Python: picking the last one
        // would repair a different solution and diverge the boards.
        if (!_sameSolution(s, cols)) {
          alt = s;
          break;
        }
      }
      if (alt == null) break;
      final altRegions = {for (var r = 0; r < n; r++) reg[r][alt[r]]};
      final cands = <List<int>>[]; // [r, c, newRegion]
      for (var r = 0; r < n; r++) {
        final c = alt[r];
        if (c == cols[r]) continue; // never move an intended crown cell
        for (final d in const [
          [1, 0],
          [-1, 0],
          [0, 1],
          [0, -1],
        ]) {
          final nr = r + d[0], nc = c + d[1];
          if (nr >= 0 && nr < n && nc >= 0 && nc < n) {
            final y = reg[nr][nc];
            if (y != reg[r][c] && altRegions.contains(y)) {
              cands.add([r, c, y]);
            }
          }
        }
      }
      rng.shuffle(cands);
      var repaired = false;
      for (final cand in cands) {
        final r = cand[0], c = cand[1], y = cand[2];
        if (_regionConnected(n, reg, reg[r][c], exclude: [r, c])) {
          reg[r][c] = y; // alt now uses region y twice -> illegal
          repaired = true;
          break;
        }
      }
      if (!repaired) break;
    }
  }
  throw StateError('could not generate a unique puzzle');
}

/// Deterministic daily seed: FNV-1a 32-bit over the date string,
/// identical in queens/core.py, so desktop and mobile get the same board.
int dailySeed(DateTime day, {int size = 8}) {
  final s =
      'queens-daily-${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}-$size';
  var hash = 0x811c9dc5;
  for (final unit in s.codeUnits) {
    hash ^= unit;
    hash = _mul32(hash, 0x01000193);
  }
  return hash;
}

Puzzle dailyPuzzle({DateTime? day, int size = 8}) {
  final d = day ?? DateTime.now();
  return generate(
    size: size,
    seed: dailySeed(d, size: size),
  );
}

class PlacementCheck {
  final bool ok;
  final Set<int> conflicts; // encoded r * size + c
  final bool complete;
  const PlacementCheck(this.ok, this.conflicts, this.complete);
}

/// Validate placed crowns (encoded r * size + c) against the rules.
PlacementCheck checkPlacement(Puzzle puzzle, Set<int> crowns) {
  final n = puzzle.size;
  final conflicts = <int>{};
  final byRow = <int, int>{};
  final byCol = <int, int>{};
  final byReg = <int, int>{};
  for (final cell in crowns) {
    final r = cell ~/ n, c = cell % n;
    for (final entry in [
      [byRow, r],
      [byCol, c],
      [byReg, puzzle.regions[r][c]],
    ]) {
      final bucket = entry[0] as Map<int, int>;
      final key = entry[1] as int;
      if (bucket.containsKey(key)) {
        conflicts.add(cell);
        conflicts.add(bucket[key]!);
      } else {
        bucket[key] = cell;
      }
    }
  }
  final cells = crowns.toList()..sort();
  for (var i = 0; i < cells.length; i++) {
    for (var j = i + 1; j < cells.length; j++) {
      final r1 = cells[i] ~/ n, c1 = cells[i] % n;
      final r2 = cells[j] ~/ n, c2 = cells[j] % n;
      if ((r1 - r2).abs() <= 1 && (c1 - c2).abs() <= 1) {
        conflicts.add(cells[i]);
        conflicts.add(cells[j]);
      }
    }
  }
  final complete = crowns.length == n && conflicts.isEmpty;
  return PlacementCheck(conflicts.isEmpty, conflicts, complete);
}

class DeadUnits {
  final Set<int> rows;
  final Set<int> cols;
  final Set<int> regions;
  final Set<int> cells; // encoded r * size + c, for highlighting
  const DeadUnits(this.rows, this.cols, this.regions, this.cells);
  bool get isEmpty => rows.isEmpty && cols.isEmpty && regions.isEmpty;
}

/// Rows/columns/regions that can no longer receive a crown.
///
/// A cell is unavailable when marked X, or a placed crown blocks it
/// (same row, column or region, or touching incl. diagonally). A unit
/// is dead when it has no crown and no available cell left. Mirrors
/// dead_units in queens/core.py. [crowns]/[xs] are encoded r*size+c.
DeadUnits deadUnits(Puzzle puzzle, Set<int> crowns, Set<int> xs) {
  final n = puzzle.size;
  final crownRows = {for (final i in crowns) i ~/ n};
  final crownCols = {for (final i in crowns) i % n};
  final crownRegs = {
    for (final i in crowns) puzzle.regions[i ~/ n][i % n],
  };

  bool available(int r, int c) {
    final i = r * n + c;
    if (xs.contains(i) || crowns.contains(i)) return false;
    if (crownRows.contains(r) || crownCols.contains(c)) return false;
    if (crownRegs.contains(puzzle.regions[r][c])) return false;
    for (final j in crowns) {
      if ((r - j ~/ n).abs() <= 1 && (c - j % n).abs() <= 1) return false;
    }
    return true;
  }

  final avail = <int>{
    for (var r = 0; r < n; r++)
      for (var c = 0; c < n; c++)
        if (available(r, c)) r * n + c,
  };
  final rows = <int>{
    for (var r = 0; r < n; r++)
      if (!crownRows.contains(r) && !avail.any((i) => i ~/ n == r)) r,
  };
  final cols = <int>{
    for (var c = 0; c < n; c++)
      if (!crownCols.contains(c) && !avail.any((i) => i % n == c)) c,
  };
  final regions = <int>{
    for (var rid = 0; rid < n; rid++)
      if (!crownRegs.contains(rid) &&
          !avail.any((i) => puzzle.regions[i ~/ n][i % n] == rid))
        rid,
  };
  final cells = <int>{
    for (var r = 0; r < n; r++)
      for (var c = 0; c < n; c++)
        if (rows.contains(r) ||
            cols.contains(c) ||
            regions.contains(puzzle.regions[r][c]))
          r * n + c,
  };
  return DeadUnits(rows, cols, regions, cells);
}
