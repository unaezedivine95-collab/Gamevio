import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ads/smartlink_ad.dart';
import '../ads/support_ads.dart';
import '../net/lan.dart';
import '../widgets/mode_select.dart';
// Adjust the path/name to wherever GameWallet lives in your project.
import 'adventure_run_game.dart' show GameWallet;
import 'game_shop.dart';

const int _reviveCost = 100;
const int _maxRevives = 2;
const int _winCoins = 10; // + level number
const String _levelPrefKey = 'ttt_level';

/// X and O. Play vs the computer in LEVELS, or 2 players over Wi-Fi / hotspot.
///
/// Solo levels (you are X and go first). The board GROWS and the computer
/// gets smarter every level:
///   Lv 1-2   3x3, 3 in a row      Lv 3-4   4x4, 4 in a row
///   Lv 5-7   5x5, 4 in a row      Lv 8-10  6x6, 5 in a row
///   Lv 11+   7x7, 5 in a row
/// Every level has its own background. Revive costs 100 coins.
///
/// Shop (solo only, Naira or Dollars via Paystack):
///  - Super Move  (N7,500  / $5):   place TWO marks in one turn. 5 uses
///  - Eraser      (N1,500  / $1):   wipe one computer mark. 5 uses
///  - Undo        (N1,500  / $1):   take back your move + the reply. 5 uses
///  - Super Win   (N15,000 / $10):  instantly win the current game. 2 uses
///  - Head Start  (N7,500  / $5):   start with a free X in the centre, forever
///  - Coin Doubler(N7,500  / $5):   2x coins in all games, forever
class TicTacToeGame extends StatelessWidget {
  const TicTacToeGame({super.key});

  @override
  Widget build(BuildContext context) => ModeSelect(
        title: 'X and O',
        emoji: '⭕',
        maxPeers: 1,
        builder: (c, s) => s == null ? const _SoloPlay() : _MultiPlay(session: s),
      );
}

const List<ShopItem> _shopItems = [
  ShopItem(
    key: 'ttt_double',
    emoji: '⚡',
    name: 'Super Move',
    desc: 'Place TWO marks in one turn. 5 uses.',
    price: kTier2,
    color: Color(0xFFFFA000),
  ),
  ShopItem(
    key: 'ttt_eraser',
    emoji: '🧽',
    name: 'Eraser',
    desc: "Wipe one of the computer's marks off the board. 5 uses.",
    price: kTier1,
    color: Color(0xFF26A69A),
  ),
  ShopItem(
    key: 'ttt_undo',
    emoji: '↩️',
    name: 'Undo',
    desc: "Take back your last move and the computer's reply. 5 uses.",
    price: kTier1,
    color: Color(0xFF1E88E5),
  ),
  ShopItem(
    key: 'super_win',
    emoji: '🏆',
    name: 'Super Win',
    desc: 'Instantly win the current game and move up a level. 2 uses.',
    price: kTier3,
    color: Color(0xFFE53935),
  ),
  ShopItem(
    key: 'ttt_head_start',
    emoji: '🏁',
    name: 'Head Start',
    desc: 'Start every game with a free X in the centre - forever.',
    price: kTier2,
    color: Color(0xFF43A047),
    permanent: true,
  ),
  ShopItem(
    key: 'coin_x2',
    emoji: '🪙',
    name: 'Coin Doubler',
    desc: 'Earn double coins in every game - forever.',
    price: kTier2,
    color: Color(0xFFFFA000),
    permanent: true,
  ),
];

class _Theme {
  const _Theme(this.name, this.top, this.bottom);
  final String name;
  final Color top, bottom;
}

const List<_Theme> _themes = [
  _Theme('Classroom', Color(0xFF283593), Color(0xFF1A237E)),
  _Theme('Meadow', Color(0xFF2E7D32), Color(0xFF00695C)),
  _Theme('Sunset', Color(0xFFBF360C), Color(0xFF4A148C)),
  _Theme('Ocean', Color(0xFF006064), Color(0xFF01579B)),
  _Theme('Candy', Color(0xFFAD1457), Color(0xFF6A1B9A)),
  _Theme('Midnight', Color(0xFF0D1B3D), Color(0xFF000000)),
  _Theme('Volcano', Color(0xFF3E2723), Color(0xFFB71C1C)),
  _Theme('Galaxy', Color(0xFF000000), Color(0xFF311B92)),
];

