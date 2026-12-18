/// Queens clone — Flutter client for Android and iOS.
/// Tap = X mark, double-tap / long-press = crown.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'core.dart';
import 'rating.dart';
import 'sync.dart';
import 'themes.dart';

void main() => runApp(const QueensApp());

class QueensApp extends StatelessWidget {
  const QueensApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Queens',
    theme: ThemeData(brightness: Brightness.dark, colorSchemeSeed: Colors.amber),
    home: const GamePage(),
  );
}

enum CellState { empty, x, crown, given }

class GamePage extends StatefulWidget {
  const GamePage({super.key});
  @override
  State<GamePage> createState() => _GamePageState();
}

class _GamePageState extends State<GamePage> {
  Puzzle _puzzle = dailyPuzzle();
  bool _isDaily = true;
  int _size = 8;
  late List<CellState> _cells;
  int _hints = 0;
  int _mistakes = 0;
  bool _won = false;
  int _elapsed = 0;
  Timer? _timer;
  final DailyRating _rating = DailyRating();
  final SyncClient _sync = SyncClient();
  String _status = '';
  final List<List<CellState>> _history = []; // Undo snapshots
  LightingTheme? _themeOverride; // null = auto (noon switch)
  LightingTheme _theme = themeForTime();

  @override
  void initState() {
    super.initState();
    _resetCells();
    _loadLocal();
    _startTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _loadLocal() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('rating_by_day');
    if (raw != null) {
      _rating.byDay.addAll(
        (jsonDecode(raw) as Map).map((k, v) => MapEntry(k as String, v as int)),
      );
    }
    await _sync.loadToken();
    if (mounted) setState(() {});
  }

