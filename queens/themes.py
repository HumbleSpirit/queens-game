"""Lighting themes (user JSON spec, versions 5 and 2).

Assumption (stated to the user): auto-switch at local noon --
before 12:00 the cold hi-tech LED theme (v5), from 12:00 the
golden-hour theme (v2).  A manual override cycles Auto/Cold/Golden.

The JSON palettes define 8 zones (8x8 board); boards go up to 12x12,
so four extra harmonious zones are appended per theme (teal, indigo,
coral pink, lime -- distinct hues/lightness, colourblind-friendlier).
"""
from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, time

NOON = time(12, 0)


@dataclass(frozen=True)
class LightingTheme:
    name: str
    base: str        # board base / surround
    surround: str
    zones: tuple[str, ...]
    highlight: str   # key-light colour for NE bevel / gloss streak
    shadow: str      # SW bevel / shadow tint
    crown: str
    x_mark: str


COLD = LightingTheme(
    name="Cold LED",
    base="#2B3036",
    surround="#3B4046",
    zones=("#1B9E4B", "#1E6FD9", "#7B3FD6", "#F07D1A",
           "#D92B2B", "#29A8DF", "#E8C825", "#C8329B",
           "#12B5A5", "#5B5BD6", "#FF6B9D", "#A3C614"),  # +4 to 12x12
    highlight="#E8F2FF",
    shadow="#1A2026",
    crown="#D8AE48",
    x_mark="#4A4E54",
)

GOLDEN = LightingTheme(
    name="Golden hour",
    base="#1F1D1B",
    surround="#2E2A27",
    zones=("#208E4A", "#1D5BB8", "#6C34B5", "#E6781E",
           "#C92A2A", "#2499C7", "#E0B92B", "#B82F8A",
           "#1FA08C", "#5550B8", "#D95F7A", "#93B81E"),  # +4 to 12x12
    highlight="#FFB866",
    shadow="#17120E",
    crown="#E5B542",
    x_mark="#3B3734",
)


def theme_for_time(now: datetime | None = None) -> LightingTheme:
    """Cold before local noon, golden from noon on."""
    now = now or datetime.now()
    return COLD if now.time() < NOON else GOLDEN


def _rgb(hex_color: str) -> tuple[int, int, int]:
    h = hex_color.lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def blend(hex_color: str, other: str, amount: float) -> str:
    """Mix hex_color toward other by amount (0..1) -- gloss/shade."""
    a, b = _rgb(hex_color), _rgb(other)
    mixed = tuple(round(a[i] + (b[i] - a[i]) * amount) for i in range(3))
    return "#%02x%02x%02x" % mixed
