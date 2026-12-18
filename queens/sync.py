"""Multi-device sync client for the FastAPI backend stub (server/main.py).

Same account on several devices: register/login once per device, the
backend holds the authoritative daily rating + league, every device
pushes results and pulls the leaderboard.  Offline results are queued
locally and flushed on the next successful sync.
"""
from __future__ import annotations

import json
import os
import urllib.error
import urllib.request
from datetime import date

from .accounts import Profile, home_dir

DEFAULT_BASE = os.environ.get("QUEENS_BACKEND", "http://127.0.0.1:8000")


class SyncError(RuntimeError):
    pass


class SyncClient:
    def __init__(self, profile: Profile, base_url: str = DEFAULT_BASE):
        self.profile = profile
        self.base = base_url.rstrip("/")

    def _call(self, method: str, path: str, payload: dict | None = None,
              auth: bool = True) -> dict:
        data = json.dumps(payload).encode() if payload is not None else None
        req = urllib.request.Request(self.base + path, data=data, method=method)
        req.add_header("Content-Type", "application/json")
        if auth and self.profile.backend_token:
            req.add_header("Authorization", f"Bearer {self.profile.backend_token}")
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:  # noqa: S310
                return json.loads(resp.read() or b"{}")
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode(errors="replace")[:300]
            raise SyncError(f"{method} {path} -> HTTP {exc.code}: {detail}") from exc
        except OSError as exc:
            raise SyncError(f"backend unreachable at {self.base}: {exc}") from exc

    # -- account ---------------------------------------------------------
    def register(self, username: str, password: str) -> dict:
        out = self._call("POST", "/auth/register",
                         {"username": username, "password": password}, auth=False)
        self.profile.set_backend_token(out["token"])
        return out

    def login(self, username: str, password: str) -> dict:
        out = self._call("POST", "/auth/login",
                         {"username": username, "password": password}, auth=False)
        self.profile.set_backend_token(out["token"])
        return out

    def login_sso(self, provider: str, id_token: str) -> dict:
        """Exchange a provider id_token for a backend token.

        The backend stub accepts it unverified (placeholder); production
        must verify the signature against the provider JWKS there.
        """
        out = self._call("POST", "/auth/sso",
                         {"provider": provider, "id_token": id_token}, auth=False)
        self.profile.set_backend_token(out["token"])
        return out

    # -- results / rating --------------------------------------------------
    @property
    def _queue_path(self):
        return home_dir() / "pending_results.json"

    def _queue(self) -> list[dict]:
        if self._queue_path.exists():
            try:
                return json.loads(self._queue_path.read_text(encoding="utf-8"))
            except ValueError:
                return []
        return []

    def submit_result(self, size: int, seconds: float, points: int,
                      daily: bool = False) -> dict:
        """Push one result; queue it offline if the backend is down."""
        payload = {"size": size, "seconds": round(seconds, 1),
                   "points": points, "daily": daily,
                   "day": date.today().isoformat()}
        try:
            return self._call("POST", "/results", payload)
        except SyncError:
            queue = self._queue()
            queue.append(payload)
            self._queue_path.write_text(json.dumps(queue), encoding="utf-8")
            return {"queued_offline": True, "pending": len(queue)}

    def flush_queue(self) -> int:
        queue, sent = self._queue(), 0
        for payload in list(queue):
            self._call("POST", "/results", payload)  # raises if still offline
            queue.remove(payload)
            sent += 1
        self._queue_path.write_text(json.dumps(queue), encoding="utf-8")
        return sent

    def me(self) -> dict:
        return self._call("GET", "/me")

    def leaderboard(self, day: date | None = None) -> list[dict]:
        query = f"?day={day.isoformat()}" if day else ""
        return self._call("GET", f"/leaderboard{query}", auth=False)["entries"]
