/// Multi-device sync client for the FastAPI backend (server/main.py),
/// ported from queens/sync.py. Offline results are queued in
/// SharedPreferences and flushed on the next successful sync.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'rating.dart';

class SyncException implements Exception {
  final String message;
  SyncException(this.message);
  @override
  String toString() => message;
}

class SyncClient {
  final String base;
  String? _token;

  SyncClient({String baseUrl = AppConfig.backendUrl})
    : base = baseUrl.replaceAll(RegExp(r'/$'), '');

  bool get loggedIn => _token != null;

  Future<void> loadToken() async {
    final prefs = await SharedPreferences.getInstance();
    _token = prefs.getString('backend_token');
  }

  Future<void> _saveToken(String token) async {
    _token = token;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('backend_token', token);
  }

  Future<Map<String, dynamic>> _call(
    String method,
    String path, {
    Map<String, dynamic>? payload,
    bool auth = true,
  }) async {
    final uri = Uri.parse('$base$path');
    final headers = {
      'Content-Type': 'application/json',
      if (auth && _token != null) 'Authorization': 'Bearer $_token',
    };
    http.Response resp;
    try {
      resp = method == 'GET'
          ? await http
                .get(uri, headers: headers)
                .timeout(const Duration(seconds: 10))
          : await http
                .post(uri, headers: headers, body: jsonEncode(payload ?? {}))
                .timeout(const Duration(seconds: 10));
    } catch (e) {
      throw SyncException('backend unreachable at $base: $e');
    }
    if (resp.statusCode >= 400) {
      throw SyncException(
        '$method $path -> HTTP ${resp.statusCode}: ${resp.body}',
      );
    }
    return resp.body.isEmpty
        ? {}
        : jsonDecode(resp.body) as Map<String, dynamic>;
  }

  Future<void> register(String username, String password) async {
    final out = await _call(
      'POST',
      '/auth/register',
      payload: {'username': username, 'password': password},
      auth: false,
    );
    await _saveToken(out['token'] as String);
  }

  Future<void> login(String username, String password) async {
    final out = await _call(
      'POST',
      '/auth/login',
      payload: {'username': username, 'password': password},
      auth: false,
    );
    await _saveToken(out['token'] as String);
  }

  /// Exchange a provider id_token for a backend token. The backend stub
  /// accepts it unverified (placeholder); production must verify the
  /// signature against the provider JWKS there.
  Future<void> loginSso(String provider, String idToken) async {
    final out = await _call(
      'POST',
      '/auth/sso',
      payload: {'provider': provider, 'id_token': idToken},
      auth: false,
    );
    await _saveToken(out['token'] as String);
  }

  Future<List<Map<String, dynamic>>> _queue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('pending_results');
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveQueue(List<Map<String, dynamic>> queue) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pending_results', jsonEncode(queue));
  }

  /// Push one result; queue it offline if the backend is down.
  Future<Map<String, dynamic>> submitResult({
    required int size,
    required double seconds,
    required int points,
    bool daily = false,
  }) async {
    final payload = {
      'size': size,
      'seconds': double.parse(seconds.toStringAsFixed(1)),
      'points': points,
      'daily': daily,
      'day': dayKey(DateTime.now()),
    };
    try {
      return await _call('POST', '/results', payload: payload);
    } on SyncException {
      final queue = await _queue();
      queue.add(payload);
      await _saveQueue(queue);
      return {'queued_offline': true, 'pending': queue.length};
    }
  }

  Future<int> flushQueue() async {
    final queue = await _queue();
    var sent = 0;
    while (queue.isNotEmpty) {
      await _call('POST', '/results', payload: queue.first);
      queue.removeAt(0);
      sent++;
      await _saveQueue(queue);
    }
    return sent;
  }

  Future<Map<String, dynamic>> me() => _call('GET', '/me');

  Future<List<dynamic>> leaderboard({DateTime? day}) async {
    final query = day == null ? '' : '?day=${dayKey(day)}';
    final out = await _call('GET', '/leaderboard$query', auth: false);
    return out['entries'] as List<dynamic>;
  }
}
