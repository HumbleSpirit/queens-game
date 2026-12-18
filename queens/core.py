"""Queens puzzle core: generator with a provably unique solution + solver.

Rules (LinkedIn Queens / Star Battle with one star):
  * exactly one crown in every row, every column and every colour region;
  * crowns may not touch, not even diagonally.

Generation strategy
-------------------
1. Place a random valid set of crowns (permutation, no touching).
2. Grow one connected region around each crown (multi-source flood fill),
   so every region contains exactly one intended crown.
3. Repair loop: while the solver finds a second solution, reassign one
   cell of that alternative solution to a neighbouring region that the
   alternative solution also uses.  That makes the alternative illegal
   (duplicate region) while the intended solution stays legal, and we
   only accept reassignments that keep every region connected.
   The loop ends exactly when the solver proves uniqueness.
"""
from __future__ import annotations

import secrets
from dataclasses import dataclass
from datetime import date

MIN_SIZE, MAX_SIZE = 5, 12

# Soft pastel palette, one colour per region (max 12 regions).
PALETTE = [
    "#f6c6d9", "#bfe3c0", "#fde9a8", "#bcd7f5", "#e3c8f5",
    "#f9d2b0", "#b8ecec", "#f5b8b8", "#d9e8b0", "#c9c9f0",
    "#f9c6e0", "#cdeac0",
]

# --- Random game setup weights (adjust here; mirrored in Dart core) ---
# Random size mode: smaller boards are quicker and friendlier, 11/12 are
# a rarer challenge (and slower to generate).  Weights are percents.
RANDOM_SIZE_WEIGHTS = ((8, 30), (9, 25), (10, 20), (11, 15), (12, 10))
# Pre-placed ("given") correct queens, per-mille weights: most games
# start clean; a given queen is a small head start, so it is rare --
# at least one in only 9% of games.  (0: 91%, 1: 5%, 2: 2.6%, 3: 1.4%)
PREFILL_WEIGHTS = ((0, 910), (1, 50), (2, 26), (3, 14))


@dataclass(frozen=True)
class Puzzle:
    size: int
    regions: tuple  # tuple[tuple[int, ...], ...], region id per cell
    solution: tuple  # solution[row] = column of the crown
    seed: int | None = None
    given: tuple = ()  # tuple[tuple[int,int],...] pre-placed correct queens

    def region_of(self, row: int, col: int) -> int:
        return self.regions[row][col]

    def is_solution_cell(self, row: int, col: int) -> bool:
        return self.solution[row] == col


class SharedRng:
    """Mulberry32 PRNG, implemented identically in mobile/lib/core.dart.

    Python's random.Random and Dart's Random produce different streams
    for the same seed, which made the desktop and mobile daily boards
    differ.  Every random choice in generation therefore goes through
    this tiny 32-bit generator plus the shared shuffle below, so a seed
    yields the exact same board on every platform.  Golden-vector tests
    on both sides pin the stream.
    """

    def __init__(self, seed: int):
        self._state = seed & 0xFFFFFFFF

    def next_u32(self) -> int:
        self._state = (self._state + 0x6D2B79F5) & 0xFFFFFFFF
        t = self._state
        t = ((t ^ (t >> 15)) * (t | 1)) & 0xFFFFFFFF
        t ^= (t + (((t ^ (t >> 7)) * (t | 61)) & 0xFFFFFFFF)) & 0xFFFFFFFF
        return (t ^ (t >> 14)) & 0xFFFFFFFF

    def randrange(self, bound: int) -> int:
        # Rejection sampling, identical in Dart: no modulo bias.
        limit = (1 << 32) - ((1 << 32) % bound)
        while True:
            x = self.next_u32()
            if x < limit:
                return x % bound

    def shuffle(self, items: list) -> None:
        for i in range(len(items) - 1, 0, -1):
            j = self.randrange(i + 1)
            items[i], items[j] = items[j], items[i]


def _place_crowns(n: int, rng: SharedRng) -> list[int]:
    cols: list[int] = []
    used: set[int] = set()

    def bt(row: int) -> bool:
        if row == n:
            return True
        cand = [c for c in range(n)
                if c not in used and (row == 0 or abs(c - cols[-1]) > 1)]
        rng.shuffle(cand)
        for c in cand:
            cols.append(c)
            used.add(c)
            if bt(row + 1):
                return True
            cols.pop()
            used.remove(c)
        return False

    bt(0)
    return cols


