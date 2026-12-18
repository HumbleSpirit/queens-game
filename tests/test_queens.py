"""Headless tests: generator uniqueness, solver, rating, accounts, backend.

Run:  python -m unittest discover -s tests -v
"""
import os
import sys
import tempfile
import unittest
from datetime import date, datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
os.environ["QUEENS_HOME"] = tempfile.mkdtemp(prefix="queens-test-")

from queens.accounts import Profile, hash_password, verify_password  # noqa: E402
from queens.core import (PREFILL_WEIGHTS, RANDOM_SIZE_WEIGHTS, SharedRng,  # noqa: E402
                         check_placement, choose_prefill, daily_puzzle,
                         daily_seed, dead_units, find_solutions, generate,
                         prefill_count, random_size, weighted_choice,
                         with_prefill)
from queens.rating import DailyRating, league_for, score_result  # noqa: E402
from queens.themes import COLD, GOLDEN, blend, theme_for_time
from queens.sso import decode_id_token_payload, is_configured  # noqa: E402
from server.logic import Store, make_token, parse_token  # noqa: E402


class TestGenerator(unittest.TestCase):
    def test_unique_solution_all_sizes(self):
        for size in range(5, 13):
            # 11/12 generation takes seconds; one seed keeps CI fast.
            for seed in (1, 42, 2026) if size <= 10 else (42,):
                p = generate(size=size, seed=seed * 100 + size)
                sols = find_solutions(size, p.regions, limit=2)
                self.assertEqual(len(sols), 1, f"size={size} seed={seed}")
                self.assertEqual(sols[0], p.solution)

    def test_shared_rng_golden_vector_matches_dart(self):
        # Same vector pinned in mobile/test/core_test.dart: if either side
        # changes its PRNG/shuffle/seed, desktop and mobile daily boards
        # diverge and this test must fail there too.
        rng = SharedRng(42)
        self.assertEqual([rng.next_u32() for _ in range(5)],
                         [2581720956, 1925393290, 3661312704,
                          2876485805, 750819978])
        self.assertEqual(daily_seed(date(2026, 12, 18), 8), 2892483288)
        p = daily_puzzle(date(2026, 12, 18), size=8)
        self.assertEqual(p.solution, (1, 6, 0, 2, 5, 3, 7, 4))
        self.assertEqual(p.regions[0], (0, 0, 1, 1, 1, 1, 1, 1))
        self.assertEqual(p.regions[7], (3, 3, 3, 7, 7, 6, 6, 6))

    def test_solution_obeys_rules(self):
        p = generate(size=8, seed=7)
        crowns = {(r, p.solution[r]) for r in range(8)}
        result = check_placement(p, crowns)
        self.assertTrue(result["complete"] and result["ok"])

    def test_regions_connected_and_one_crown_each(self):
        p = generate(size=9, seed=99)
        for rid in range(9):
            cells = {(r, c) for r in range(9) for c in range(9)
                     if p.regions[r][c] == rid}
            self.assertTrue(cells)
            self.assertEqual(sum(1 for r in range(9)
                                 if p.regions[r][p.solution[r]] == rid), 1)
            seen, stack = {next(iter(cells))}, [next(iter(cells))]
            while stack:
                r, c = stack.pop()
                for dr, dc in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    nb = (r + dr, c + dc)
                    if nb in cells and nb not in seen:
                        seen.add(nb)
                        stack.append(nb)
            self.assertEqual(seen, cells, f"region {rid} disconnected")

    def test_daily_is_deterministic_across_devices(self):
        a = daily_puzzle(date(2026, 12, 18), size=8)
        b = daily_puzzle(date(2026, 12, 18), size=8)
        c = daily_puzzle(date(2026, 12, 19), size=8)
        self.assertEqual(a.regions, b.regions)
        self.assertEqual(a.solution, b.solution)
        self.assertNotEqual(a.regions, c.regions)

    def test_conflicts_detected(self):
        p = generate(size=6, seed=3)
        touching = {(0, 0), (1, 1)}  # diagonal touch
        self.assertFalse(check_placement(p, touching)["ok"])
        same_col = {(0, 2), (3, 2)}
        self.assertFalse(check_placement(p, same_col)["ok"])


