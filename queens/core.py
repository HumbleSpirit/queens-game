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

MIN_SIZE, MAX_SIZE = 5, 10

# Soft pastel palette, one colour per region (max 10 regions).
PALETTE = [
    "#f6c6d9", "#bfe3c0", "#fde9a8", "#bcd7f5", "#e3c8f5",
    "#f9d2b0", "#b8ecec", "#f5b8b8", "#d9e8b0", "#c9c9f0",
]


@dataclass(frozen=True)
class Puzzle:
    size: int
    regions: tuple  # tuple[tuple[int, ...], ...], region id per cell
    solution: tuple  # solution[row] = column of the crown
    seed: int | None = None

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


def find_solutions(n: int, regions, limit: int = 2) -> list[tuple]:
    """Backtracking solver; returns up to ``limit`` solutions.

    Each solution is a tuple where index=row, value=crown column.
    """
    sols: list[tuple] = []
    used_col: set[int] = set()
    used_reg: set[int] = set()
    placed: list[int] = []

    def bt(row: int) -> None:
        if len(sols) >= limit:
            return
        if row == n:
            sols.append(tuple(placed))
            return
        for c in range(n):
            rid = regions[row][c]
            if c in used_col or rid in used_reg:
                continue
            if placed and abs(c - placed[-1]) <= 1:  # touching (incl. diagonal)
                continue
            used_col.add(c)
            used_reg.add(rid)
            placed.append(c)
            bt(row + 1)
            placed.pop()
            used_col.remove(c)
            used_reg.remove(rid)
            if len(sols) >= limit:
                return

    bt(0)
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
    for _restart in range(200):
        cols = _place_crowns(n, rng)
        intended = tuple(cols)
        reg = _grow_regions(n, cols, rng)
        for _repair in range(250):
            sols = find_solutions(n, reg, limit=2)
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
                if c == cols[r]:
                    continue  # never move an intended crown's cell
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
                    break
            else:
                break  # no safe repair; restart with fresh regions
    raise RuntimeError("could not generate a unique puzzle")  # pragma: no cover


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
