"""Local accounts + on-disk profile (works fully offline).

Storage: ~/.queens_clone/profile.json  (override with QUEENS_HOME).
Passwords are never stored in plain text: PBKDF2-HMAC-SHA256 with a
per-account salt.  This is a local convenience account; the real
multi-device identity lives on the backend / in SSO (see sso.py, sync.py).
"""
from __future__ import annotations

import hashlib
import hmac
import json
import os
import secrets
from pathlib import Path

from .rating import DailyRating


def home_dir() -> Path:
    override = os.environ.get("QUEENS_HOME")
    path = Path(override) if override else Path.home() / ".queens_clone"
    path.mkdir(parents=True, exist_ok=True)
    return path


def hash_password(password: str, salt: bytes | None = None) -> tuple[str, str]:
    salt = salt or secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, 200_000)
    return salt.hex(), digest.hex()


def verify_password(password: str, salt_hex: str, digest_hex: str) -> bool:
    _, candidate = hash_password(password, bytes.fromhex(salt_hex))
    return hmac.compare_digest(candidate, digest_hex)


class Profile:
    """Local profile: account, daily rating buckets, sync/SSO tokens."""

    def __init__(self, data: dict | None = None):
        self.data = data or {}
        self.rating = DailyRating(self.data.get("rating_by_day", {}))

    # -- persistence -----------------------------------------------------
    @property
    def path(self) -> Path:
        return home_dir() / "profile.json"

    @classmethod
    def load(cls) -> "Profile":
        path = home_dir() / "profile.json"
        if path.exists():
            try:
                return cls(json.loads(path.read_text(encoding="utf-8")))
            except (ValueError, OSError):
                pass
        return cls()

    def save(self) -> None:
        self.data["rating_by_day"] = self.rating.to_dict()
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.data, indent=2), encoding="utf-8")
        try:
            os.chmod(tmp, 0o600)  # tokens live here; best effort on Windows
        except OSError:
            pass
        tmp.replace(self.path)

    # -- local account ---------------------------------------------------
    @property
    def username(self) -> str | None:
        return self.data.get("username")

    @property
    def display_name(self) -> str:
        return self.data.get("display_name") or self.username or "Guest"

    def register_local(self, username: str, password: str) -> None:
        username = username.strip()
        if len(username) < 3:
            raise ValueError("username must be at least 3 characters")
        if len(password) < 6:
            raise ValueError("password must be at least 6 characters")
        salt, digest = hash_password(password)
        self.data.update(username=username, display_name=username,
                         pw_salt=salt, pw_hash=digest, auth="local")
        self.save()

    def login_local(self, username: str, password: str) -> bool:
        if self.data.get("username") != username.strip():
            return False
        ok = verify_password(password, self.data.get("pw_salt", ""),
                             self.data.get("pw_hash", ""))
        if ok:
            self.data["auth"] = "local"
            self.save()
        return ok

    def set_sso_identity(self, provider: str, subject: str,
                         display_name: str, tokens: dict) -> None:
        self.data.update(username=f"{provider}:{subject}",
                         display_name=display_name or subject,
                         auth=f"sso:{provider}", sso_tokens=tokens)
        self.save()

    def set_backend_token(self, token: str | None) -> None:
        self.data["backend_token"] = token
        self.save()

    @property
    def backend_token(self) -> str | None:
        return self.data.get("backend_token")