// ── shared board maths ──────────────────────────────────────────────────

const List<int> _pw = [0, 1, 8, 64, 512, 4096, 32768];

/// Every winning line (a "window" of [k] cells) on an [n] x [n] board.
List<List<int>> _makeWindows(int n, int k) {
  final w = <List<int>>[];
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      if (c + k <= n) w.add([for (var i = 0; i < k; i++) r * n + c + i]);
      if (r + k <= n) w.add([for (var i = 0; i < k; i++) (r + i) * n + c]);
      if (r + k <= n && c + k <= n) {
        w.add([for (var i = 0; i < k; i++) (r + i) * n + c + i]);
      }
      if (r + k <= n && c - k + 1 >= 0) {
        w.add([for (var i = 0; i < k; i++) (r + i) * n + c - i]);
      }
    }
  }
  return w;
}

List<int>? _findWinIn(List<String> b, List<List<int>> wins) {
  for (final w in wins) {
    final a = b[w[0]];
    if (a.isEmpty) continue;
    var ok = true;
    for (var j = 1; j < w.length; j++) {
      if (b[w[j]] != a) {
        ok = false;
        break;
      }
    }
    if (ok) return w;
  }
  return null;
}

// ── shared widgets ──────────────────────────────────────────────────────

class _Board extends StatelessWidget {
  const _Board({
    required this.cells,
    required this.n,
    required this.line,
    required this.onTap,
  });
  final List<String> cells;
  final int n;
  final List<int>? line;
  final void Function(int) onTap;

