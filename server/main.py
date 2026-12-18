"""FastAPI backend stub: accounts, multi-device sync, daily league.

Run:  pip install -r server/requirements.txt
      uvicorn server.main:app --host 0.0.0.0 --port 8000
Then point clients at it with QUEENS_BACKEND=http://<host>:8000

Endpoints
  POST /auth/register {username, password}      -> {token}
  POST /auth/login    {username, password}      -> {token}
  POST /auth/sso      {provider, id_token}      -> {token}  (placeholder:
                        id_token is NOT signature-verified in this stub)
  POST /results       {size, seconds, points, daily, day?}  (Bearer token)
  GET  /me                                      -> today's rating/league
  GET  /leaderboard?day=YYYY-MM-DD              -> daily league table
Rating resets daily because points are bucketed by day (see logic.py).
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from fastapi import Depends, FastAPI, Header, HTTPException  # noqa: E402
from pydantic import BaseModel  # noqa: E402

from server.logic import Store, parse_token  # noqa: E402

app = FastAPI(title="Queens Clone backend (stub)")
store = Store(os.environ.get("QUEENS_DB", "queens_server.db"))


class Credentials(BaseModel):
    username: str
    password: str


class SSORequest(BaseModel):
    provider: str
    id_token: str


class ResultIn(BaseModel):
    size: int
    seconds: float
    points: int
    daily: bool = False
    day: str | None = None


def current_user(authorization: str = Header(default="")) -> str:
    token = authorization.removeprefix("Bearer ").strip()
    username = parse_token(token) if token else None
    if not username:
        raise HTTPException(401, "missing or invalid token")
    return username


@app.get("/health")
def health():
    return {"ok": True}


@app.post("/auth/register")
def register(body: Credentials):
    try:
        return {"token": store.register(body.username, body.password)}
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@app.post("/auth/login")
def login(body: Credentials):
    try:
        return {"token": store.login(body.username, body.password)}
    except ValueError as exc:
        raise HTTPException(401, str(exc)) from exc


@app.post("/auth/sso")
def sso(body: SSORequest):
    try:
        return {"token": store.login_sso(body.provider, body.id_token)}
    except ValueError as exc:
        raise HTTPException(401, str(exc)) from exc


@app.post("/results")
def add_result(body: ResultIn, username: str = Depends(current_user)):
    return store.add_result(username, body.size, body.seconds,
                            body.points, body.daily, body.day)


@app.get("/me")
def me(username: str = Depends(current_user)):
    return store.summary(username)


@app.get("/leaderboard")
def leaderboard(day: str | None = None):
    return {"entries": store.leaderboard(day)}