class TestRating(unittest.TestCase):
    def test_daily_reset(self):
        rating = DailyRating()
        today = date(2026, 12, 18)
        rating.add(300, today)
        self.assertEqual(rating.today_points(today), 300)
        # Next day: no bucket yet -> rating has reset to 0.
        self.assertEqual(rating.today_points(today + timedelta(days=1)), 0)
        self.assertEqual(rating.league(today + timedelta(days=1)), "Wood")

    def test_leagues_and_scoring(self):
        self.assertEqual(league_for(0), "Wood")
        self.assertEqual(league_for(650), "Gold")
        self.assertEqual(league_for(99999), "Diamond")
        fast = score_result(8, seconds=60)
        slow = score_result(8, seconds=600, hints=2, mistakes=3)
        self.assertGreater(fast, slow)
        self.assertGreater(score_result(8, 60, daily=True), fast)


class TestAccounts(unittest.TestCase):
    def test_password_hashing(self):
        salt, digest = hash_password("secret1")
        self.assertTrue(verify_password("secret1", salt, digest))
        self.assertFalse(verify_password("wrong", salt, digest))

    def test_local_register_login_and_persistence(self):
        profile = Profile()
        profile.register_local("sergey", "secret1")
        self.assertTrue(Profile.load().login_local("sergey", "secret1"))
        self.assertFalse(Profile.load().login_local("sergey", "nope-nope"))

    def test_sso_placeholder_without_client_id(self):
        self.assertFalse(is_configured("google"))
        import base64, json
        payload = base64.urlsafe_b64encode(
            json.dumps({"sub": "123", "name": "S"}).encode()).rstrip(b"=").decode()
        claims = decode_id_token_payload(f"hdr.{payload}.sig")
        self.assertEqual(claims["sub"], "123")


class TestBackendLogic(unittest.TestCase):
    def setUp(self):
        self.store = Store(":memory:")

    def test_register_login_token(self):
        token = self.store.register("alice", "secret1")
        self.assertEqual(parse_token(token), "alice")
        self.assertEqual(parse_token(self.store.login("alice", "secret1")), "alice")
        with self.assertRaises(ValueError):
            self.store.login("alice", "wrong-pass")
        with self.assertRaises(ValueError):
            self.store.register("alice", "secret1")  # taken
        self.assertIsNone(parse_token(token + "tamper"))
        self.assertEqual(parse_token(make_token("bob")), "bob")

    def test_daily_rating_reset_and_leaderboard(self):
        self.store.register("alice", "secret1")
        self.store.register("bob", "secret1")
        day1, day2 = "2026-12-18", "2026-12-19"
        self.store.add_result("alice", 8, 90, 250, day=day1)
        self.store.add_result("alice", 8, 80, 260, day=day1)
        self.store.add_result("bob", 8, 200, 180, day=day1)
        board = self.store.leaderboard(day1)
        self.assertEqual([e["username"] for e in board], ["alice", "bob"])
        self.assertEqual(board[0]["today_points"], 510)
        self.assertEqual(board[0]["league"], "Silver")
        # Next day everyone starts from 0 again.
        self.assertEqual(self.store.summary("alice", day2)["today_points"], 0)
        self.assertEqual(self.store.leaderboard(day2), [])

    def test_sso_placeholder_creates_user(self):
        import base64, json
        payload = base64.urlsafe_b64encode(
            json.dumps({"sub": "g-42"}).encode()).rstrip(b"=").decode()
        token = self.store.login_sso("google", f"hdr.{payload}.sig")
        self.assertEqual(parse_token(token), "google:g-42")


class TestDeadUnits(unittest.TestCase):
    def setUp(self):
        self.p = generate(size=8, seed=7)

    def test_empty_board_nothing_dead(self):
        d = dead_units(self.p, set(), set())
        self.assertEqual(d["rows"], d["cols"])
        self.assertEqual(d["rows"], set())
        self.assertEqual(d["regions"], set())
        self.assertEqual(d["cells"], set())

    def test_row_all_x_is_dead(self):
        # Screenshot case: a whole row crossed out, no crown in it.
        xs = {(3, c) for c in range(8)}
        d = dead_units(self.p, set(), xs)
        self.assertIn(3, d["rows"])
        self.assertTrue(all((3, c) in d["cells"] for c in range(8)))

    def test_column_all_x_is_dead(self):
        xs = {(r, 5) for r in range(8)}
        d = dead_units(self.p, set(), xs)
        self.assertIn(5, d["cols"])

    def test_region_all_x_is_dead(self):
        rid = self.p.regions[0][0]
        xs = {(r, c) for r in range(8) for c in range(8)
              if self.p.regions[r][c] == rid}
        d = dead_units(self.p, set(), xs)
        self.assertIn(rid, d["regions"])

    def test_crown_blocking_makes_unit_dead_without_x(self):
        # Crown in row 0 blocks its column/region/neighbours; cross out
        # the rest of some other row except cells the crown blocks.
        crown = (0, self.p.solution[0])
        xs = {(1, c) for c in range(8)
              if abs(c - crown[1]) > 1 and self.p.regions[1][c] != self.p.regions[0][crown[1]]}
        d = dead_units(self.p, {crown}, xs)
        self.assertIn(1, d["rows"])       # remaining cells touch the crown
        self.assertNotIn(0, d["rows"])    # row with a crown is never dead
        self.assertNotIn(crown[1], d["cols"])

    def test_partial_correct_solution_nothing_dead(self):
        crowns = {(r, self.p.solution[r]) for r in range(4)}
        d = dead_units(self.p, crowns, set())
        self.assertEqual(d["rows"], set())
        self.assertEqual(d["cols"], set())
        self.assertEqual(d["regions"], set())

    def test_one_available_cell_not_dead(self):
        xs = {(3, c) for c in range(8) if c != 2}
        d = dead_units(self.p, set(), xs)
        self.assertNotIn(3, d["rows"])


