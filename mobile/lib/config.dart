/// App configuration. Override at build time:
///   flutter run --dart-define=QUEENS_BACKEND=https://api.example.com \
///               --dart-define=QUEENS_GOOGLE_CLIENT_ID=... \
///               --dart-define=QUEENS_MICROSOFT_CLIENT_ID=...
class AppConfig {
  /// FastAPI backend (server/main.py). 10.0.2.2 = host from Android emulator.
  static const String backendUrl = String.fromEnvironment(
    'QUEENS_BACKEND',
    defaultValue: 'http://10.0.2.2:8000',
  );

  /// SSO placeholder config: register your own OAuth clients, then wire a
  /// real OIDC flow (e.g. flutter_appauth) to obtain an id_token and POST
  /// it to /auth/sso via SyncClient.loginSso. Empty = SSO buttons disabled.
  static const String googleClientId = String.fromEnvironment(
    'QUEENS_GOOGLE_CLIENT_ID',
  );
  static const String microsoftClientId = String.fromEnvironment(
    'QUEENS_MICROSOFT_CLIENT_ID',
  );

  static bool get ssoConfigured =>
      googleClientId.isNotEmpty || microsoftClientId.isNotEmpty;
}
