"""Headless tests: generator uniqueness, solver, rating, accounts, backend.

Run:  python -m unittest discover -s tests -v
"""
import os
import sys
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
os.environ["QUEENS_HOME"] = tempfile.mkdtemp(prefix="queens-test-")

from queens.accounts import Profile, hash_password, verify_password  # noqa: E402
from queens.core import (check_placement, daily_puzzle, find_solutions,  # noqa: E402
                         generate)
from queens.rating import DailyRating, league_for, score_result  # noqa: E402
from queens.sso import decode_id_token_payload, is_configured  # noqa: E402
from server.logic import Store, make_token, parse_token  # noqa: E402


class TestGenerator(unittest.TestCase):
    def test_unique_solution_all_sizes(self):
        for size in range(5, 11):
            for seed in (1, 42, 2026):
                p = generate(size=size, seed=seed * 100 + size)
                sols = find_solutions(size, p.regions, limit=2)
                self.assertEqual(len(sols), 1, f"size={size} seed={seed}")
                self.assertEqual(sols[0], p.solution)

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


if __name__ == "__main__":
    unittest.main()
