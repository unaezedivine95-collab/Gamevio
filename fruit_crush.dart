import 'dart:math';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ads/support_ads.dart';
import '../widgets/rotating_banners.dart';
// Adjust the path/name to wherever GameWallet lives in your project.
import 'adventure_run_game.dart' show GameWallet;
import 'game_shop.dart';

/// Match-3 (like Candy Crush): swap neighbours (tap one then the next, or
/// swipe) to line up 3+ fruits. Reach the level's TARGET SCORE within 30 moves
/// to move up. Every level has a new background and a harder target.
/// Out of moves? 100 coins = +5 moves. Every 100 points earns 1 coin.
///
/// Shop (Naira or Dollars via Paystack):
///  - Super Fruit (N7,500 / $5):  tap any fruit - crushes ALL fruits of that
///                                kind, no matter the arrangement. 5 uses
///  - Fruit Bomb  (N1,500 / $1):  3x3 blast anywhere. 3 uses
///  - Hammer      (N1,500 / $1):  smash any single fruit. 5 uses
///  - Move Pack   (N1,500 / $1):  +5 moves. 3 uses
///  - Head Start  (N7,500 / $5):  +10 moves every level, forever
///  - Coin Doubler(N7,500 / $5):  2x coins (also in Fruit Cutter), forever
class FruitCrushGame extends StatelessWidget {
  const FruitCrushGame({super.key});

  @override
  Widget build(BuildContext context) => const GameWithBanners(child: _Crush());
}

const int _n = 8;
const _fruit = ['🍎', '🍊', '🍋', '🍇', '🍓', '🍉'];

const int _startMoves = 30;
const int _reviveCost = 100;
const int _maxRevives = 2;
const int _reviveMoves = 5;
const int _pointsPerCoin = 100;
const int _winBonusCoins = 5;

// ── sponsor link (optional "Support us" button, never gives a reward) ───
const String _smartlinkUrl =
    'https://asiafilm.org/4/9673251dc89e53a87938c75c7cf6b1a9';

