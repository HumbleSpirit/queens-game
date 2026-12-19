# Queens — desktop clone (crowns, not cats)

[![Release binaries](https://github.com/HumbleSpirit/queens-game/actions/workflows/release.yml/badge.svg?branch=main)](https://github.com/HumbleSpirit/queens-game/actions/workflows/release.yml)

A showable MVP of the Queens puzzle (LinkedIn Queens / Meowdoku rules,
but with crowns ♛): one crown in every row, column and colour region,
crowns never touch — not even diagonally.

**Stack choice:** the client is pure Python 3.10+ **stdlib only**
(tkinter GUI). PySide6 was not available in the build environment, and
tkinter needs zero installs on Windows / Linux / macOS, which makes the
demo trivial to run and to package. The core (generator, solver, rating,
accounts, sync, SSO) is UI-independent, so swapping tkinter for PySide6
later only touches `queens/app.py`.

## Run the game

```bash
python main.py            # Windows: py main.py
```

No dependencies. On some Linux distros tkinter is a separate package:
`sudo apt install python3-tk`.

Controls: left click = X mark (drag to paint), right click / double
click = crown, or use the "Click places" mode toggle (trackpads).
Board sizes 5×5 … 12×12 (12 distinct region colours per lighting
theme), timer, Hint (wrong crown / reveal one crown),
Check (conflicts shown red), Daily puzzle (same board on every device,
seeded by date).

**Random 8–12** mode picks a board size by weight — 8: 30%, 9: 25%,
10: 20%, 11: 15%, 12: 10% (smaller boards quicker/friendlier, 11/12 a
rarer challenge). Free games also roll for pre-placed *given* queens
on correct cells (locked, ringed, excluded from Undo, −10 pts each):
none 91%, one 5%, two 2.6%, three 1.4% — at least one in 9% of games.
Weights are constants in `queens/core.py` / `mobile/lib/core.dart`.

## Accounts, rating, league, multi-device

- **Local account** (offline): Account… → Register/Log in. Password is
  PBKDF2-hashed; profile lives in `~/.queens_clone/profile.json`
  (override with `QUEENS_HOME`).
- **Rating resets daily**: points are bucketed by calendar date, so a
  new day starts at 0. League is derived from today's points:
  Wood <200 ≤ Bronze <400 ≤ Silver <650 ≤ Gold <1000 ≤ Platinum
  <1500 ≤ Diamond. Scoring rewards bigger boards, speed vs par,
  penalises hints/mistakes, daily puzzle ×1.5.
- **Multi-device sync**: run the backend (below), register with the
  same username/password on each device; results push to the server
  (queued offline, flushed by "Sync now"), Leaderboard shows today's
  league table. Point clients at a non-local server with
  `QUEENS_BACKEND=https://your-host`.

## Backend (FastAPI stub)

```bash
pip install -r server/requirements.txt
QUEENS_SERVER_SECRET='change-me' uvicorn server.main:app --host 0.0.0.0 --port 8000
```

SQLite storage (`QUEENS_DB` to relocate). Endpoints:
`POST /auth/register`, `POST /auth/login`, `POST /auth/sso`,
`POST /results` (Bearer), `GET /me`, `GET /leaderboard?day=YYYY-MM-DD`,
`GET /health`. Domain logic is framework-free in `server/logic.py`.

## SSO setup (Google / Microsoft) — needs your client IDs

The desktop OAuth2/OIDC flow is implemented (authorization code + PKCE,
loopback redirect, stdlib only, `queens/sso.py`), but real sign-in
needs **your own** registered OAuth client — nobody can ship that for you:

1. Google: Google Cloud Console → APIs & Services → Credentials →
   Create OAuth client ID → type **Desktop app**.
   Microsoft: Entra ID → App registrations → add platform
   **Mobile and desktop applications**, redirect URI `http://localhost`.
2. Export the client id before starting the game:

```bash
export QUEENS_GOOGLE_CLIENT_ID=...apps.googleusercontent.com
export QUEENS_MICROSOFT_CLIENT_ID=...
export QUEENS_MICROSOFT_TENANT=common   # optional
```

3. Account… → "Sign in with Google/Microsoft" opens the browser; the
   identity and tokens are stored in the local profile, and the
   id_token is exchanged with the backend (`POST /auth/sso`) so the
   same SSO account syncs across devices.

⚠️ **Before production:** verify the id_token signature against the
provider JWKS on the backend (iss/aud/exp too). This stub only decodes
claims — fine for a demo, not for trusting strangers. Same for the
backend token secret and HTTPS (put uvicorn behind a TLS reverse proxy).

## Tests

```bash
python -m unittest discover -s tests -v
```

Covers: unique-solution generation for every size 5–12, region
connectivity, daily determinism, conflict detection, daily rating
reset, leagues/scoring, password hashing, local account persistence,
backend register/login/results/leaderboard/reset, SSO placeholder.

## Packaging (PyInstaller)

PyInstaller does **not** cross-compile — build on each target OS
(or a CI matrix: `windows-latest`, `ubuntu-latest`, `macos-latest`):

```bash
scripts/build.sh     # Linux / macOS  -> dist/Queens
scripts\build.bat    # Windows        -> dist\Queens.exe
```

Both run `PyInstaller --onefile --windowed --name Queens main.py`.
macOS note: unsigned binaries trigger Gatekeeper; for distribution you
need code signing + notarization with an Apple Developer ID.

## Architecture

```
main.py                  entry point
queens/
  core.py                generator (unique solution, connected regions),
                         solver, daily seed, placement checker
  rating.py              scoring, daily buckets, league tiers
  accounts.py            local profile, PBKDF2 passwords, token storage
  sso.py                 OAuth2/OIDC + PKCE desktop flow (Google/Microsoft)
  sync.py                REST client, offline result queue
  app.py                 tkinter GUI
server/
  logic.py               SQLite store, tokens, daily rating/league (testable)
  main.py                FastAPI app
tests/test_queens.py     headless test suite
scripts/build.sh|.bat    PyInstaller builds
```

### How uniqueness is guaranteed

Place a random legal crown set → grow one connected region around each
crown → repair loop: while the solver finds a second solution, move one
of its cells into a neighbouring region that solution also uses (it
becomes illegal; the intended solution stays legal; region connectivity
is checked before every move). The loop exits only when the solver
proves exactly one solution exists.

## Honest limitations

- SSO needs your registered client IDs (above) and JWKS verification
  before production; until then buttons say so in the UI.
- Backend is a stub: SQLite, HMAC tokens with an env secret, no rate
  limiting / email verification / password reset. Fine for demo and
  friends-and-family league; harden before public launch.
- Anti-cheat: points are computed client-side and trusted by the stub.
  A real league should recompute/validate results server-side.
- tkinter look is plain by design ("showable, not glossy"); the crown
  glyph ♛ depends on system fonts (fine on Win/Mac, most Linux).
- Daily reset uses local date on the client and server date on the
  backend; pick one timezone policy for a global league.

## Mobile client (Flutter, Android + iOS)

`mobile/` contains a Flutter client with the same core logic ported to
Dart (unique-solution generator, daily puzzle, rating/league with daily
reset), board UI (tap = ✕, double-tap/long-press = ♛), account login,
SSO placeholder config and sync to the same backend with an offline
queue. See `mobile/README.md` for scaffolding (`flutter create`) and
run instructions.

## GitHub Actions / binary releases

Workflows (in `.github/workflows/`, upload manually if the GitHub App cannot write workflow files):
- `ci.yml` — Python tests on Windows/Linux/macOS + Flutter analyze/test on push/PR.
- `release.yml` — on tag `v*`: PyInstaller onefile desktop binaries (Queens-windows.exe / Queens-linux / Queens-macos, no Python needed), Flutter Android APK+AAB, iOS unsigned Runner.app zip; all attached to the GitHub Release. Also runnable via workflow_dispatch (artifacts only).

Cut a release: `git tag v0.1.0 && git push origin v0.1.0`
Android release is debug-signed until a keystore + signing config are added; iOS build is unsigned (sign for TestFlight/App Store).


## Lighting themes

Two themes from the design spec: **Cold LED** (v5, dark slate, cool highlights) before local noon and **Golden hour** (v2, charcoal, amber highlights) from 12:00. Switching is automatic (checked every second / on redraw, so crossing noon swaps live); the ☀ button cycles Auto → Cold → Golden → Auto.

<!-- bump: 2026-12-19 -->
