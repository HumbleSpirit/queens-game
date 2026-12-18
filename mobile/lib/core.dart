/// Queens puzzle core, ported from queens/core.py.
///
/// Rules: exactly one crown per row, column and colour region;
/// crowns may not touch, not even diagonally.
/// Generator proves a unique solution with the solver before returning.
library;

import 'dart:math' show Random;

const int minSize = 5;
const int maxSize = 12;

// Random game setup weights (adjust here; mirrored in queens/core.py).
// Random size: smaller boards quicker/friendlier, 11/12 rarer challenge.
const List<List<int>> randomSizeWeights = [
  [8, 30], [9, 25], [10, 20], [11, 15], [12, 10],
];
// Given (pre-placed correct) queens, per-mille: at least one in only
// 9% of games (0: 91%, 1: 5%, 2: 2.6%, 3: 1.4%).
const List<List<int>> prefillWeights = [
  [0, 910], [1, 50], [2, 26], [3, 14],
];

class Puzzle {
  final int size;
  final List<List<int>> regions; // region id per cell
  final List<int> solution; // solution[row] = crown column
  final int? seed;
  final List<int> given; // encoded r*size+c pre-placed correct queens
  const Puzzle(this.size, this.regions, this.solution,
      [this.seed, this.given = const []]);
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

class _BudgetExceeded implements Exception {}

/// Solver with constraint propagation; returns up to [limit] solutions.
///
/// Candidate masks per row; assigning a crown eliminates its column,
/// region and touching cells. Propagation: naked singles, hidden
/// singles (column / region). Branching: MRV row, columns ascending.
/// Deterministic and mirrored exactly in queens/core.py so generation
/// and the daily board are identical on every platform. This makes
/// 11x11/12x12 generation feasible. [nodeBudget] bounds search nodes
/// (generator use) and throws _BudgetExceeded on pathological boards;
/// node counting is deterministic, so both platforms abandon the
/// same boards.
List<List<int>> findSolutions(int n, List<List<int>> regions,
    {int limit = 2, int? nodeBudget}) {
  final elim = [
    for (var r = 0; r < n; r++)
      [
        for (var c = 0; c < n; c++)
          [
            for (var r2 = 0; r2 < n; r2++)
              () {
                var mask = 0;
                for (var c2 = 0; c2 < n; c2++) {
                  if (c2 == c ||
                      regions[r2][c2] == regions[r][c] ||
                      ((r2 - r).abs() <= 1 && (c2 - c).abs() <= 1)) {
                    mask |= 1 << c2;
                  }
                }
                return mask;
              }(),
          ],
      ],
  ];
  final regCells = List.generate(n, (_) => <List<int>>[]);
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      regCells[regions[r][c]].add([r, c]);
    }
  }
  final sols = <List<int>>[];
  var nodes = 0;

  (List<int>, List<int>)? assign(List<int> cand, List<int> assigned, int r, int c) {
    if ((cand[r] >> c) & 1 == 0) return null;
    cand = List.of(cand);
    assigned = List.of(assigned);
    assigned[r] = c;
    cand[r] = 1 << c;
    final e = elim[r][c];
    for (var r2 = 0; r2 < n; r2++) {
      if (r2 != r) {
        cand[r2] &= ~e[r2];
        if (assigned[r2] < 0 && cand[r2] == 0) return null;
      }
    }
    return (cand, assigned);
  }

  int bitIndex(int mask) {
    var i = 0;
    while ((mask >> i) & 1 == 0) {
      i++;
    }
    return i;
  }

  (List<int>, List<int>)? propagate(List<int> cand, List<int> assigned) {
    while (true) {
      List<int>? move;
      for (var r = 0; r < n; r++) {
        // naked single
        if (assigned[r] < 0 && cand[r] & (cand[r] - 1) == 0) {
          move = [r, bitIndex(cand[r])];
          break;
        }
      }
      if (move == null) {
        // hidden single column
        for (var c = 0; c < n && move == null; c++) {
          final rows = [
            for (var r = 0; r < n; r++)
              if (assigned[r] < 0 && (cand[r] >> c) & 1 == 1) r,
          ];
          if (rows.length == 1) {
            move = [rows[0], c];
          } else if (rows.isEmpty && !assigned.contains(c)) {
            return null;
          }
        }
      }
      if (move == null) {
        // hidden single region
        final usedRegs = {
          for (var r = 0; r < n; r++)
            if (assigned[r] >= 0) regions[r][assigned[r]],
        };
        for (var rid = 0; rid < n && move == null; rid++) {
          if (usedRegs.contains(rid)) continue;
          final cells = [
            for (final cell in regCells[rid])
              if (assigned[cell[0]] < 0 && (cand[cell[0]] >> cell[1]) & 1 == 1)
                cell,
          ];
          if (cells.length == 1) {
            move = cells[0];
          } else if (cells.isEmpty) {
            return null;
          }
        }
      }
      if (move == null) return (cand, assigned);
      final res = assign(cand, assigned, move[0], move[1]);
      if (res == null) return null;
      cand = res.$1;
      assigned = res.$2;
    }
  }

  void bt(List<int> cand, List<int> assigned) {
    if (sols.length >= limit) return;
    nodes++;
    if (nodeBudget != null && nodes > nodeBudget) throw _BudgetExceeded();
    final res = propagate(cand, assigned);
    if (res == null) return;
    cand = res.$1;
    assigned = res.$2;
    if (assigned.every((a) => a >= 0)) {
      sols.add(List.of(assigned));
      return;
    }
    var bestRow = -1;
    var bestCount = 1 << 30;
    for (var r = 0; r < n; r++) {
      if (assigned[r] >= 0) continue;
      var count = 0;
      var m = cand[r];
      while (m != 0) {
        count += m & 1;
        m >>= 1;
      }
      if (count < bestCount) {
        bestCount = count;
        bestRow = r;
      }
    }
    final r = bestRow;
    for (var c = 0; c < n; c++) {
      if ((cand[r] >> c) & 1 == 0) continue;
      final next = assign(cand, assigned, r, c);
      if (next != null) bt(next.$1, next.$2);
      if (sols.length >= limit) return;
    }
  }

  bt(List.filled(n, (1 << n) - 1), List.filled(n, -1));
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
  for (var restart = 0; restart < 2000; restart++) {
    final cols = _placeCrowns(n, rng);
    final reg = _growRegions(n, cols, rng);
    final moved = <int>{}; // tabu: never move a cell twice (cycles)
    for (var repair = 0; repair < 90; repair++) {
      List<List<int>> sols;
      try {
        sols = findSolutions(n, reg, limit: 2, nodeBudget: 300);
      } on _BudgetExceeded {
        break; // pathological board; restart fresh
      }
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
        if (c == cols[r] || moved.contains(r * n + c)) continue; // intended / tabu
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
          moved.add(r * n + c);
          repaired = true;
          break;
        }
      }
      if (!repaired) break;
    }
  }
  throw StateError('could not generate a unique puzzle');
}


