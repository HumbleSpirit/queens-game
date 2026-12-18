# Queens — Flutter client (Android + iOS)

Mobile client for the Queens clone, ported from the Python desktop app
(`../queens/`). Same rules: one crown ♛ per row, column and colour
region, crowns never touch (not even diagonally).

## What's inside

- `lib/core.dart` — generator with provably unique solution + solver,
  daily puzzle deterministic by date, placement/conflict checking.
  Pure Dart, no Flutter imports.
- `lib/rating.dart` — scoring, daily rating (resets every day by
  construction: points are bucketed by date), leagues Wood→Diamond.
- `lib/sync.dart` — client for the FastAPI backend (`../server/`):
  register/login, SSO token exchange (`/auth/sso`), `POST /results`,
  `GET /me`, `GET /leaderboard`, offline queue in SharedPreferences.
- `lib/config.dart` — `--dart-define` config: `QUEENS_BACKEND`,
  `QUEENS_GOOGLE_CLIENT_ID`, `QUEENS_MICROSOFT_CLIENT_ID`.
- `lib/main.dart` — UI: board, tap = ✕, double-tap / long-press = ♛,
  conflicts in red, timer, Hint, Check, win + score, today's league,
  account login, leaderboard dialog.
- `test/core_test.dart` — uniqueness for sizes 5–10, daily determinism,
  conflicts, daily reset, scoring.

## First run (scaffolding)

This folder ships `lib/`, `test/`, `pubspec.yaml` and minimal
Android/iOS files. Generate the full platform scaffolding once with
your Flutter SDK (it will not overwrite `lib/`):

```bash
cd mobile
flutter create --platforms=android,ios --project-name queens_game .
flutter pub get
```

Then re-apply the two dev tweaks if `flutter create` overwrote them:
`android:usesCleartextTraffic="true"` + INTERNET permission in
`android/app/src/main/AndroidManifest.xml`, and `NSAllowsLocalNetworking`
in `ios/Runner/Info.plist` (both only needed for an http dev backend).

## Run

```bash
# backend (from repo root)
pip install -r server/requirements.txt
uvicorn server.main:app --host 0.0.0.0 --port 8000

# app: Android emulator reaches the host backend at 10.0.2.2 (default)
flutter run
# physical device / iOS simulator: point at your machine
flutter run --dart-define=QUEENS_BACKEND=http://192.168.1.10:8000
flutter test
flutter build apk        # Android
flutter build ios        # iOS (needs macOS + Xcode)
```

## SSO

Placeholder config only: register your own Google/Microsoft OAuth
clients, pass the client IDs via `--dart-define`, then wire a real OIDC
flow (e.g. `flutter_appauth`) to get an `id_token` and call
`SyncClient.loginSso(provider, idToken)`. The backend stub does not
verify the token signature yet — verify against provider JWKS before
production.

## Honest limitations

- Daily board is identical on all mobile devices, but Dart's `Random`
  differs from Python's, so it is not the same board as desktop daily.
- Backend is a stub (SQLite, client-trusted points); see `../README.md`.
- Pure-Dart logic (`core.dart`, `rating.dart`, `config.dart`) was
  analyzed and tested with Dart SDK 3.14.4 (18 unique puzzles across
  sizes 5-10, daily determinism, conflicts, daily reset, scoring).
  No Flutter SDK was available, so `flutter analyze` / `flutter test`
  and device builds still need a first run on a machine with Flutter.
