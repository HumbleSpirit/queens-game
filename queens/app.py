"""Desktop GUI (tkinter, stdlib -> Windows / Linux / macOS, zero deps).

Controls
  Left click        place / remove an X (mark ruled out)
  Right click or
  double click      place / remove a crown
  Drag              paint X marks
  Mode buttons      for trackpads without a right click

One crown per row, column and colour; crowns may not touch, even
diagonally.  Conflicting crowns are highlighted red.
"""
from __future__ import annotations

import secrets
import threading
import time
import tkinter as tk
from tkinter import messagebox, simpledialog, ttk

from . import sso
from .accounts import Profile
from .core import (MAX_SIZE, MIN_SIZE, Puzzle, SharedRng, check_placement,
                   daily_puzzle, dead_units, generate, random_size,
                   with_prefill)
from .rating import score_result
from .themes import COLD, GOLDEN, blend, theme_for_time
from .sync import SyncClient, SyncError

CELL = 56
CROWN = "\u265b"  # black chess queen glyph


class QueensApp(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Queens")
        self.resizable(False, False)
        self.profile = Profile.load()
        self.sync = SyncClient(self.profile)
        self.puzzle: Puzzle | None = None
        self.marks: dict[tuple[int, int], str] = {}  # (r,c) -> 'x' | 'crown'
        self.mode = tk.StringVar(value="x")
        self.size_var = tk.IntVar(value=8)
        self.started_at: float | None = None
        self.elapsed = 0.0
        self.hints = 0
        self.mistakes = 0
        self.finished = False
        self.is_daily = False
        self.history: list[dict] = []  # marks snapshots, for Undo
        self.cell = CELL
        self.theme_override = None  # None=auto (noon switch), else theme
        self.theme = theme_for_time()
        self._build_ui()
        self.new_game()

    # ------------------------------------------------------------------ UI
    def _build_ui(self):
        top = ttk.Frame(self, padding=8)
        top.pack(fill="x")
        ttk.Label(top, text="Size").pack(side="left")
        ttk.Spinbox(top, from_=MIN_SIZE, to=MAX_SIZE, width=4,
                    textvariable=self.size_var).pack(side="left", padx=4)
        ttk.Button(top, text="New game", command=self.new_game).pack(side="left", padx=2)
        ttk.Button(top, text="Random 8–12", command=self.random_game).pack(side="left", padx=2)
        ttk.Button(top, text="Daily", command=self.daily_game).pack(side="left", padx=2)
        ttk.Button(top, text="Hint", command=self.hint).pack(side="left", padx=2)
        ttk.Button(top, text="Check", command=self.check).pack(side="left", padx=2)
        self.undo_button = ttk.Button(top, text="Undo", command=self.undo)
        self.undo_button.pack(side="left", padx=2)
        self.timer_label = ttk.Label(top, text="00:00", font=("TkDefaultFont", 12, "bold"))
        self.timer_label.pack(side="right")

        modes = ttk.Frame(self, padding=(8, 0))
        modes.pack(fill="x")
        ttk.Label(modes, text="Click places:").pack(side="left")
        ttk.Radiobutton(modes, text="X", value="x", variable=self.mode).pack(side="left")
        ttk.Radiobutton(modes, text=f"Crown {CROWN}", value="crown",
                        variable=self.mode).pack(side="left")
        ttk.Label(modes, text="(right/double click = crown, Ctrl+Z = undo)").pack(side="left", padx=6)
        self.theme_button = ttk.Button(modes, text="", command=self.cycle_theme)
        self.theme_button.pack(side="right", padx=2)
        self._refresh_theme_button()

        self.canvas = tk.Canvas(self, highlightthickness=0, bg=self.theme.base)
        self.canvas.pack(padx=8, pady=8)
        self.canvas.bind("<Button-1>", lambda e: self._click(e, self.mode.get()))
        self.canvas.bind("<B1-Motion>", self._drag)
        self.canvas.bind("<Button-3>", lambda e: self._click(e, "crown"))
        self.canvas.bind("<Button-2>", lambda e: self._click(e, "crown"))  # macOS
        self.canvas.bind("<Double-Button-1>", lambda e: self._click(e, "crown"))
        self.bind_all("<Control-z>", lambda e: self.undo())
        self.bind_all("<Control-Z>", lambda e: self.undo())

        self.status = ttk.Label(self, text="", padding=(8, 0))
        self.status.pack(fill="x")
        self.dead_label = ttk.Label(self, text="", padding=(8, 0),
                                    foreground="#c00000")
        self.dead_label.pack(fill="x")
        self.account_label = ttk.Label(self, text="", padding=(8, 0))
        self.account_label.pack(fill="x")

        bottom = ttk.Frame(self, padding=8)
        bottom.pack(fill="x")
        ttk.Button(bottom, text="Account…", command=self.account_dialog).pack(side="left", padx=2)
        ttk.Button(bottom, text="Leaderboard", command=self.show_leaderboard).pack(side="left", padx=2)
        ttk.Button(bottom, text="Sync now", command=self.sync_now).pack(side="left", padx=2)
        self._refresh_account_label()
        self.after(500, self._tick)

    def _refresh_theme_button(self):
        mode = "Auto" if self.theme_override is None else "Manual"
        self.theme_button.config(text=f"☀ {self.theme.name} ({mode})")

    def cycle_theme(self):
        # Auto -> Cold -> Golden -> Auto ...
        self.theme_override = {None: COLD, COLD: GOLDEN}.get(
            self.theme_override) if self.theme_override is not GOLDEN else None
        self.theme = self.theme_override or theme_for_time()
        self._refresh_theme_button()
        self._draw()

    def _refresh_account_label(self):
        pts = self.profile.rating.today_points()
        self.account_label.config(
            text=f"{self.profile.display_name} · today {pts} pts · "
                 f"league {self.profile.rating.league()} (resets daily)")

    # --------------------------------------------------------------- game
    def new_game(self):
        rng = SharedRng(secrets.randbits(32))
        puzzle = with_prefill(generate(size=self.size_var.get()), rng)
        self._start(puzzle, daily=False)

    def random_game(self):
        # Weighted size 8..12 (30/25/20/15/10%), see core weights.
        rng = SharedRng(secrets.randbits(32))
        size = random_size(rng)
        self.size_var.set(size)
        self._start(with_prefill(generate(size=size), rng), daily=False)

    def daily_game(self):
        self._start(daily_puzzle(size=self.size_var.get()), daily=True)

    def _start(self, puzzle: Puzzle, daily: bool):
        self.puzzle = puzzle
        self.is_daily = daily
        # Given queens are locked: not in history, clicks ignore them.
        self.marks = {cell: "given" for cell in puzzle.given}
        self.history = []
        self.hints = self.mistakes = 0
        self.elapsed = 0.0
        self.started_at = time.monotonic()
        self.finished = False
        n = puzzle.size
        self.cell = min(CELL, 672 // n)  # 12x12 still fits the window
        self.canvas.config(width=n * self.cell, height=n * self.cell)
        given_note = (f" {len(puzzle.given)} given queen(s) pre-placed."
                      if puzzle.given else "")
        self.status.config(
            text=("Daily puzzle. " if daily else f"{n}×{n}. ") +
                 "One crown per row, column and colour; crowns never touch."
                 + given_note)
        self._draw()

    def _cell_at(self, event) -> tuple[int, int] | None:
        r, c = event.y // self.cell, event.x // self.cell
        if self.puzzle and 0 <= r < self.puzzle.size and 0 <= c < self.puzzle.size:
            return r, c
        return None

    def _snapshot(self):
        self.history.append(dict(self.marks))
        del self.history[:-200]  # cap memory

    def undo(self):
        if self.finished or not self.history:
            return
        self.marks = self.history.pop()
        self.status.config(text="Undone.")
        self._draw()

    def _click(self, event, kind: str):
        cell = self._cell_at(event)
        if cell is None or self.finished or self.marks.get(cell) == "given":
            return
        self._snapshot()
        if self.marks.get(cell) == kind:
            del self.marks[cell]
        else:
            self.marks[cell] = kind
            if kind == "crown" and not self.puzzle.is_solution_cell(*cell):
                # Counted silently; only Check/Hint reveal anything.
                self.mistakes += 1
        self._draw()
        self._maybe_win()

    def _drag(self, event):
        cell = self._cell_at(event)
        if cell and not self.finished and cell not in self.marks:
            # No snapshot here: the press (_click) already took one, so
            # the whole drag stroke undoes as a single step.
            self.marks[cell] = "x"
            self._draw()

    def crowns(self) -> set[tuple[int, int]]:
        return {cell for cell, kind in self.marks.items()
                if kind in ("crown", "given")}

    def _draw(self):
        cv, p = self.canvas, self.puzzle
        cv.config(bg=self.theme.base)
        cv.delete("all")
        conflicts = check_placement(p, self.crowns())["conflicts"]
        xs = {cell for cell, kind in self.marks.items() if kind == "x"}
        dead = dead_units(p, self.crowns(), xs)
        self.undo_button.config(
            state="normal" if self.history and not self.finished else "disabled")
        if dead["rows"] or dead["cols"] or dead["regions"]:
            parts = ([f"row {r + 1}" for r in sorted(dead["rows"])] +
                     [f"column {c + 1}" for c in sorted(dead["cols"])])
            if dead["regions"]:
                parts.append(f"{len(dead['regions'])} colour region(s)")
            self.dead_label.config(
                text="Dead end: no crown can go in " + ", ".join(parts) +
                     " — Undo (Ctrl+Z) or clear some X.")
        else:
            self.dead_label.config(text="")
        # Glass tiles on the dark board base: rounded, small gaps,
        # soft top highlight band fading down (no harsh diagonal
        # split), gentle shade at the bottom.  Cold LED palette is
        # unchanged; only the gradient transition is softened.
        cell = self.cell
        gap = 2
        for r in range(p.size):
            for c in range(p.size):
                x0, y0 = c * cell + gap, r * cell + gap
                x1, y1 = (c + 1) * cell - gap, (r + 1) * cell - gap
                zone = self.theme.zones[p.regions[r][c] % len(self.theme.zones)]
                # Soft vertical gradient in thin bands: highlight at
                # the top easing into the zone colour, then shade.
                bands = 10
                for i in range(bands):
                    frac = i / (bands - 1)
                    if frac < 0.45:  # highlight -> zone, eased
                        k = frac / 0.45
                        fill = blend(blend(zone, self.theme.highlight, 0.38),
                                     zone, k * k * (3 - 2 * k))
                    else:  # zone -> soft bottom shade
                        k = (frac - 0.45) / 0.55
                        fill = blend(zone, self.theme.shadow, 0.22 * k)
                    by0 = y0 + (y1 - y0) * i / bands
                    by1 = y0 + (y1 - y0) * (i + 1) / bands
                    inset = 5 if i in (0, bands - 1) else 0  # rounded feel
                    cv.create_rectangle(x0 + inset, by0, x1 - inset, by1 + 1,
                                        fill=fill, outline="")
                # Thin soft edge: light top, dark bottom.
                cv.create_line(x0 + 4, y0 + 1, x1 - 4, y0 + 1,
                               fill=blend(self.theme.highlight, "#ffffff", 0.35),
                               width=2)
                cv.create_line(x0 + 4, y1 - 1, x1 - 4, y1 - 1,
                               fill=self.theme.shadow, width=2)
                if (r, c) in dead["cells"]:
                    cv.create_rectangle(x0 + 1, y0 + 1, x1 - 1, y1 - 1,
                                        outline="#ff3030", width=3)
                mark = self.marks.get((r, c))
                cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
                if mark == "x":
                    cv.create_text(cx + 1, cy + 1, text="✕",
                                   font=("TkDefaultFont", int(cell * 0.42), "bold"),
                                   fill=blend(self.theme.highlight, "#ffffff", 0.3))
                    cv.create_text(cx, cy, text="✕",
                                   font=("TkDefaultFont", int(cell * 0.42), "bold"),
                                   fill="#ff3030" if (r, c) in dead["cells"]
                                   else "#20242a")
                elif mark in ("crown", "given"):
                    size = int(cell * 0.72)
                    cv.create_text(cx + 2, cy + 3, text=CROWN,
                                   font=("TkDefaultFont", size),
                                   fill=self.theme.shadow)
                    cv.create_text(
                        cx, cy, text=CROWN, font=("TkDefaultFont", size),
                        fill="#ff4040" if (r, c) in conflicts
                        else self.theme.crown)
                    if mark == "given":  # locked: small ring + dot
                        cv.create_oval(cx - cell * 0.34, cy - cell * 0.34,
                                       cx + cell * 0.34, cy + cell * 0.34,
                                       outline=blend(self.theme.highlight,
                                                     "#ffffff", 0.4), width=2)

    def hint(self):
        if self.finished:
            return
        p = self.puzzle
        # First: a wrong crown, else reveal one missing crown.
        for r, c in sorted(self.crowns()):
            if not p.is_solution_cell(r, c):
                self.hints += 1
                self.status.config(text=f"Hint: the crown in row {r + 1} is wrong.")
                return
        for r in range(p.size):
            cell = (r, p.solution[r])
            if self.marks.get(cell) not in ("crown", "given"):
                self._snapshot()
                self.marks[cell] = "crown"
                self.hints += 1
                self._draw()
                self.status.config(text=f"Hint: crown placed in row {r + 1}.")
                self._maybe_win()
                return

    def check(self):
        result = check_placement(self.puzzle, self.crowns())
        if result["complete"]:
            self._maybe_win()
        elif result["conflicts"]:
            self.status.config(text="Some crowns conflict (shown red).")
        else:
            left = self.puzzle.size - len(self.crowns())
            self.status.config(text=f"So far so good — {left} crown(s) to place.")

    def _maybe_win(self):
        if self.finished:
            return
        result = check_placement(self.puzzle, self.crowns())
        if not result["complete"]:
            return
        # Unique solution => a complete legal placement IS the solution.
        self.finished = True
        self.elapsed = time.monotonic() - (self.started_at or time.monotonic())
        points = score_result(self.puzzle.size, self.elapsed,
                              self.hints, self.mistakes, self.is_daily,
                              given=len(self.puzzle.given))
        total = self.profile.rating.add(points)
        self.profile.save()
        self._refresh_account_label()
        self.status.config(
            text=f"Solved in {self.elapsed:.0f}s! +{points} pts "
                 f"(today {total}, league {self.profile.rating.league()}).")
        if self.profile.backend_token:
            threading.Thread(target=self._push_result, args=(points,),
                             daemon=True).start()

    def _push_result(self, points: int):
        try:
            self.sync.submit_result(self.puzzle.size, self.elapsed,
                                    points, self.is_daily)
        except Exception:
            pass  # submit_result already queues offline

    def _tick(self):
        if self.theme_override is None:
            current = theme_for_time()  # noon crossing swaps lighting
            if current is not self.theme:
                self.theme = current
                self._refresh_theme_button()
                self._draw()
        if self.started_at and not self.finished:
            secs = int(time.monotonic() - self.started_at)
            self.timer_label.config(text=f"{secs // 60:02d}:{secs % 60:02d}")
        self.after(500, self._tick)

    # ------------------------------------------------------------ account
    def account_dialog(self):
        win = tk.Toplevel(self)
        win.title("Account")
        win.resizable(False, False)
        ttk.Label(win, text=f"Current: {self.profile.display_name}",
                  padding=8).pack(anchor="w")

        def local(register: bool):
            username = simpledialog.askstring("Username", "Username:", parent=win)
            if not username:
                return
            password = simpledialog.askstring("Password", "Password:",
                                              show="*", parent=win)
            if not password:
                return
            try:
                if register:
                    self.profile.register_local(username, password)
                elif not self.profile.login_local(username, password):
                    messagebox.showerror("Login", "Invalid credentials "
                                         "(local account is per-device).", parent=win)
                    return
                # Mirror the same credentials to the backend for multi-device.
                try:
                    (self.sync.register if register else self.sync.login)(
                        username, password)
                    note = "Backend account linked — multi-device sync on."
                except SyncError as exc:
                    note = f"Local only for now (backend: {exc})."
                self._refresh_account_label()
                messagebox.showinfo("Account", note, parent=win)
                win.destroy()
            except ValueError as exc:
                messagebox.showerror("Account", str(exc), parent=win)

        ttk.Button(win, text="Register (local + backend)",
                   command=lambda: local(True)).pack(fill="x", padx=8, pady=2)
        ttk.Button(win, text="Log in (local + backend)",
                   command=lambda: local(False)).pack(fill="x", padx=8, pady=2)
        for provider in ("google", "microsoft"):
            label = f"Sign in with {provider.title()}"
            if not sso.is_configured(provider):
                label += " (needs client id, see README)"
            ttk.Button(win, text=label,
                       command=lambda p=provider: self._sso_login(p, win)
                       ).pack(fill="x", padx=8, pady=2)

    def _sso_login(self, provider: str, win):
        def work():
            try:
                identity = sso.login(provider)
                self.profile.set_sso_identity(
                    provider, identity["subject"], identity["display_name"],
                    identity["tokens"])
                try:
                    self.sync.login_sso(provider, identity["tokens"]["id_token"])
                except SyncError:
                    pass  # local SSO identity still saved
                self.after(0, self._refresh_account_label)
                self.after(0, win.destroy)
            except Exception as exc:  # SSOError, network, ...
                self.after(0, lambda: messagebox.showerror(
                    "SSO", str(exc), parent=win))
        threading.Thread(target=work, daemon=True).start()

    def sync_now(self):
        def work():
            try:
                sent = self.sync.flush_queue()
                me = self.sync.me()
                msg = (f"Synced ({sent} queued result(s) sent). "
                       f"Server: today {me['today_points']} pts, "
                       f"league {me['league']}.")
            except SyncError as exc:
                msg = str(exc)
            self.after(0, lambda: self.status.config(text=msg))
        threading.Thread(target=work, daemon=True).start()

    def show_leaderboard(self):
        def work():
            try:
                entries = self.sync.leaderboard()
                lines = [f"{e['rank']}. {e['username']} — {e['today_points']} pts "
                         f"({e['league']}, {e['games_today']} games)"
                         for e in entries] or ["No results today yet."]
            except SyncError as exc:
                lines = [f"Backend unreachable: {exc}",
                         f"Local: {self.profile.display_name} — "
                         f"{self.profile.rating.today_points()} pts today "
                         f"({self.profile.rating.league()})"]
            self.after(0, lambda: messagebox.showinfo(
                "Daily league (resets every day)", "\n".join(lines)))
        threading.Thread(target=work, daemon=True).start()


def main():
    QueensApp().mainloop()


if __name__ == "__main__":
    main()