const List<ShopItem> _shopItems = [
  ShopItem(
    key: 'super_fruit',
    emoji: '🌈',
    name: 'Super Fruit',
    desc: 'Tap any fruit: crushes ALL fruits of that kind, '
        'no matter the arrangement. 5 uses.',
    price: kTier2,
    color: Color(0xFF7E57C2),
  ),
  ShopItem(
    key: 'fruit_bomb',
    emoji: '💣',
    name: 'Fruit Bomb',
    desc: 'Blasts a 3x3 area wherever you tap. 3 uses.',
    price: kTier1,
    color: Color(0xFFE53935),
  ),
  ShopItem(
    key: 'hammer',
    emoji: '🔨',
    name: 'Hammer',
    desc: 'Smash any single fruit. 5 uses.',
    price: kTier1,
    color: Color(0xFF26A69A),
  ),
  ShopItem(
    key: 'move_pack',
    emoji: '⏱️',
    name: 'Move Pack',
    desc: '+5 extra moves, use it any time. 3 uses.',
    price: kTier1,
    color: Color(0xFF1E88E5),
  ),
  ShopItem(
    key: 'start_moves',
    emoji: '🏁',
    name: 'Head Start',
    desc: 'Start every level with 10 extra moves - forever.',
    price: kTier2,
    color: Color(0xFF43A047),
    permanent: true,
  ),
  ShopItem(
    key: 'coin_x2',
    emoji: '🪙',
    name: 'Coin Doubler',
    desc: 'Earn double coins in Fruit Crush and Fruit Cutter - forever.',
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
  _Theme('Berry Garden', Color(0xFF6A1B9A), Color(0xFF283593)),
  _Theme('Sunny Orchard', Color(0xFF2E7D32), Color(0xFF00838F)),
  _Theme('Candy Land', Color(0xFFC2185B), Color(0xFF6A1B9A)),
  _Theme('Ocean Breeze', Color(0xFF0277BD), Color(0xFF004D40)),
  _Theme('Sunset Grove', Color(0xFFE65100), Color(0xFF880E4F)),
  _Theme('Midnight', Color(0xFF1A237E), Color(0xFF0D1B3D)),
  _Theme('Galaxy', Color(0xFF311B92), Color(0xFF000000)),
];

enum _St { playing, won, lost }

enum _Tool { none, superFruit, bomb, hammer }

class _T {
  _T(this.id, this.type, this.r, this.c);
  final int id;
  final int type;
  double r;
  int c;
}

class _Crush extends StatefulWidget {
  const _Crush();

  @override
  State<_Crush> createState() => _CrushState();
}

class _CrushState extends State<_Crush> {
  final _rnd = Random();
  List<List<_T?>> g = [];
  int _id = 0, _score = 0, _moves = _startMoves, _bestLevel = 1;
  int _level = 1;
  bool _busy = false;
  ({int r, int c})? _sel;
  ({int r, int c})? _dragFrom;
  Offset _dragStart = Offset.zero;
  double _cell = 40;

  _St _state = _St.playing;
  _Tool _tool = _Tool.none;

  // revive state
  int _revivesUsed = 0;
  int _coinsPaid = 0; // coins already paid out for this level's score
  int _lastBonus = 0; // coins won on the last completed level
  bool _perkApplied = false;

  int get _target => 400 + (_level - 1) * 300;
  int get _types => _level < 3 ? 5 : _fruit.length; // easier early levels
  int get _coinMult => GameStock.owns('coin_x2') ? 2 : 1;
  _Theme get _theme => _themes[(_level - 1) % _themes.length];

  @override
  void initState() {
    super.initState();
    _newLevel();
    GameStock.load().then((_) {
      if (mounted) setState(_applyPerks);
    });
  }

  void _applyPerks() {
    if (GameStock.owns('start_moves') && !_perkApplied) {
      _perkApplied = true;
      _moves += 10;
    }
  }

  void _newLevel() {
    g = List.generate(_n, (_) => List<_T?>.filled(_n, null));
    for (var r = 0; r < _n; r++) {
      for (var c = 0; c < _n; c++) {
        int t;
        do {
          t = _rnd.nextInt(_types);
        } while ((c >= 2 && g[r][c - 1]!.type == t && g[r][c - 2]!.type == t) ||
            (r >= 2 && g[r - 1][c]!.type == t && g[r - 2][c]!.type == t));
        g[r][c] = _T(_id++, t, r.toDouble(), c);
      }
    }
    _score = 0;
    _moves = _startMoves;
    _perkApplied = false;
    _applyPerks();
    _sel = null;
    _busy = false;
    _tool = _Tool.none;
    _state = _St.playing;
    _revivesUsed = 0;
    _coinsPaid = 0;
    setState(() {});
  }

  Set<(int, int)> _find() {
    final out = <(int, int)>{};
    for (var r = 0; r < _n; r++) {
      var run = 1;
      for (var c = 1; c <= _n; c++) {
        if (c < _n && g[r][c]!.type == g[r][c - 1]!.type) {
          run++;
        } else {
          if (run >= 3) {
            for (var k = 1; k <= run; k++) {
              out.add((r, c - k));
            }
          }
          run = 1;
        }
      }
    }
    for (var c = 0; c < _n; c++) {
      var run = 1;
      for (var r = 1; r <= _n; r++) {
        if (r < _n && g[r][c]!.type == g[r - 1][c]!.type) {
          run++;
        } else {
          if (run >= 3) {
            for (var k = 1; k <= run; k++) {
              out.add((r - k, c));
            }
          }
          run = 1;
        }
      }
    }
    return out;
  }

  void _swapCells(int r1, int c1, int r2, int c2) {
    final a = g[r1][c1]!, b = g[r2][c2]!;
    g[r1][c1] = b;
    g[r2][c2] = a;
    a.r = r2.toDouble();
    a.c = c2;
    b.r = r1.toDouble();
    b.c = c1;
  }

  /// Clears [first], drops/refills the board, then keeps clearing any new
  /// matches (combos) until the board is stable.
  Future<void> _cascade(Set<(int, int)> first) async {
    var m = first;
    var combo = 1;
    while (m.isNotEmpty) {
      if (!mounted) return;
      setState(() {
        for (final (r, c) in m) {
          g[r][c] = null;
        }
        _score += m.length * 10 * combo;
      });
      await Future.delayed(const Duration(milliseconds: 220));
      // gravity + refill (new tiles start above the board)
      for (var c = 0; c < _n; c++) {
        final col = <_T>[];
        for (var r = _n - 1; r >= 0; r--) {
          if (g[r][c] != null) col.add(g[r][c]!);
        }
        final missing = _n - col.length;
        for (var k = 0; k < missing; k++) {
          col.add(_T(_id++, _rnd.nextInt(_types), -1.0 - k, c));
        }
        for (var i = 0; i < _n; i++) {
          g[_n - 1 - i][c] = col[i];
        }
      }
      if (!mounted) return;
      setState(() {});
      await Future.delayed(const Duration(milliseconds: 60));
      if (!mounted) return;
      setState(() {
        for (var r = 0; r < _n; r++) {
          for (var c = 0; c < _n; c++) {
            g[r][c]!.r = r.toDouble();
            g[r][c]!.c = c;
          }
        }
      });
      await Future.delayed(const Duration(milliseconds: 380));
      m = _find();
      combo++;
    }
  }

  Future<void> _trySwap(int r1, int c1, int r2, int c2) async {
    if (_busy || _moves <= 0 || _state != _St.playing) return;
    if ((r1 - r2).abs() + (c1 - c2).abs() != 1) return;
    _busy = true;
    _sel = null;
    setState(() => _swapCells(r1, c1, r2, c2));
    await Future.delayed(const Duration(milliseconds: 260));
    final m = _find();
    if (m.isEmpty) {
      if (!mounted) return;
      setState(() => _swapCells(r1, c1, r2, c2));
      await Future.delayed(const Duration(milliseconds: 260));
      _busy = false;
      return;
    }
    _moves--;
    await _cascade(m);
    _afterMove();
  }

  /// Called when the board has settled after a swap or a power tool.
  void _afterMove() {
    _busy = false;
    if (!mounted) return;
    if (_score >= _target) {
      _winLevel();
    } else if (_moves <= 0) {
      _state = _St.lost;
      _payOut();
    }
    setState(() {});
  }

  void _winLevel() {
    _state = _St.won;
    _payOut();
    _lastBonus = _winBonusCoins * _coinMult;
    GameWallet.coins.value += _lastBonus;
    _bestLevel = max(_bestLevel, _level);
  }

  /// Pays coins for the score earned so far (only the part not yet paid).
  void _payOut() {
    final earned = _score ~/ _pointsPerCoin;
    final delta = earned - _coinsPaid;
    if (delta > 0) {
      GameWallet.coins.value += delta * _coinMult;
      _coinsPaid = earned;
    }
  }

  ({int r, int c}) _at(Offset p) => (
        r: (p.dy / _cell).floor().clamp(0, _n - 1),
        c: (p.dx / _cell).floor().clamp(0, _n - 1)
      );

  void _tap(Offset p) {
    if (_busy || _state != _St.playing) return;
    final t = _at(p);
    if (_tool != _Tool.none) {
      _useTool(t);
      return;
    }
    if (_sel == null) {
      setState(() => _sel = t);
    } else if (_sel == t) {
      setState(() => _sel = null);
    } else {
      final s = _sel!;
      if ((s.r - t.r).abs() + (s.c - t.c).abs() == 1) {
        _trySwap(s.r, s.c, t.r, t.c);
      } else {
        setState(() => _sel = t);
      }
    }
  }

  // ── power tools ─────────────────────────────────────────────────────────

  Future<void> _useTool(({int r, int c}) t) async {
    final tool = _tool;
    if (tool == _Tool.none || _busy || _state != _St.playing) return;
    final cells = <(int, int)>{};
    if (tool == _Tool.superFruit) {
      final type = g[t.r][t.c]!.type;
      for (var r = 0; r < _n; r++) {
        for (var c = 0; c < _n; c++) {
          if (g[r][c]!.type == type) cells.add((r, c));
        }
      }
    } else if (tool == _Tool.bomb) {
      for (var r = t.r - 1; r <= t.r + 1; r++) {
        for (var c = t.c - 1; c <= t.c + 1; c++) {
          if (r >= 0 && r < _n && c >= 0 && c < _n) cells.add((r, c));
        }
      }
    } else {
      cells.add((t.r, t.c));
    }
    GameStock.spend(switch (tool) {
      _Tool.superFruit => 'super_fruit',
      _Tool.bomb => 'fruit_bomb',
      _ => 'hammer',
    });
    _tool = _Tool.none;
    _busy = true;
    _sel = null;
    setState(() {});
    await _cascade(cells);
    _afterMove();
  }

  void _useMovePack() {
    if (!GameStock.owns('move_pack') || _busy) return;
    if (_state == _St.won) return;
    GameStock.spend('move_pack');
    setState(() {
      _moves += 5;
      if (_state == _St.lost) _state = _St.playing;
    });
  }

  Future<void> _openShop() async {
    setState(() => _tool = _Tool.none);
    await showItemShop(context, title: 'FRUIT CRUSH SHOP', items: _shopItems);
    if (!mounted) return;
    setState(_applyPerks);
  }

  // ── optional sponsor link (no reward) ───────────────────────────────────

  Future<void> _openSponsor() async {
    try {
      await launchUrl(
        Uri.parse(_smartlinkUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
  }

  // ── revive / next level ─────────────────────────────────────────────────

  void _revive() {
    _moves += _reviveMoves;
    _revivesUsed++;
    _state = _St.playing;
  }

  void _reviveWithCoins() {
    if (GameWallet.coins.value < _reviveCost || _revivesUsed >= _maxRevives) {
      return;
    }
    GameWallet.coins.value -= _reviveCost;
    setState(_revive);
  }

  void _nextLevel() {
    _level++;
    _newLevel();
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  Widget _btn(String label, VoidCallback? onTap) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: SizedBox(
          width: double.infinity,
          child: ElevatedButton(onPressed: onTap, child: Text(label)),
        ),
      );

  Widget _panel(List<Widget> children) => Positioned.fill(
        child: Container(
          color: Colors.black54,
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: 290,
                child: Column(mainAxisSize: MainAxisSize.min, children: children),
              ),
            ),
          ),
        ),
      );

  Widget _lostPanel() {
    final canRevive = _revivesUsed < _maxRevives;
    final earned = (_score ~/ _pointsPerCoin) * _coinMult;
    const white = TextStyle(color: Colors.white);
    return _panel([
      const Text('Out of moves!',
          style: TextStyle(
              color: Colors.white, fontSize: 28, fontWeight: FontWeight.w900)),
      Text('Level $_level   •   Score $_score / $_target',
          style: white.copyWith(fontSize: 16)),
      Text('+$earned coins',
          style: white.copyWith(fontSize: 14, color: Colors.white70)),
      const SizedBox(height: 10),
      // Shop + Play again always at the top when the player fails.
      shopNudge(_openShop),
      _btn('Retry level (free)', () => supportThen(context, _newLevel)),
      if (canRevive)
        ValueListenableBuilder<int>(
          valueListenable: GameWallet.coins,
          builder: (_, v, _) => _btn(
              'Revive +$_reviveMoves moves  ($_reviveCost coins)',
              v >= _reviveCost ? _reviveWithCoins : null),
        )
      else
        Text('No revives left this level', style: white.copyWith(fontSize: 13)),
      if (GameStock.owns('move_pack'))
        _btn('Use Move Pack +5 moves  (x${GameStock.count('move_pack')})',
            _useMovePack),
      TextButton(
        onPressed: _openSponsor,
        child: const Text(
          'Support us (optional sponsor link, no reward)',
          style: TextStyle(color: Colors.white54, fontSize: 11),
        ),
      ),
    ]);
  }

  Widget _winPanel() {
    const white = TextStyle(color: Colors.white);
    return _panel([
      const Text('Level complete! 🎉',
          style: TextStyle(
              color: Colors.white, fontSize: 28, fontWeight: FontWeight.w900)),
      Text('Score $_score / $_target', style: white.copyWith(fontSize: 16)),
      Text('+$_lastBonus bonus coins',
          style: white.copyWith(fontSize: 14, color: Colors.white70)),
      const SizedBox(height: 10),
      _btn('Next level  (${_level + 1})', _nextLevel),
      _btn('Shop', _openShop),
      TextButton(
        onPressed: _openSponsor,
        child: const Text(
          'Support us (optional sponsor link, no reward)',
          style: TextStyle(color: Colors.white54, fontSize: 11),
        ),
      ),
    ]);
  }

  Widget _toolBtn(String emoji, String key, _Tool tool, Color color) {
    final count = GameStock.count(key);
    final armed = _tool == tool;
    final enabled = count > 0 && !_busy && _state == _St.playing;
    return GestureDetector(
      onTap: enabled
          ? () => setState(() => _tool = armed ? _Tool.none : tool)
          : null,
      child: _toolFace(emoji, 'x$count', color, armed, enabled),
    );
  }

  Widget _toolFace(
      String emoji, String label, Color color, bool armed, bool enabled) {
    return Opacity(
      opacity: enabled || armed ? 1 : 0.45,
      child: Container(
        width: 58,
        height: 58,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [
            color.withValues(alpha: 0.95),
            color.withValues(alpha: 0.5),
          ]),
          border: Border.all(color: Colors.white, width: armed ? 3.5 : 1.5),
          boxShadow: [
            BoxShadow(
                color: color.withValues(alpha: 0.6), blurRadius: armed ? 16 : 6)
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 22)),
            Text(label,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w800)),
          ],
        ),
      ),
    );
  }

  Widget _movePackBtn() {
    final count = GameStock.count('move_pack');
    final enabled = count > 0 && !_busy && _state == _St.playing;
    return GestureDetector(
      onTap: enabled ? _useMovePack : null,
      child: _toolFace(
          '⏱️', 'x$count', const Color(0xFF1E88E5), false, enabled),
    );
  }

  String get _toolHint => switch (_tool) {
        _Tool.superFruit => 'Tap a fruit - all of that kind get crushed!',
        _Tool.bomb => 'Tap anywhere - blasts a 3x3 area!',
        _Tool.hammer => 'Tap a fruit to smash it!',
        _Tool.none => '',
      };

  @override
  Widget build(BuildContext context) {
    final tiles = <_T>[
      for (final row in g)
        for (final t in row)
          ?t
    ]..sort((a, b) => a.id.compareTo(b.id));
    final theme = _theme;
    const hudStyle = TextStyle(
        color: Colors.white,
        fontSize: 18,
        fontWeight: FontWeight.bold,
        shadows: [Shadow(color: Colors.black54, blurRadius: 4)]);
    return Scaffold(
      backgroundColor: theme.bottom,
      appBar: AppBar(
        title: Text('Fruit Crush - ${theme.name}'),
        backgroundColor: theme.top,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Shop',
            onPressed: _openShop,
            icon: const Icon(Icons.shopping_bag_rounded),
          ),
          ValueListenableBuilder<int>(
            valueListenable: GameWallet.coins,
            builder: (_, v, _) => Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Center(
                child: Text('🪙 $v',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.bold)),
              ),
            ),
          ),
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
        child: Stack(
          children: [
            Positioned.fill(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        Text('Level $_level', style: hudStyle),
                        Text('Moves $_moves', style: hudStyle),
                        Text('Best Lv $_bestLevel',
                            style: hudStyle.copyWith(fontSize: 14)),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            minHeight: 10,
                            value: (_score / _target).clamp(0.0, 1.0),
                            backgroundColor: Colors.black38,
                            valueColor:
                                const AlwaysStoppedAnimation(Color(0xFFFFD54F)),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text('Score $_score / $_target',
                            style: hudStyle.copyWith(fontSize: 14)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Center(
                      child: LayoutBuilder(builder: (context, c) {
                        final size = min(c.maxWidth, c.maxHeight) - 16;
                        _cell = size / _n;
                        return Container(
                          width: size,
                          height: size,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: .14),
                            borderRadius: BorderRadius.circular(12),
                            border: _tool == _Tool.none
                                ? null
                                : Border.all(color: Colors.amber, width: 3),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapUp: (d) => _tap(d.localPosition),
                              onPanStart: (d) {
                                _dragFrom = _at(d.localPosition);
                                _dragStart = d.localPosition;
                              },
                              onPanUpdate: (d) {
                                final f = _dragFrom;
                                if (f == null ||
                                    _busy ||
                                    _tool != _Tool.none ||
                                    _state != _St.playing) {
                                  return;
                                }
                                final dx = d.localPosition.dx - _dragStart.dx;
                                final dy = d.localPosition.dy - _dragStart.dy;
                                if (max(dx.abs(), dy.abs()) < _cell * .45) {
                                  return;
                                }
                                _dragFrom = null;
                                if (dx.abs() > dy.abs()) {
                                  _trySwap(
                                      f.r, f.c, f.r, f.c + (dx > 0 ? 1 : -1));
                                } else {
                                  _trySwap(
                                      f.r, f.c, f.r + (dy > 0 ? 1 : -1), f.c);
                                }
                              },
                              child: Stack(
                                children: [
                                  for (final t in tiles)
                                    AnimatedPositioned(
                                      key: ValueKey(t.id),
                                      duration:
                                          const Duration(milliseconds: 250),
                                      curve: Curves.easeIn,
                                      left: t.c * _cell,
                                      top: t.r * _cell,
                                      width: _cell,
                                      height: _cell,
                                      child: Container(
                                        margin: const EdgeInsets.all(2),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          color: (_sel != null &&
                                                  _sel!.r == t.r.round() &&
                                                  _sel!.c == t.c)
                                              ? Colors.amber
                                                  .withValues(alpha: .6)
                                              : Colors.transparent,
                                        ),
                                        alignment: Alignment.center,
                                        child: Text(_fruit[t.type],
                                            style: TextStyle(
                                                fontSize: _cell * .62)),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                  SizedBox(
                    height: 18,
                    child: Text(_toolHint,
                        style: hudStyle.copyWith(
                            fontSize: 13, color: const Color(0xFFFFE082))),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _toolBtn('🌈', 'super_fruit', _Tool.superFruit,
                            const Color(0xFF7E57C2)),
                        _toolBtn('💣', 'fruit_bomb', _Tool.bomb,
                            const Color(0xFFE53935)),
                        _toolBtn('🔨', 'hammer', _Tool.hammer,
                            const Color(0xFF26A69A)),
                        _movePackBtn(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            // Panels cover the whole screen so the buttons fit.
            if (_state == _St.won && !_busy) _winPanel(),
            if (_state == _St.lost && !_busy) _lostPanel(),
          ],
        ),
      ),
    );
  }
}