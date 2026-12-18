/// Queens puzzle core, ported from queens/core.py.
///
/// Rules: exactly one crown per row, column and colour region;
/// crowns may not touch, not even diagonally.
/// Generator proves a unique solution with the solver before returning.
import 'dart:math';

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

List<int> _placeCrowns(int n, Random rng) {
  final cols = <int>[];
  final used = <int>{};
  bool bt(int row) {
    if (row == n) return true;
    final cand = [
      for (var c = 0; c < n; c++)
        if (!used.contains(c) && (row == 0 || (c - cols.last).abs() > 1)) c,
    ]..shuffle(rng);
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

List<List<int>> _growRegions(int n, List<int> cols, Random rng) {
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
  final rng = Random(seed);
  final n = size;
  for (var restart = 0; restart < 200; restart++) {
    final cols = _placeCrowns(n, rng);
    final reg = _growRegions(n, cols, rng);
    for (var repair = 0; repair < 250; repair++) {
      final sols = findSolutions(n, reg, limit: 2);
      if (sols.length == 1) {
        return Puzzle(n, reg, List.of(cols), seed);
      }
      List<int>? alt;
      for (final s in sols) {
        if (!_sameSolution(s, cols)) alt = s;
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
      cands.shuffle(rng);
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

/// Deterministic daily seed (FNV-1a over the date string).
/// Note: Dart's Random differs from Python's, so the mobile daily board
/// is the same on all mobile devices but not identical to desktop's.
int dailySeed(DateTime day, {int size = 8}) {
  final s =
      'queens-daily-${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}-$size';
  var hash = 0x811c9dc5;
  for (final unit in s.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0x7fffffff;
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