def _grow_regions(n: int, cols: list[int], rng: SharedRng) -> list[list[int]]:
    reg = [[-1] * n for _ in range(n)]
    for r, c in enumerate(cols):
        reg[r][c] = r
    frontier: list[tuple[int, int, int]] = []

    def push(r: int, c: int, rid: int) -> None:
        for dr, dc in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            nr, nc = r + dr, c + dc
            if 0 <= nr < n and 0 <= nc < n and reg[nr][nc] < 0:
                frontier.append((nr, nc, rid))

    for r, c in enumerate(cols):
        push(r, c, r)
    remaining = n * n - n
    while remaining:
        i = rng.randrange(len(frontier))
        r, c, rid = frontier.pop(i)
        if reg[r][c] >= 0:
            continue
        reg[r][c] = rid
        remaining -= 1
        push(r, c, rid)
    return reg


class _BudgetExceeded(Exception):
    """Solver node budget hit; generator restarts with fresh regions."""


def find_solutions(n: int, regions, limit: int = 2,
                   node_budget: int | None = None) -> list[tuple]:
    """Solver with constraint propagation; up to ``limit`` solutions.

    Candidate masks per row (bit c = column c still possible).  Assigning
    a crown eliminates its column, region and touching cells everywhere.
    Propagation: naked singles (row with one candidate), hidden singles
    (column / region with one possible cell).  Branching: MRV row,
    columns ascending.  Deterministic and mirrored exactly in Dart
    (mobile/lib/core.dart) so generation -- and the daily board -- is
    identical on every platform.  This is what makes 11x11/12x12
    generation feasible; the naive row-by-row solver took minutes.

    ``node_budget`` bounds search nodes (generator use); exceeding it
    raises _BudgetExceeded so a pathological board is abandoned and
    regenerated instead of hanging.  Node counting is deterministic,
    so desktop and mobile abandon the same boards.
    """
    # elim[r][c][r2]: mask of columns in row r2 forbidden by crown (r, c)
    elim = []
    for r in range(n):
        row = []
        for c in range(n):
            rid = regions[r][c]
            per = []
            for r2 in range(n):
                mask = 0
                for c2 in range(n):
                    if (c2 == c or regions[r2][c2] == rid
                            or (abs(r2 - r) <= 1 and abs(c2 - c) <= 1)):
                        mask |= 1 << c2
                per.append(mask)
            row.append(per)
        elim.append(row)
    reg_cells: list[list[tuple[int, int]]] = [[] for _ in range(n)]
    for r in range(n):
        for c in range(n):
            reg_cells[regions[r][c]].append((r, c))
    sols: list[tuple] = []
    nodes = [0]

    def assign(cand, assigned, r, c):
        if not (cand[r] >> c) & 1:
            return None
        cand = list(cand)
        assigned = list(assigned)
        assigned[r] = c
        cand[r] = 1 << c
        e = elim[r][c]
        for r2 in range(n):
            if r2 != r:
                cand[r2] &= ~e[r2]
                if assigned[r2] < 0 and cand[r2] == 0:
                    return None
        return cand, assigned

    def propagate(cand, assigned):
        while True:
            move = None
            for r in range(n):  # naked single
                if assigned[r] < 0 and cand[r] & (cand[r] - 1) == 0:
                    move = (r, cand[r].bit_length() - 1)
                    break
            if move is None:  # hidden single column
                for c in range(n):
                    rows = [r for r in range(n)
                            if assigned[r] < 0 and (cand[r] >> c) & 1]
                    if len(rows) == 1:
                        move = (rows[0], c)
                        break
                    if not rows and c not in assigned:
                        return None
            if move is None:  # hidden single region
                used_regs = {regions[r][assigned[r]]
                             for r in range(n) if assigned[r] >= 0}
                for rid in range(n):
                    if rid in used_regs:
                        continue
                    cells = [(r, c) for r, c in reg_cells[rid]
                             if assigned[r] < 0 and (cand[r] >> c) & 1]
                    if len(cells) == 1:
                        move = cells[0]
                        break
                    if not cells:
                        return None
            if move is None:
                return cand, assigned
            res = assign(cand, assigned, *move)
            if res is None:
                return None
            cand, assigned = res

    def bt(cand, assigned):
        if len(sols) >= limit:
            return
        nodes[0] += 1
        if node_budget is not None and nodes[0] > node_budget:
            raise _BudgetExceeded
        res = propagate(cand, assigned)
        if res is None:
            return
        cand, assigned = res
        if all(a >= 0 for a in assigned):
            sols.append(tuple(assigned))
            return
        r = min((r for r in range(n) if assigned[r] < 0),
                key=lambda rr: bin(cand[rr]).count("1"))
        mask = cand[r]
        while mask:
            lsb = mask & -mask
            c = lsb.bit_length() - 1
            mask -= lsb
            res = assign(cand, assigned, r, c)
            if res:
                bt(*res)
            if len(sols) >= limit:
                return

    bt([(1 << n) - 1] * n, [-1] * n)
    return sols