  @override
  Widget build(BuildContext context) {
    final w = min(MediaQuery.of(context).size.width - 32, 360.0);
    final gap = n > 5 ? 4.0 : 6.0;
    return SizedBox(
      width: w,
      height: w,
      child: GridView.builder(
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: n,
          crossAxisSpacing: gap,
          mainAxisSpacing: gap,
        ),
        itemCount: n * n,
        itemBuilder: (context, i) {
          final isWin = line?.contains(i) ?? false;
          final v = i < cells.length ? cells[i] : '';
          return GestureDetector(
            onTap: () => onTap(i),
            child: Container(
              decoration: BoxDecoration(
                color: isWin
                    ? Colors.greenAccent
                    : Colors.white.withValues(alpha: .88),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Center(
                child: Text(
                  v,
                  style: TextStyle(
                    fontSize: w / n * .62,
                    fontWeight: FontWeight.bold,
                    color: v == 'X' ? Colors.blue.shade700 : Colors.red.shade600,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

Widget _btn(String label, VoidCallback? onTap) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: SizedBox(
        width: double.infinity,
        child: ElevatedButton(onPressed: onTap, child: Text(label)),
      ),
    );

Widget _toolBtn(String emoji, String label, Color color,
    {required bool enabled, required bool on, required VoidCallback onTap}) {
  return GestureDetector(
    onTap: enabled ? onTap : null,
    child: Opacity(
      opacity: (enabled || on) ? 1 : 0.45,
      child: Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [
            color.withValues(alpha: 0.95),
            color.withValues(alpha: 0.5),
          ]),
          border: Border.all(color: Colors.white, width: on ? 3.5 : 1.5),
          boxShadow: [
            BoxShadow(
                color: color.withValues(alpha: 0.6), blurRadius: on ? 14 : 5)
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 21)),
            Text(label,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w800)),
          ],
        ),
      ),
    ),
  );
}

const TextStyle _white =
    TextStyle(color: Colors.white, fontWeight: FontWeight.bold);

Widget _coinsAction() => ValueListenableBuilder<int>(
      valueListenable: GameWallet.coins,
      builder: (_, v, _) => Padding(
        padding: const EdgeInsets.only(right: 14),
        child: Center(
          child: Text('🪙 $v',
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        ),
      ),
    );

// ═════════════════════════════ SOLO (vs computer) ═════════════════════════

class _SoloPlay extends StatefulWidget {
  const _SoloPlay();

  @override
  State<_SoloPlay> createState() => _SoloPlayState();
}

class _SoloPlayState extends State<_SoloPlay> {
  final Random _rnd = Random();
  Timer? _aiTimer;

  int _level = 1;
  List<String> _board = [];
  List<List<int>> _wins = [];
  bool _playerTurn = true;
  String? _winner; // 'X', 'O' or 'Draw'
  List<int>? _line;

  int _youWins = 0, _computerWins = 0, _draws = 0;
  int _lastO = -1;
  int _revivesUsed = 0;
  int _wonCoins = 0;

  // items
  int _extra = 0; // extra marks left this turn (Super Move)
  bool _eraser = false;
  bool _superWon = false;
  bool _snapTaken = false;
  final List<List<String>> _history = [];

  // ── level config ──
  int get _n => _level <= 2 ? 3 : (_level <= 4 ? 4 : (_level <= 7 ? 5 : (_level <= 10 ? 6 : 7)));
  int get _k => _n == 3 ? 3 : (_n <= 5 ? 4 : 5);
  double get _mistake => max(0.0, 0.5 - 0.06 * (_level - 1));
  int get _depth {
    switch (_n) {
      case 3:
        return 9; // full search
      case 4:
        return _level == 3 ? 3 : 4;
      case 5:
        return _level == 5 ? 2 : 3;
      case 6:
        return _level == 8 ? 2 : 3;
      default:
        return 3;
    }
  }

  String get _aiLabel {
    if (_level <= 2) return 'Easy';
    if (_level <= 5) return 'Medium';
    if (_level <= 9) return 'Hard';
    return 'Expert';
  }

  int get _coinMult => GameStock.owns('coin_x2') ? 2 : 1;
  _Theme get _theme => _themes[(_level - 1) % _themes.length];

  @override
  void initState() {
    super.initState();
    _newGame();
    _loadSaved();
  }

  Future<void> _loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _level = max(1, prefs.getInt(_levelPrefKey) ?? 1);
    } catch (_) {}
    await GameStock.load();
    if (!mounted) return;
    // Re-deal with the saved level + perks, unless the player already moved.
    if (_board.where((e) => e.isNotEmpty).length <= 1) {
      setState(_newGame);
    } else {
      setState(() {});
    }
  }

  Future<void> _saveLevel(int lv) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (lv > (prefs.getInt(_levelPrefKey) ?? 1)) {
        await prefs.setInt(_levelPrefKey, lv);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _aiTimer?.cancel();
    super.dispose();
  }

  void _newGame() {
    _aiTimer?.cancel();
    _wins = _makeWindows(_n, _k);
    _board = List.filled(_n * _n, '');
    _winner = null;
    _line = null;
    _playerTurn = true;
    _lastO = -1;
    _revivesUsed = 0;
    _extra = 0;
    _eraser = false;
    _superWon = false;
    _snapTaken = false;
    _history.clear();
    if (GameStock.owns('ttt_head_start')) {
      _board[(_n ~/ 2) * _n + _n ~/ 2] = 'X';
    }
  }

  void _reset() => setState(_newGame);

  void _nextLevel() {
    _level++;
    _reset();
  }

  // ── game logic ──

  void _win() {
    _youWins++;
    _wonCoins = (_winCoins + _level) * _coinMult;
    GameWallet.coins.value += _wonCoins;
    _saveLevel(_level + 1);
  }

  void _checkResult() {
    final line = _findWinIn(_board, _wins);
    if (line != null) {
      _line = line;
      _winner = _board[line[0]];
      if (_winner == 'X') {
        _win();
      } else {
        _computerWins++;
      }
    } else if (!_board.contains('')) {
      _winner = 'Draw';
      _draws++;
    }
  }

  void _tap(int i) {
    if (!_playerTurn || _winner != null) return;
    if (_eraser) {
      if (_board[i] != 'O') return;
      GameStock.spend('ttt_eraser');
      setState(() {
        _board[i] = '';
        _eraser = false;
        if (_lastO == i) _lastO = -1;
      });
      return;
    }
    if (_board[i].isNotEmpty) return;
    if (!_snapTaken) {
      _history.add(List.of(_board));
      _snapTaken = true;
    }
    setState(() {
      _board[i] = 'X';
      _checkResult();
      if (_winner == null) {
        if (_extra > 0) {
          _extra--; // Super Move: you move again
        } else {
          _playerTurn = false;
          _snapTaken = false;
        }
      }
    });
    if (_winner == null && !_playerTurn) {
      _aiTimer = Timer(const Duration(milliseconds: 500), _computerMove);
    }
  }

  void _computerMove() {
    if (!mounted || _winner != null) return;
    final move = _pickMove();
    _lastO = move;
    setState(() {
      _board[move] = 'O';
      _checkResult();
      _playerTurn = true;
    });
  }

  // ── computer AI (depth-limited alpha-beta; mistakes on easy levels) ──

  List<int> _cands() {
    final n = _n;
    final empty = [
      for (var i = 0; i < _board.length; i++)
        if (_board[i].isEmpty) i
    ];
    if (n == 3) return empty;
    final occ = [
      for (var i = 0; i < _board.length; i++)
        if (_board[i].isNotEmpty) i
    ];
    if (occ.isEmpty) return [(n ~/ 2) * n + n ~/ 2];
    final res = <int>[];
    for (final e in empty) {
      final er = e ~/ n, ec = e % n;
      for (final o in occ) {
        if ((er - o ~/ n).abs() <= 2 && (ec - o % n).abs() <= 2) {
          res.add(e);
          break;
        }
      }
    }
    return res.isEmpty ? empty : res;
  }

  int _eval() {
    var s = 0;
    for (final w in _wins) {
      var o = 0, x = 0;
      for (final i in w) {
        final v = _board[i];
        if (v == 'O') {
          o++;
        } else if (v == 'X') {
          x++;
        }
      }
      if (o > 0 && x > 0) continue;
      if (o > 0) s += _pw[min(o, 6)];
      if (x > 0) s -= _pw[min(x, 6)];
    }
    return s;
  }

  int _ab(int depth, int alpha, int beta, bool oTurn) {
    final line = _findWinIn(_board, _wins);
    if (line != null) {
      return _board[line[0]] == 'O' ? 100000 + depth : -100000 - depth;
    }
    if (!_board.contains('')) return 0;
    if (depth == 0) return _eval();
    final cands = _cands();
    if (oTurn) {
      var best = -(1 << 30);
      for (final i in cands) {
        _board[i] = 'O';
        final sc = _ab(depth - 1, alpha, beta, false);
        _board[i] = '';
        if (sc > best) best = sc;
        if (best > alpha) alpha = best;
        if (alpha >= beta) break;
      }
      return best;
    } else {
      var best = 1 << 30;
      for (final i in cands) {
        _board[i] = 'X';
        final sc = _ab(depth - 1, alpha, beta, true);
        _board[i] = '';
        if (sc < best) best = sc;
        if (best < beta) beta = best;
        if (alpha >= beta) break;
      }
      return best;
    }
  }

  int _pickMove() {
    final cands = _cands();
    if (_rnd.nextDouble() < _mistake) {
      return cands[_rnd.nextInt(cands.length)];
    }
    for (final i in cands) {
      _board[i] = 'O';
      final w = _findWinIn(_board, _wins) != null;
      _board[i] = '';
      if (w) return i; // win now
    }
    for (final i in cands) {
      _board[i] = 'X';
      final w = _findWinIn(_board, _wins) != null;
      _board[i] = '';
      if (w) return i; // block
    }
    var best = -(1 << 30);
    final moves = <int>[];
    for (final i in cands) {
      _board[i] = 'O';
      final sc = _ab(_depth - 1, -(1 << 30), 1 << 30, false);
      _board[i] = '';
      if (sc > best) {
        best = sc;
        moves
          ..clear()
          ..add(i);
      } else if (sc == best) {
        moves.add(i);
      }
    }
    return moves[_rnd.nextInt(moves.length)];
  }

  // ── items ──

  bool get _canUseItem => _playerTurn && _winner == null;

  void _useDouble() {
    if (!_canUseItem || _extra > 0 || !GameStock.owns('ttt_double')) return;
    GameStock.spend('ttt_double');
    setState(() {
      _extra = 1;
      _eraser = false;
    });
  }

  void _toggleEraser() {
    if (!_canUseItem || !GameStock.owns('ttt_eraser')) return;
    setState(() => _eraser = !_eraser);
  }

  void _useUndo() {
    if (!_canUseItem || _history.isEmpty || !GameStock.owns('ttt_undo')) return;
    GameStock.spend('ttt_undo');
    setState(() {
      _board = _history.removeLast();
      _extra = 0;
      _eraser = false;
      _snapTaken = false;
      _lastO = -1;
    });
  }

  void _useSuperWin() {
    if (_winner != null || !GameStock.owns('super_win')) return;
    GameStock.spend('super_win');
    _aiTimer?.cancel();
    setState(() {
      _winner = 'X';
      _superWon = true;
      _line = null;
      _playerTurn = false;
      _eraser = false;
      _win();
    });
  }

  Future<void> _openShop() async {
    await showItemShop(context, title: 'X AND O SHOP', items: _shopItems);
    if (mounted) setState(() {});
  }

  // ── revive ──

  void _revive() {
    // Undo the computer's winning move so the player can block it.
    if (_lastO >= 0) _board[_lastO] = '';
    _computerWins--;
    _winner = null;
    _line = null;
    _playerTurn = true;
    _extra = 0;
    _revivesUsed++;
  }

  void _reviveWithCoins() {
    if (GameWallet.coins.value < _reviveCost || _revivesUsed >= _maxRevives) {
      return;
    }
    GameWallet.coins.value -= _reviveCost;
    setState(_revive);
  }

  // ── UI ──

  String get _status {
    if (_superWon) return 'SUPER WIN! 🏆  +$_wonCoins coins';
    if (_winner == 'Draw') return "It's a draw - retry the level";
    if (_winner == 'X') return 'Level $_level complete! 🎉  +$_wonCoins coins';
    if (_winner == 'O') return 'Computer wins!';
    return _playerTurn ? 'Your turn (X)' : 'Computer is thinking…';
  }

  String get _hint {
    if (_eraser) return "Tap one of the computer's marks to erase it";
    if (_extra > 0) return 'Super Move ON - you place two marks this turn!';
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final theme = _theme;
    final over = _winner != null;
    return Scaffold(
      backgroundColor: theme.bottom,
      appBar: AppBar(
        title: Text('X and O - Level $_level'),
        backgroundColor: theme.top,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Shop',
            onPressed: _openShop,
            icon: const Icon(Icons.shopping_bag_rounded),
          ),
          _coinsAction(),
        ],
      ),
      body: AnimatedContainer(
        duration: const Duration(milliseconds: 800),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [theme.top, theme.bottom],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Text('You: $_youWins', style: _white),
                      Text('Draws: $_draws', style: _white),
                      Text('Computer: $_computerWins', style: _white),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                      '${_n}x$_n board  •  $_k in a row  •  Computer: $_aiLabel  •  ${theme.name}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  const SizedBox(height: 10),
                  Text(_status,
                      textAlign: TextAlign.center,
                      style: _white.copyWith(fontSize: 22)),
                  const SizedBox(height: 12),
                  _Board(cells: _board, n: _n, line: _line, onTap: _tap),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 18,
                    child: Text(_hint,
                        style: const TextStyle(
                            color: Color(0xFFFFE082),
                            fontSize: 13,
                            fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(height: 4),
                  if (!over) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _toolBtn(
                            '⚡',
                            _extra > 0
                                ? 'ON'
                                : 'x${GameStock.count('ttt_double')}',
                            const Color(0xFFFFA000),
                            enabled: _canUseItem &&
                                _extra == 0 &&
                                GameStock.owns('ttt_double'),
                            on: _extra > 0,
                            onTap: _useDouble),
                        _toolBtn('🧽', 'x${GameStock.count('ttt_eraser')}',
                            const Color(0xFF26A69A),
                            enabled:
                                _canUseItem && GameStock.owns('ttt_eraser'),
                            on: _eraser,
                            onTap: _toggleEraser),
                        _toolBtn('↩️', 'x${GameStock.count('ttt_undo')}',
                            const Color(0xFF1E88E5),
                            enabled: _canUseItem &&
                                _history.isNotEmpty &&
                                GameStock.owns('ttt_undo'),
                            on: false,
                            onTap: _useUndo),
                        _toolBtn('🏆', 'x${GameStock.count('super_win')}',
                            const Color(0xFFE53935),
                            enabled: GameStock.owns('super_win'),
                            on: false,
                            onTap: _useSuperWin),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ElevatedButton(
                      onPressed: _reset,
                      child: const Text('Restart level'),
                    ),
                  ] else
                    SizedBox(
                      width: 290,
                      child: Column(
                        children: [
                          // Shop + Play again always at the top when the player fails.
                          if (_winner != 'X') shopNudge(_openShop),
                          _btn(
                              _winner == 'X'
                                  ? 'Replay level'
                                  : 'Retry level (free)',
                              () => supportThen(context, _reset)),
                          if (_winner == 'X')
                            _btn('Next level  (${_level + 1})', _nextLevel),
                          if (_winner == 'O' && _revivesUsed < _maxRevives)
                            ValueListenableBuilder<int>(
                              valueListenable: GameWallet.coins,
                              builder: (_, v, _) => _btn(
                                  'Revive  ($_reviveCost coins)',
                                  v >= _reviveCost ? _reviveWithCoins : null),
                            ),
                          if (_winner == 'X') _btn('Shop', _openShop),
                          const SupportUsButton(),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═════════════════════════════ 2 PLAYERS (Wi-Fi) ══════════════════════════

class _MultiPlay extends StatefulWidget {
  const _MultiPlay({required this.session});
  final LanSession session;

  @override
  State<_MultiPlay> createState() => _MultiPlayState();
}

class _MultiPlayState extends State<_MultiPlay> {
  LanSession get s => widget.session;
  bool get _isHost => s.isHost;
  int get me => _isHost ? 0 : 1; // host = X, guest = O

  // game state (host is the source of truth; the guest mirrors it)
  List<String> _cells = List.filled(9, '');
  int _n = 3, _k = 3;
  int _turn = 0;
  String? _winner;
  List<int>? _line;
  int _xw = 0, _ow = 0, _dr = 0;
  int _starter = 0;
  List<List<int>> _wins = [];

  // connection state
  bool _gotState = false; // guest: received at least one state
  bool _guestReady = false; // host: guest said hello
  bool _peerGone = false;
  DateTime _lastRx = DateTime.now();
  int _tickN = 0;
  final Set<Object> _attached = {};
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _beat;

  @override
  void initState() {
    super.initState();
    if (_isHost) {
      _wins = _makeWindows(_n, _k);
      _attachPeers();
      _sync();
    } else {
      _subs.add(s.client!.stream.listen((m) {
        if (!mounted) return;
        _lastRx = DateTime.now();
        if (m['t'] == 'state') {
          setState(() {
            _gotState = true;
            _peerGone = false;
            _cells = List<String>.from(m['board']);
            _n = m['n'];
            _k = m['k'];
            _turn = m['turn'];
            _winner = m['winner'] as String?;
            _line = m['line'] == null ? null : List<int>.from(m['line']);
            _xw = m['xw'];
            _ow = m['ow'];
            _dr = m['dr'];
          });
        } else if (m['t'] == '_closed') {
          setState(() => _peerGone = true);
        }
      }));
      s.client!.send({'t': 'ready'});
    }
    _beat = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _beat?.cancel();
    for (final x in _subs) {
      x.cancel();
    }
    s.close();
    super.dispose();
  }

  // ── connection helpers ──

  /// Listens to every guest that has joined (also guests that join late).
  void _attachPeers() {
    for (final p in s.host!.peers) {
      if (!_attached.add(p)) continue;
      _subs.add(p.stream.listen((m) {
        _lastRx = DateTime.now();
        switch (m['t']) {
          case 'ready':
          case 'ping':
            _guestReady = true;
            _peerGone = false;
            _broadcast(); // also acts as the heartbeat reply
            if (mounted) setState(() {});
          case 'move':
            _hostMove(1, m['i'] as int);
          case 'rematch':
            if (_winner != null) _newRound();
          case '_closed':
            if (mounted) setState(() => _peerGone = true);
        }
      }));
    }
  }

  void _tick() {
    if (!mounted) return;
    _tickN++;
    if (_isHost) {
      _attachPeers();
    } else if (!_gotState) {
      s.client!.send({'t': 'ready'}); // keep knocking until the host answers
    } else if (_tickN % 3 == 0) {
      s.client!.send({'t': 'ping'});
    }
    setState(() {}); // refresh status text
  }

  String? get _connStatus {
    if (_peerGone) {
      return _isHost ? 'Opponent left the game' : 'Host left the game';
    }
    final age = DateTime.now().difference(_lastRx).inSeconds;
    if (_isHost) {
      if (!_guestReady) return 'Waiting for opponent to join...';
      if (age > 9) return 'Opponent connection lost - waiting...';
    } else {
      if (!_gotState) return 'Connecting to host...';
      if (age > 8) return 'Connection lost - reconnecting...';
    }
    return null;
  }

  // ── host rules ──

  void _broadcast() {
    s.host?.broadcast({
      't': 'state', 'board': _cells, 'n': _n, 'k': _k, 'turn': _turn,
      'winner': _winner, 'line': _line, 'xw': _xw, 'ow': _ow, 'dr': _dr,
    });
  }

  void _sync() {
    if (mounted) setState(() {});
    _broadcast();
  }

  void _hostMove(int p, int i) {
    if (_winner != null || _turn != p) return;
    if (i < 0 || i >= _cells.length || _cells[i].isNotEmpty) return;
    _cells[i] = p == 0 ? 'X' : 'O';
    final line = _findWinIn(_cells, _wins);
    if (line != null) {
      _line = line;
      _winner = _cells[line[0]];
      if (_winner == 'X') {
        _xw++;
      } else {
        _ow++;
      }
    } else if (!_cells.contains('')) {
      _winner = 'Draw';
      _dr++;
    } else {
      _turn = 1 - p;
    }
    _sync();
  }

  void _newRound() {
    _starter = 1 - _starter; // players take turns starting
    _cells = List.filled(_n * _n, '');
    _winner = null;
    _line = null;
    _turn = _starter;
    _sync();
  }

  void _setSize(int n) {
    if (!_isHost) return;
    _n = n;
    _k = n == 3 ? 3 : 4;
    _wins = _makeWindows(_n, _k);
    _cells = List.filled(_n * _n, '');
    _winner = null;
    _line = null;
    _turn = _starter;
    _sync();
  }

  // ── UI actions ──

  void _tap(int i) {
    if (_winner != null || _turn != me) return;
    if (_isHost) {
      _hostMove(0, i);
    } else {
      s.client!.send({'t': 'move', 'i': i});
    }
  }

  void _again() {
    if (_isHost) {
      _newRound();
    } else {
      s.client!.send({'t': 'rematch'});
    }
  }

  String get _status {
    if (_winner == 'Draw') return "It's a draw!";
    if (_winner != null) {
      final iWon = (_winner == 'X') == (me == 0);
      return iWon ? 'You win! 🎉' : 'You lost';
    }
    return _turn == me ? 'Your turn (${me == 0 ? 'X' : 'O'})' : "Opponent's turn";
  }

  Widget _statusBar(String text) {
    final canReconnect = !_isHost && !_peerGone;
    return Container(
      width: double.infinity,
      color: Colors.orange.shade800,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w700)),
          ),
          if (canReconnect)
            TextButton(
              onPressed: () => s.client!.send({'t': 'ready'}),
              child: const Text('Reconnect',
                  style: TextStyle(color: Colors.white)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = _themes[0];
    final conn = _connStatus;
    final myWins = me == 0 ? _xw : _ow;
    final oppWins = me == 0 ? _ow : _xw;
    return Scaffold(
      backgroundColor: theme.bottom,
      appBar: AppBar(
        title: const Text('X and O - 2 Players'),
        backgroundColor: theme.top,
        foregroundColor: Colors.white,
        actions: [_coinsAction()],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [theme.top, theme.bottom],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              if (conn != null) _statusBar(conn),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            Text('You: $myWins', style: _white),
                            Text('Draws: $_dr', style: _white),
                            Text('Opponent: $oppWins', style: _white),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (_isHost)
                          Wrap(
                            spacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              for (final n in [3, 4, 5])
                                ChoiceChip(
                                  label: Text('${n}x$n'),
                                  selected: _n == n,
                                  onSelected: (_) => _setSize(n),
                                ),
                            ],
                          )
                        else
                          Text('Board: ${_n}x$_n  •  $_k in a row',
                              style: const TextStyle(color: Colors.white70)),
                        const SizedBox(height: 10),
                        Text(_status,
                            textAlign: TextAlign.center,
                            style: _white.copyWith(fontSize: 24)),
                        const SizedBox(height: 12),
                        _Board(cells: _cells, n: _n, line: _line, onTap: _tap),
                        const SizedBox(height: 12),
                        if (_winner != null)
                          SizedBox(
                            width: 290,
                            child: Column(
                              children: [
                                _btn('Play again',
                                    () => supportThen(context, _again)),
                                const SupportUsButton(),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}