/// Pick a value from [[value, weight], ...] using the shared RNG.
int weightedChoice(SharedRng rng, List<List<int>> weights) {
  final total = weights.fold(0, (sum, w) => sum + w[1]);
  var roll = rng.nextInt(total);
  for (final w in weights) {
    if (roll < w[1]) return w[0];
    roll -= w[1];
  }
  return weights.last[0];
}

/// Weighted random board size 8..12 (see randomSizeWeights).
int randomSize(SharedRng rng) => weightedChoice(rng, randomSizeWeights);

/// Weighted number of given queens (see prefillWeights), capped so
/// at least two queens remain for the player to place.
int prefillCount(SharedRng rng, int size) {
  final rolled = weightedChoice(rng, prefillWeights);
  final cap = size - 2 < 0 ? 0 : size - 2;
  return rolled < cap ? rolled : cap;
}

/// Choose [count] solution cells (encoded) to pre-place as givens.
List<int> choosePrefill(Puzzle puzzle, SharedRng rng, [int? count]) {
  final k = count ?? prefillCount(rng, puzzle.size);
  final rows = [for (var r = 0; r < puzzle.size; r++) r];
  rng.shuffle(rows);
  return [
    for (final r in rows.take(k)) r * puzzle.size + puzzle.solution[r],
  ]..sort();
}

/// Puzzle with a weighted roll of given queens attached.
Puzzle withPrefill(Puzzle puzzle, SharedRng rng) => Puzzle(
      puzzle.size,
      puzzle.regions,
      puzzle.solution,
      puzzle.seed,
      choosePrefill(puzzle, rng),
    );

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