def _region_connected(n: int, reg, rid: int, exclude=None) -> bool:
    cells = {(r, c) for r in range(n) for c in range(n)
             if reg[r][c] == rid and (r, c) != exclude}
    if not cells:
        return False
    start = next(iter(cells))
    seen = {start}
    stack = [start]
    while stack:
        r, c = stack.pop()
        for dr, dc in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            nb = (r + dr, c + dc)
            if nb in cells and nb not in seen:
                seen.add(nb)
                stack.append(nb)
    return seen == cells


def generate(size: int = 8, seed: int | None = None) -> Puzzle:
    """Generate a puzzle of ``size`` with a unique solution."""
    if not MIN_SIZE <= size <= MAX_SIZE:
        raise ValueError(f"size must be {MIN_SIZE}..{MAX_SIZE}")
    if seed is None:
        seed = secrets.randbits(32)
    rng = SharedRng(seed)
    n = size
    for _restart in range(2000):
        cols = _place_crowns(n, rng)
        intended = tuple(cols)
        reg = _grow_regions(n, cols, rng)
        moved: set[tuple[int, int]] = set()  # tabu: never move a cell twice
        for _repair in range(90):
            try:
                sols = find_solutions(n, reg, limit=2, node_budget=300)
            except _BudgetExceeded:
                break  # pathological board; restart fresh
            if len(sols) == 1:
                assert sols[0] == intended
                return Puzzle(n, tuple(tuple(r) for r in reg), intended, seed)
            alt = next((s for s in sols if s != intended), None)
            if alt is None:  # pragma: no cover - intended always solves
                break
            alt_regions = {reg[r][alt[r]] for r in range(n)}
            cands = []
            for r in range(n):
                c = alt[r]
                if c == cols[r] or (r, c) in moved:
                    continue  # intended crown / tabu (repair cycles)
                for dr, dc in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    nr, nc = r + dr, c + dc
                    if 0 <= nr < n and 0 <= nc < n:
                        y = reg[nr][nc]
                        if y != reg[r][c] and y in alt_regions:
                            cands.append((r, c, y))
            rng.shuffle(cands)
            for r, c, y in cands:
                x = reg[r][c]
                if _region_connected(n, reg, x, exclude=(r, c)):
                    reg[r][c] = y  # alt now uses region y twice -> illegal
                    moved.add((r, c))
                    break
            else:
                break  # no safe repair; restart with fresh regions
    raise RuntimeError("could not generate a unique puzzle")  # pragma: no cover


def weighted_choice(rng: SharedRng, weights) -> int:
    """Pick a value from ((value, weight), ...) using the shared RNG."""
    total = sum(w for _, w in weights)
    roll = rng.randrange(total)
    for value, weight in weights:
        if roll < weight:
            return value
        roll -= weight
    return weights[-1][0]  # pragma: no cover


def random_size(rng: SharedRng) -> int:
    """Weighted random board size 8..12 (see RANDOM_SIZE_WEIGHTS)."""
    return weighted_choice(rng, RANDOM_SIZE_WEIGHTS)


def prefill_count(rng: SharedRng, size: int) -> int:
    """Weighted number of given queens (see PREFILL_WEIGHTS).

    Capped so at least two queens remain for the player to place.
    """
    return min(weighted_choice(rng, PREFILL_WEIGHTS), max(0, size - 2))


