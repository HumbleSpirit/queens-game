"""Backend domain logic, framework-free so it is unit-testable headlessly.

Storage: SQLite (stdlib).  Daily rating reset is structural: points are
summed per (user, day); a new day simply starts at 0.  League is derived
from today's points.  Auth tokens are HMAC-signed (stdlib) — fine for a
stub/demo, replace with proper JWT + a real secret manager in production.
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import secrets
import sqlite3
import sys
import time
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from queens.rating import league_for  # noqa: E402

SECRET = os.environ.get("QUEENS_SERVER_SECRET", "dev-only-change-me").encode()


def _hash_pw(password: str, salt: bytes) -> str:
    return hashlib.pbkdf2_hmac("sha256", password.encode(), salt, 200_000).hex()


def make_token(username: str, ttl_seconds: int = 7 * 24 * 3600) -> str:
    payload = {"sub": username, "exp": int(time.time()) + ttl_seconds}
    body = base64.urlsafe_b64encode(json.dumps(payload).encode()).rstrip(b"=")
    sig = hmac.new(SECRET, body, hashlib.sha256).digest()
    return body.decode() + "." + base64.urlsafe_b64encode(sig).rstrip(b"=").decode()


def parse_token(token: str) -> str | None:
    try:
        body, sig = token.split(".")
        expected = hmac.new(SECRET, body.encode(), hashlib.sha256).digest()
        given = base64.urlsafe_b64decode(sig + "=" * (-len(sig) % 4))
        if not hmac.compare_digest(expected, given):
            return None
        payload = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))
        if payload["exp"] < time.time():
            return None
        return payload["sub"]
    except Exception:
        return None


class Store:
    def __init__(self, db_path: str = "queens_server.db"):
        self.db = sqlite3.connect(db_path, check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.executescript(
            """
            CREATE TABLE IF NOT EXISTS users(
                username TEXT PRIMARY KEY,
                pw_salt TEXT, pw_hash TEXT,
                provider TEXT DEFAULT 'local',
                created_at TEXT DEFAULT CURRENT_TIMESTAMP);
            CREATE TABLE IF NOT EXISTS results(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                username TEXT NOT NULL REFERENCES users(username),
                day TEXT NOT NULL, size INTEGER, seconds REAL,
                points INTEGER NOT NULL, daily INTEGER DEFAULT 0,
                created_at TEXT DEFAULT CURRENT_TIMESTAMP);
            CREATE INDEX IF NOT EXISTS idx_results_day ON results(day);
            """)
        self.db.commit()

    # -- accounts ---------------------------------------------------------
    def register(self, username: str, password: str) -> str:
        username = username.strip()
        if len(username) < 3 or len(password) < 6:
            raise ValueError("username >= 3 chars, password >= 6 chars")
        salt = secrets.token_bytes(16)
        try:
            self.db.execute(
                "INSERT INTO users(username, pw_salt, pw_hash) VALUES (?,?,?)",
                (username, salt.hex(), _hash_pw(password, salt)))
            self.db.commit()
        except sqlite3.IntegrityError:
            raise ValueError("username already taken") from None
        return make_token(username)

    def login(self, username: str, password: str) -> str:
        row = self.db.execute("SELECT * FROM users WHERE username=?",
                              (username.strip(),)).fetchone()
        if row is None or not row["pw_hash"]:
            raise ValueError("invalid credentials")
        candidate = _hash_pw(password, bytes.fromhex(row["pw_salt"]))
        if not hmac.compare_digest(candidate, row["pw_hash"]):
            raise ValueError("invalid credentials")
        return make_token(row["username"])

    def login_sso(self, provider: str, id_token: str) -> str:
        """Placeholder SSO: decode claims WITHOUT signature verification.

        Production must verify the id_token against the provider JWKS
        (Google/Microsoft) and check iss/aud/exp before trusting `sub`.
        """
        try:
            payload = id_token.split(".")[1]
            claims = json.loads(base64.urlsafe_b64decode(
                payload + "=" * (-len(payload) % 4)))
            subject = claims["sub"]
        except Exception:
            raise ValueError("malformed id_token") from None
        username = f"{provider}:{subject}"
        self.db.execute(
            "INSERT OR IGNORE INTO users(username, provider) VALUES (?,?)",
            (username, provider))
        self.db.commit()
        return make_token(username)

    # -- results / rating / league -----------------------------------------
    def add_result(self, username: str, size: int, seconds: float,
                   points: int, daily: bool = False,
                   day: str | None = None) -> dict:
        day = day or date.today().isoformat()
        self.db.execute(
            "INSERT INTO results(username, day, size, seconds, points, daily)"
            " VALUES (?,?,?,?,?,?)",
            (username, day, size, seconds, int(points), int(daily)))
        self.db.commit()
        return self.summary(username, day)

    def summary(self, username: str, day: str | None = None) -> dict:
        day = day or date.today().isoformat()
        row = self.db.execute(
            "SELECT COALESCE(SUM(points),0) AS pts, COUNT(*) AS games"
            " FROM results WHERE username=? AND day=?",
            (username, day)).fetchone()
        points = int(row["pts"])  # a new day has no rows -> rating reset to 0
        return {"username": username, "day": day, "today_points": points,
                "league": league_for(points), "games_today": int(row["games"])}

    def leaderboard(self, day: str | None = None, limit: int = 50) -> list[dict]:
        day = day or date.today().isoformat()
        rows = self.db.execute(
            "SELECT username, SUM(points) AS pts, COUNT(*) AS games"
            " FROM results WHERE day=? GROUP BY username"
            " ORDER BY pts DESC LIMIT ?", (day, limit)).fetchall()
        return [{"rank": i + 1, "username": r["username"],
                 "today_points": int(r["pts"]), "league": league_for(int(r["pts"])),
                 "games_today": int(r["games"])} for i, r in enumerate(rows)]
