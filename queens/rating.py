"""Scoring, daily rating and leagues.

Rating resets every day by construction: points are bucketed by calendar
date (local date of the player / server date on the backend), so a new
day starts from 0.  League tier is derived from today's points only.
"""
from __future__ import annotations

from datetime import date

# (minimum daily points, league name), highest first.
LEAGUES = [
    (1500, "Diamond"),
    (1000, "Platinum"),
    (650, "Gold"),
    (400, "Silver"),
    (200, "Bronze"),
    (0, "Wood"),
]


def league_for(points: int) -> str:
    for threshold, name in LEAGUES:
        if points >= threshold:
            return name
    return "Wood"  # pragma: no cover


def score_result(size: int, seconds: float, hints: int = 0,
                 mistakes: int = 0, daily: bool = False,
                 given: int = 0) -> int:
    """Points for one solved puzzle.  Bigger/faster/cleaner = more."""
    base = {5: 60, 6: 90, 7: 130, 8: 180, 9: 240, 10: 320,
            11: 410, 12: 510}.get(size, 100)
    # Par time grows with the board; beating par adds up to +50%.
    par = 45 * (size - 4) ** 1.35
    speed_bonus = max(0.0, min(0.5, (par - seconds) / par)) if par else 0.0
    points = base * (1.0 + speed_bonus)
    points -= 15 * hints + 10 * mistakes + 10 * given  # given = head start
    if daily:
        points *= 1.5
    return max(10, round(points))


class DailyRating:
    """In-memory view of one player's points per day (persisted by caller)."""

    def __init__(self, by_day: dict[str, int] | None = None):
        self.by_day: dict[str, int] = dict(by_day or {})

    def add(self, points: int, day: date | None = None) -> int:
        key = (day or date.today()).isoformat()
        self.by_day[key] = self.by_day.get(key, 0) + points
        return self.by_day[key]

    def today_points(self, day: date | None = None) -> int:
        # A new date simply has no bucket yet -> rating has "reset" to 0.
        return self.by_day.get((day or date.today()).isoformat(), 0)

    def league(self, day: date | None = None) -> str:
        return league_for(self.today_points(day))

    def to_dict(self) -> dict[str, int]:
        return dict(self.by_day)