def choose_prefill(puzzle: Puzzle, rng: SharedRng,
                   count: int | None = None) -> tuple:
    """Choose ``count`` solution cells to pre-place as given queens."""
    if count is None:
        count = prefill_count(rng, puzzle.size)
    rows = list(range(puzzle.size))
    rng.shuffle(rows)
    return tuple(sorted((r, puzzle.solution[r]) for r in rows[:count]))


def with_prefill(puzzle: Puzzle, rng: SharedRng) -> Puzzle:
    """Return the puzzle with a weighted roll of given queens attached."""
    from dataclasses import replace
    return replace(puzzle, given=choose_prefill(puzzle, rng))



def daily_seed(day: date | None = None, size: int = 8) -> int:
    """Deterministic seed so every device gets the same daily puzzle.

    FNV-1a 32-bit over the date string, identical in mobile/lib/core.dart.
    """
    day = day or date.today()
    text = f"queens-daily-{day.isoformat()}-{size}"
    hash_ = 0x811C9DC5
    for byte in text.encode():
        hash_ ^= byte
        hash_ = (hash_ * 0x01000193) & 0xFFFFFFFF
    return hash_


def daily_puzzle(day: date | None = None, size: int = 8) -> Puzzle:
    return generate(size=size, seed=daily_seed(day, size))


def check_placement(puzzle: Puzzle, crowns: set[tuple[int, int]]) -> dict:
    """Validate a set of placed crowns against the rules (not the solution).

    Returns {'ok': bool, 'conflicts': set[(r, c)], 'complete': bool}.
    """
    conflicts: set[tuple[int, int]] = set()
    by_row, by_col, by_reg = {}, {}, {}
    for r, c in crowns:
        for bucket, key in ((by_row, r), (by_col, c),
                            (by_reg, puzzle.regions[r][c])):
            if key in bucket:
                conflicts.add((r, c))
                conflicts.add(bucket[key])
            else:
                bucket[key] = (r, c)
    cells = sorted(crowns)
    for i, (r1, c1) in enumerate(cells):
        for r2, c2 in cells[i + 1:]:
            if abs(r1 - r2) <= 1 and abs(c1 - c2) <= 1:
                conflicts.add((r1, c1))
                conflicts.add((r2, c2))
    complete = len(crowns) == puzzle.size and not conflicts
    return {"ok": not conflicts, "conflicts": conflicts, "complete": complete}


def dead_units(puzzle: Puzzle, crowns: set[tuple[int, int]],
               xs: set[tuple[int, int]]) -> dict:
    """Rows/columns/regions that can no longer receive a crown.

    A cell is unavailable when it is marked X, or a placed crown blocks
    it (same row, column or region, or touching incl. diagonally).
    A unit is dead when it has no crown and no available cell left --
    the classic dead end where an X (or a wrong crown's cascade)
    crossed out the only remaining spot.  Mirrored in mobile core.dart.

    Returns {'rows', 'cols', 'regions', 'cells'}; cells are the board
    cells belonging to a dead unit, for highlighting.
    """
    n = puzzle.size
    crown_rows = {r for r, _ in crowns}
    crown_cols = {c for _, c in crowns}
    crown_regs = {puzzle.regions[r][c] for r, c in crowns}

    def available(r: int, c: int) -> bool:
        if (r, c) in xs or (r, c) in crowns:
            return False
        if r in crown_rows or c in crown_cols:
            return False
        if puzzle.regions[r][c] in crown_regs:
            return False
        return all(abs(r - cr) > 1 or abs(c - cc) > 1 for cr, cc in crowns)

    avail = {(r, c) for r in range(n) for c in range(n) if available(r, c)}
    rows = {r for r in range(n) if r not in crown_rows
            and not any(rr == r for rr, _ in avail)}
    cols = {c for c in range(n) if c not in crown_cols
            and not any(cc == c for _, cc in avail)}
    regions = {rid for rid in range(n) if rid not in crown_regs
               and not any(puzzle.regions[r][c] == rid for r, c in avail)}
    cells = {(r, c) for r in range(n) for c in range(n)
             if r in rows or c in cols or puzzle.regions[r][c] in regions}
    return {"rows": rows, "cols": cols, "regions": regions, "cells": cells}