  Future<void> _saveLocal() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('rating_by_day', jsonEncode(_rating.byDay));
  }

  void _resetCells() {
    _cells = List.filled(_puzzle.size * _puzzle.size, CellState.empty);
    // Given queens are locked: not in undo history, taps ignore them.
    for (final i in _puzzle.given) {
      _cells[i] = CellState.given;
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      // Noon crossing swaps the lighting theme in auto mode.
      if (_themeOverride == null && themeForTime() != _theme) {
        setState(() => _theme = themeForTime());
      }
      if (!_won) setState(() => _elapsed++);
    });
  }

  void _newGame({required bool daily, int? size, bool random = false}) {
    setState(() {
      _isDaily = daily;
      if (daily) {
        _size = size ?? _size;
        _puzzle = dailyPuzzle(size: _size);
      } else {
        // Weighted size 8..12 (30/25/20/15/10%) in Random mode;
        // weighted given-queen roll (91% none) on every free game.
        final rng = SharedRng(Random().nextInt(1 << 30));
        _size = random ? randomSize(rng) : (size ?? _size);
        _puzzle = withPrefill(
          generate(size: _size, seed: Random().nextInt(1 << 30)),
          rng,
        );
      }
      _resetCells();
      _history.clear();
      _hints = 0;
      _mistakes = 0;
      _won = false;
      _elapsed = 0;
      _status = daily
          ? 'Daily puzzle'
          : '$_size×$_size free play'
                '${_puzzle.given.isEmpty ? '' : ' · ${_puzzle.given.length} given queen(s)'}';
    });
    _startTimer();
  }

  Set<int> get _crowns => {
    for (var i = 0; i < _cells.length; i++)
      if (_cells[i] == CellState.crown || _cells[i] == CellState.given) i,
  };

  void _snapshot() {
    _history.add(List.of(_cells));
    if (_history.length > 200) _history.removeAt(0);
  }

  void _undo() {
    if (_won || _history.isEmpty) return;
    setState(() {
      _cells = _history.removeLast();
      _status = 'Undone';
    });
  }

  void _tap(int i) {
    if (_won || _cells[i] == CellState.given) return;
    _snapshot();
    setState(() {
      _cells[i] = switch (_cells[i]) {
        CellState.empty => CellState.x,
        CellState.x => CellState.empty,
        CellState.crown => CellState.empty,
        CellState.given => CellState.given,
      };
    });
  }

  void _crown(int i) {
    if (_won || _cells[i] == CellState.given) return;
    _snapshot();
    setState(() {
      _cells[i] = _cells[i] == CellState.crown
          ? CellState.empty
          : CellState.crown;
    });
    _checkWin();
  }

  void _checkWin() {
    final check = checkPlacement(_puzzle, _crowns);
    if (!check.complete) return;
    final points = scoreResult(
      size: _puzzle.size,
      seconds: _elapsed.toDouble(),
      hints: _hints,
      mistakes: _mistakes,
      daily: _isDaily,
      given: _puzzle.given.length,
    );
    setState(() {
      _won = true;
      _rating.add(points);
      _status = 'Solved! +$points pts · league ${_rating.league()}';
    });
    _saveLocal();
    _sync
        .submitResult(
          size: _puzzle.size,
          seconds: _elapsed.toDouble(),
          points: points,
          daily: _isDaily,
        )
        .then((out) {
          if (mounted && out['queued_offline'] == true) {
            setState(() => _status = '$_status (queued offline)');
          }
        });
  }

  void _hint() {
    if (_won) return;
    final n = _puzzle.size;
    // Remove a wrong crown first, else reveal one correct crown.
    for (final i in _crowns) {
      if (!_puzzle.isSolutionCell(i ~/ n, i % n)) {
        _snapshot();
        setState(() {
          _cells[i] = CellState.x;
          _hints++;
          _status = 'Hint: that crown was wrong';
        });
        return;
      }
    }
    for (var r = 0; r < n; r++) {
      final i = r * n + _puzzle.solution[r];
      if (_cells[i] != CellState.crown && _cells[i] != CellState.given) {
        _snapshot();
        setState(() {
          _cells[i] = CellState.crown;
          _hints++;
          _status = 'Hint: crown placed';
        });
        _checkWin();
        return;
      }
    }
  }

  void _check() {
    final n = _puzzle.size;
    var wrong = 0;
    for (final i in _crowns) {
      if (!_puzzle.isSolutionCell(i ~/ n, i % n)) wrong++;
    }
    setState(() {
      if (wrong > 0) _mistakes++;
      _status = wrong == 0
          ? 'All crowns correct so far'
          : '$wrong crown(s) in the wrong place';
    });
  }

  void _cycleTheme() {
    // Auto -> Cold -> Golden -> Auto ...
    setState(() {
      _themeOverride = switch (_themeOverride) {
        null => coldTheme,
        coldTheme => goldenTheme,
        _ => null,
      };
      _theme = _themeOverride ?? themeForTime();
    });
  }

  Future<void> _showLeaderboard() async {
    String text;
    try {
      await _sync.flushQueue();
      final entries = await _sync.leaderboard();
      text = entries.isEmpty
          ? 'No results today yet.'
          : entries
                .map(
                  (e) =>
                      '${e['username']}: ${e['points']} pts (${e['league']})',
                )
                .join('\n');
    } on SyncException catch (e) {
      text = 'Backend unavailable.\n$e';
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Today\'s league'),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _showLogin() async {
    final user = TextEditingController();
    final pass = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Account (multi-device)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: user,
              decoration: const InputDecoration(labelText: 'Username'),
            ),
            TextField(
              controller: pass,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password'),
            ),
            if (!AppConfig.ssoConfigured)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text(
                  'SSO: set QUEENS_GOOGLE_CLIENT_ID / QUEENS_MICROSOFT_CLIENT_ID '
                  '(see README) to enable Google/Microsoft sign-in.',
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Login / Register'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      try {
        await _sync.login(user.text.trim(), pass.text);
      } on SyncException {
        await _sync.register(user.text.trim(), pass.text);
      }
      await _sync.flushQueue();
      final me = await _sync.me();
      if (mounted) {
        setState(
          () => _status =
              'Logged in · today ${me['points']} pts · ${me['league']}',
        );
      }
    } on SyncException catch (e) {
      if (mounted) setState(() => _status = 'Login failed: $e');
    }
  }


  Border _cellBorder(int r, int c, int n, {required bool alert}) {
    if (alert) {
      return Border.all(color: Colors.red, width: 2.5);
    }
    final reg = _puzzle.regions[r][c];
    double w(int nr, int nc) =>
        (nr < 0 || nr >= n || nc < 0 || nc >= n ||
                _puzzle.regions[nr][nc] != reg)
            ? 1.6
            : 0.8;
    final hi = _theme.highlight; // key light, NE bevel
    final hi2 = Color.lerp(_theme.highlight, Colors.white, 0.3)!;
    final sh = _theme.shadow; // SW shadow
    final sh2 = Color.lerp(_theme.shadow, Colors.white, 0.25)!;
    return Border(
      top: BorderSide(color: hi, width: w(r - 1, c)),
      right: BorderSide(color: hi2, width: w(r, c + 1)),
      bottom: BorderSide(color: sh, width: w(r + 1, c)),
      left: BorderSide(color: sh2, width: w(r, c - 1)),
    );
  }

  String get _clock =>
      '${(_elapsed ~/ 60).toString().padLeft(2, '0')}:${(_elapsed % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final n = _puzzle.size;
    final conflicts = checkPlacement(_puzzle, _crowns).conflicts;
    final dead = deadUnits(_puzzle, _crowns, {
      for (var i = 0; i < _cells.length; i++)
        if (_cells[i] == CellState.x) i,
    });
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): _undo,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: _theme.base,
          appBar: AppBar(
        backgroundColor: _theme.surround,
        foregroundColor: Colors.white,
        title: const Text('Queens ♛'),
        actions: [
          TextButton(
            onPressed: _cycleTheme,
            child: Text(
              '☀ ${_theme.name} (${_themeOverride == null ? 'Auto' : 'Manual'})',
              style: const TextStyle(color: Colors.white),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.leaderboard),
            tooltip: 'League',
            onPressed: _showLeaderboard,
          ),
          IconButton(
            icon: Icon(_sync.loggedIn ? Icons.person : Icons.person_outline),
            tooltip: 'Account',
            onPressed: _showLogin,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('⏱ $_clock', style: const TextStyle(color: Colors.white)),
                  Text(
                    'Today: ${_rating.todayPoints()} pts · ${_rating.league()}',
                    style: const TextStyle(color: Colors.white),
                  ),
                  DropdownButton<int>(
                    value: _size,
                    items: [
                      const DropdownMenuItem(
                        value: 0,
                        child: Text('Random 8–12'),
                      ),
                      for (var s = minSize; s <= maxSize; s++)
                        DropdownMenuItem(value: s, child: Text('$s×$s')),
                    ],
                    onChanged: (s) => s == null
                        ? null
                        : s == 0
                        ? _newGame(daily: false, random: true)
                        : _newGame(daily: _isDaily, size: s),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: GridView.builder(
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: n,
                      ),
                      itemCount: n * n,
                      itemBuilder: (_, i) {
                        final r = i ~/ n, c = i % n;
                        final state = _cells[i];
                        return GestureDetector(
                          onTap: () => _tap(i),
                          onDoubleTap: () => _crown(i),
                          onLongPress: () => _crown(i),
                          child: Container(
                            // Glass tile on the dark board: rounded,
                            // small gap, soft top highlight band
                            // fading down (no harsh diagonal split).
                            margin: const EdgeInsets.all(1.5),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(9),
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                stops: const [0.0, 0.45, 1.0],
                                colors: [
                                  Color.lerp(
                                    _theme.zones[_puzzle.regions[r][c] %
                                        _theme.zones.length],
                                    _theme.highlight,
                                    0.38,
                                  )!,
                                  _theme.zones[_puzzle.regions[r][c] %
                                      _theme.zones.length],
                                  Color.lerp(
                                    _theme.zones[_puzzle.regions[r][c] %
                                        _theme.zones.length],
                                    _theme.shadow,
                                    0.22,
                                  )!,
                                ],
                              ),
                              border: _cellBorder(r, c, n,
                                  alert: conflicts.contains(i) ||
                                      dead.cells.contains(i)),
                            ),
                            child: Center(
                              child: Container(
                                // Given queens: locked, ringed.
                                decoration: state == CellState.given
                                    ? BoxDecoration(
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: Color.lerp(
                                            _theme.highlight,
                                            Colors.white,
                                            0.4,
                                          )!,
                                          width: 2,
                                        ),
                                      )
                                    : null,
                                padding: const EdgeInsets.all(2),
                                child: Text(
                                switch (state) {
                                  CellState.crown => '♛',
                                  CellState.given => '♛',
                                  CellState.x => '✕',
                                  CellState.empty => '',
                                },
                                style: TextStyle(
                                  fontSize: state == CellState.x ? 260 / n : 340 / n,
                                  fontWeight: FontWeight.bold,
                                  color:
                                      conflicts.contains(i) ||
                                          (state == CellState.x &&
                                              dead.cells.contains(i))
                                      ? Colors.redAccent
                                      : state == CellState.crown ||
                                            state == CellState.given
                                      ? _theme.crown
                                      : const Color(0xFF20242A),
                                  shadows: [
                                    Shadow(
                                      color: _theme.shadow,
                                      offset: const Offset(1, 2),
                                      blurRadius: 2,
                                    ),
                                  ],
                                ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            if (!dead.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'Dead end: no crown can go in '
                  '${[
                    for (final r in dead.rows.toList()..sort()) 'row ${r + 1}',
                    for (final c in dead.cols.toList()..sort())
                      'column ${c + 1}',
                    if (dead.regions.isNotEmpty)
                      '${dead.regions.length} colour region(s)',
                  ].join(', ')} — Undo or clear some ✕',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.red,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            if (_status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(_status, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton(
                    onPressed: () => _newGame(daily: true),
                    child: const Text('Daily'),
                  ),
                  OutlinedButton(
                    onPressed: () => _newGame(daily: false),
                    child: const Text('New game'),
                  ),
                  OutlinedButton(onPressed: _hint, child: const Text('Hint')),
                  OutlinedButton(onPressed: _check, child: const Text('Check')),
                  OutlinedButton(
                    onPressed: _history.isEmpty || _won ? null : _undo,
                    child: const Text('Undo'),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text(
                'Tap = ✕ · double-tap / long-press = ♛ · Ctrl+Z = undo',
                style: TextStyle(color: Colors.black54),
              ),
            ),
          ],
        ),
      ),
        ),
      ),
    );
  }
}
