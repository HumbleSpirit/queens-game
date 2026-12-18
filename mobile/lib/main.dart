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

void main() => runApp(const QueensApp());

class QueensApp extends StatelessWidget {
  const QueensApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Queens',
    theme: ThemeData(colorSchemeSeed: Colors.deepPurple),
    home: const GamePage(),
  );
}

const _palette = [
  Color(0xFFF6C6D9),
  Color(0xFFBFE3C0),
  Color(0xFFFDE9A8),
  Color(0xFFBCD7F5),
  Color(0xFFE3C8F5),
  Color(0xFFF9D2B0),
  Color(0xFFB8ECEC),
  Color(0xFFF5B8B8),
  Color(0xFFD9E8B0),
  Color(0xFFC9C9F0),
];

enum CellState { empty, x, crown }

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

  void _resetCells() =>
      _cells = List.filled(_puzzle.size * _puzzle.size, CellState.empty);

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_won && mounted) setState(() => _elapsed++);
    });
  }

  void _newGame({required bool daily, int? size}) {
    setState(() {
      _size = size ?? _size;
      _isDaily = daily;
      _puzzle = daily
          ? dailyPuzzle(size: _size)
          : generate(size: _size, seed: Random().nextInt(1 << 30));
      _resetCells();
      _history.clear();
      _hints = 0;
      _mistakes = 0;
      _won = false;
      _elapsed = 0;
      _status = daily ? 'Daily puzzle' : 'Free play';
    });
    _startTimer();
  }

  Set<int> get _crowns => {
    for (var i = 0; i < _cells.length; i++)
      if (_cells[i] == CellState.crown) i,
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
    if (_won) return;
    _snapshot();
    setState(() {
      _cells[i] = switch (_cells[i]) {
        CellState.empty => CellState.x,
        CellState.x => CellState.empty,
        CellState.crown => CellState.empty,
      };
    });
  }

  void _crown(int i) {
    if (_won) return;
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
      if (_cells[i] != CellState.crown) {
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
            ? 3.0
            : 1.5;
    const hi = Color(0xE6FAFAFA); // matte white, NE highlight
    const hi2 = Color(0xE6F2F2F2);
    const sh = Color(0xCCB5B5B5); // matte grey, SW shadow
    const sh2 = Color(0xCCC4C4C4);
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
          appBar: AppBar(
        title: const Text('Queens ♛'),
        actions: [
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
                  Text('⏱ $_clock'),
                  Text(
                    'Today: ${_rating.todayPoints()} pts · ${_rating.league()}',
                  ),
                  DropdownButton<int>(
                    value: _size,
                    items: [
                      for (var s = minSize; s <= maxSize; s++)
                        DropdownMenuItem(value: s, child: Text('$s×$s')),
                    ],
                    onChanged: (s) =>
                        s == null ? null : _newGame(daily: _isDaily, size: s),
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
                            decoration: BoxDecoration(
                              color:
                                  _palette[_puzzle.regions[r][c] %
                                      _palette.length],
                              // Bevel lit from the north-east: matte
                              // white highlight top/right, matte grey
                              // shadow bottom/left. No bright region
                              // borders; wider bevel at region edges.
                              border: _cellBorder(r, c, n,
                                  alert: conflicts.contains(i) ||
                                      dead.cells.contains(i)),
                            ),
                            child: Center(
                              child: Text(
                                switch (state) {
                                  CellState.crown => '♛',
                                  CellState.x => '✕',
                                  CellState.empty => '',
                                },
                                style: TextStyle(
                                  fontSize: 300 / n,
                                  color:
                                      conflicts.contains(i) ||
                                          (state == CellState.x &&
                                              dead.cells.contains(i))
                                      ? Colors.red
                                      : Colors.black87,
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
                child: Text(_status, textAlign: TextAlign.center),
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