if __name__ == "__main__":
    unittest.main()


class TestLightingThemes(unittest.TestCase):
    def test_noon_switch(self):
        self.assertIs(theme_for_time(datetime(2026, 12, 18, 0, 0)), COLD)
        self.assertIs(theme_for_time(datetime(2026, 12, 18, 11, 59)), COLD)
        self.assertIs(theme_for_time(datetime(2026, 12, 18, 12, 0)), GOLDEN)
        self.assertIs(theme_for_time(datetime(2026, 12, 18, 23, 59)), GOLDEN)

    def test_theme_palettes_cover_all_sizes(self):
        for theme in (COLD, GOLDEN):
            self.assertGreaterEqual(len(theme.zones), 12)
            self.assertEqual(len(set(theme.zones)), len(theme.zones))
        self.assertEqual(COLD.base, "#2B3036")
        self.assertEqual(COLD.highlight, "#E8F2FF")
        self.assertEqual(COLD.crown, "#D8AE48")
        self.assertEqual(GOLDEN.base, "#1F1D1B")
        self.assertEqual(GOLDEN.highlight, "#FFB866")
        self.assertEqual(GOLDEN.crown, "#E5B542")

    def test_blend(self):
        self.assertEqual(blend("#000000", "#ffffff", 0.5), "#808080")
        self.assertEqual(blend("#1B9E4B", "#1B9E4B", 0.7), "#1b9e4b")


class TestRandomSetup(unittest.TestCase):
    def test_weight_tables(self):
        self.assertEqual(RANDOM_SIZE_WEIGHTS,
                         ((8, 30), (9, 25), (10, 20), (11, 15), (12, 10)))
        self.assertEqual(sum(w for _, w in RANDOM_SIZE_WEIGHTS), 100)
        # Given queens: 91% none, at least one in 9% of games.
        self.assertEqual(PREFILL_WEIGHTS,
                         ((0, 910), (1, 50), (2, 26), (3, 14)))
        self.assertEqual(sum(w for _, w in PREFILL_WEIGHTS), 1000)

    def test_weighted_distribution_seeded(self):
        rng = SharedRng(20261218)
        sizes = [random_size(rng) for _ in range(20000)]
        for size, pct in RANDOM_SIZE_WEIGHTS:
            share = sizes.count(size) / len(sizes) * 100
            self.assertAlmostEqual(share, pct, delta=2.0, msg=f"size {size}")
        rng = SharedRng(20261218)
        counts = [prefill_count(rng, 10) for _ in range(20000)]
        for count, permille in PREFILL_WEIGHTS:
            share = counts.count(count) / len(counts) * 1000
            self.assertAlmostEqual(share, permille, delta=25,
                                   msg=f"prefill {count}")
        self.assertAlmostEqual(
            sum(1 for c in counts if c > 0) / len(counts), 0.09, delta=0.02)

    def test_prefill_cells_are_solution_and_capped(self):
        p = generate(size=8, seed=7)
        given = choose_prefill(p, SharedRng(1), count=3)
        self.assertEqual(len(given), 3)
        for r, c in given:
            self.assertTrue(p.is_solution_cell(r, c))
        # Cap: at least two queens left for the player.
        for _ in range(200):
            self.assertLessEqual(prefill_count(SharedRng(_), 5), 3)
        p2 = with_prefill(p, SharedRng(42))
        self.assertTrue(all(p2.is_solution_cell(r, c) for r, c in p2.given))
        self.assertLess(score_result(8, 60, given=2), score_result(8, 60))
