import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../ads/rewarded_ad.dart';
import '../widgets/rotating_banners.dart';
// Adjust the path/name to wherever GameWallet lives in your project.
import 'adventure_run_game.dart' show GameWallet;
import 'game_shop.dart';

/// Swipe to slice fruit. Don't slice bombs. Miss 3 fruits and it's over.
/// Levels: every 12 fruits sliced = next level (faster, more bombs, new
/// background, +1 heart back). Game over? 100 coins = revive. "Play again" is
/// free. Every 3 fruits sliced earns 1 coin when the game ends.
///
/// Shop (Naira or Dollars via Paystack):
///  - Double Strike  (N7,500 / $5):  slicing one fruit also cuts a 2nd. 5 uses, 10 s
///  - Bomb Dodger    (N7,500 / $5):  bombs are harmless to slice. 5 uses, 10 s
///  - Slow-Mo        (N1,500 / $1):  fruit move at half speed. 3 uses, 8 s
///  - Heart Boost    (N1,500 / $1):  +2 starting lives, forever
///  - Coin Doubler   (N7,500 / $5):  2x coins (also in Fruit Crush), forever
class FruitCutterGame extends StatelessWidget {
  const FruitCutterGame({super.key});

  @override
  Widget build(BuildContext context) => const GameWithBanners(child: _Cutter());
}

const int _reviveCost = 100;
const int _maxRevives = 2;
const int _fruitsPerCoin = 3;
const int _fruitsPerLevel = 12;

const double _doubleSecs = 10;
const double _dodgeSecs = 10;
const double _slowSecs = 8;

const List<ShopItem> _shopItems = [
  ShopItem(
    key: 'double_strike',
    emoji: '⚔️',
    name: 'Double Strike',
    desc: 'Every slice cuts a second fruit too. 5 uses, 10s each.',
    price: kTier2,
    color: Color(0xFFE53935),
  ),
  ShopItem(
    key: 'bomb_dodger',
    emoji: '🛡️',
    name: 'Bomb Dodger',
    desc: 'Slice bombs safely - they just vanish. 5 uses, 10s each.',
    price: kTier2,
    color: Color(0xFF1E88E5),
  ),
  ShopItem(
    key: 'slow_mo',
    emoji: '🐌',
    name: 'Slow-Mo',
    desc: 'Fruit fly at half speed. 3 uses, 8s each.',
    price: kTier1,
    color: Color(0xFF8E24AA),
  ),
  ShopItem(
    key: 'extra_heart',
    emoji: '❤️',
    name: 'Heart Boost',
    desc: 'Start every game with 2 extra lives - forever.',
    price: kTier1,
    color: Color(0xFFD81B60),
    permanent: true,
  ),
  ShopItem(
    key: 'coin_x2',
    emoji: '🪙',
    name: 'Coin Doubler',
    desc: 'Earn double coins in Fruit Cutter and Fruit Crush - forever.',
    price: kTier2,
    color: Color(0xFFFFA000),
    permanent: true,
  ),
];

class _Theme {
  const _Theme(this.name, this.top, this.bottom, this.deco,
      {this.stars = false});
  final String name;
  final Color top, bottom, deco;
  final bool stars;
}

const List<_Theme> _themes = [
  _Theme('Cosy Kitchen', Color(0xFF263238), Color(0xFF5D4037), Color(0xFFFFB74D)),
  _Theme('Sunny Orchard', Color(0xFF4FC3F7), Color(0xFF7CB342), Color(0xFFFFEB3B)),
  _Theme('Sunset Beach', Color(0xFFFF7043), Color(0xFF6A1B9A), Color(0xFFFFD54F)),
  _Theme('Midnight', Color(0xFF0D1B3D), Color(0xFF3A4F8C), Color(0xFFF5F5DC),
      stars: true),
  _Theme('Candy Sky', Color(0xFFEC407A), Color(0xFF7E57C2), Color(0xFFFFF59D)),
  _Theme('Deep Jungle', Color(0xFF1B5E20), Color(0xFF004D40), Color(0xFFC6FF00)),
  _Theme('Volcano', Color(0xFF3E2723), Color(0xFFD84315), Color(0xFFFFAB00)),
  _Theme('Galaxy', Color(0xFF000000), Color(0xFF311B92), Color(0xFFE1BEE7),
      stars: true),
];

class _Fruit {
  _Fruit(this.x, this.y, this.vx, this.vy, this.e, this.bomb);
  double x, y, vx, vy, rot = 0;
  final double vr = (Random().nextDouble() - .5) * 8;
  final String e;
  final bool bomb;
  bool cut = false;
}

class _Half {
  _Half(this.x, this.y, this.vx, this.vy, this.rot, this.e, this.left);
  double x, y, vx, vy, rot, life = 1.4;
  final String e;
  final bool left;
}

class _Cutter extends StatefulWidget {
  const _Cutter();

  @override
  State<_Cutter> createState() => _CutterState();
}

class _CutterState extends State<_Cutter> with SingleTickerProviderStateMixin {
  static const _emojis = ['🍉', '🍎', '🍊', '🍌', '🍇', '🍓', '🍍', '🥝'];
  final _rnd = Random();
  late final Ticker _t;
  Duration _last = Duration.zero;
  Size _size = const Size(400, 600);
  final List<_Fruit> _fruits = [];
  final List<_Half> _halves = [];
  final List<({Offset p, double age})> _trail = [];
  double _spawn = .5, _time = 0;
  int _score = 0, _lives = 3, _best = 0;
  bool _over = false;
  bool _paused = false;
  Offset? _prev;

  int _revivesUsed = 0;
  bool _adBusy = false;
  int _coinsPaid = 0; // coins already paid out for this game's score

  // levels + backgrounds
  int _shownLevel = 1;
  int _themeIdx = 0, _prevIdx = 0;
  double _bgT = 1; // 0..1 blend from previous theme to current
  double _banner = 0; // level-up banner time left

  // active power-ups (seconds left)
  double _double = 0, _dodge = 0, _slow = 0;
  bool _heartApplied = false;

  int get _level => 1 + _score ~/ _fruitsPerLevel;
  int get _maxLives => 3 + (_heartApplied ? 2 : 0);
  int get _coinMult => GameStock.owns('coin_x2') ? 2 : 1;

  @override
  void initState() {
    super.initState();
    GameStock.load().then((_) {
      if (mounted) setState(_applyPerks);
    });
    _t = createTicker(_tick)..start();
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  double get _g => _size.height * 1.5;

  void _applyPerks() {
    if (GameStock.owns('extra_heart') && !_heartApplied) {
      _heartApplied = true;
      _lives += 2;
    }
  }

  void _tick(Duration e) {
    final dt = ((e - _last).inMicroseconds / 1e6).clamp(0.0, .05).toDouble();
    _last = e;
    if (!_paused) {
      if (!_over) {
        final sdt = _slow > 0 ? dt * .5 : dt;
        _time += dt;
        _spawn -= sdt;
        if (_spawn <= 0) {
          final n = 1 + _rnd.nextInt(min(3, 2 + _level ~/ 4));
          for (var i = 0; i < n; i++) {
            _launch();
          }
          _spawn = max(.45, 1.3 - (_level - 1) * .08) + _rnd.nextDouble() * .5;
        }
        for (final f in _fruits) {
          f.vy += _g * sdt;
          f.x += f.vx * sdt;
          f.y += f.vy * sdt;
          f.rot += f.vr * sdt;
        }
        for (final f in _fruits.where(
            (f) => !f.cut && f.y > _size.height + 50 && f.vy > 0)) {
          if (!f.bomb) {
            _lives--;
            HapticFeedback.lightImpact();
          }
          f.cut = true; // remove
        }
        _fruits.removeWhere((f) => f.y > _size.height + 80 && f.vy > 0);
        if (_lives <= 0) _gameOver();

        if (_double > 0) _double = max(0.0, _double - dt);
        if (_dodge > 0) _dodge = max(0.0, _dodge - dt);
        if (_slow > 0) _slow = max(0.0, _slow - dt);
      }
      for (final h in _halves) {
        h.vy += _g * dt;
        h.x += h.vx * dt;
        h.y += h.vy * dt;
        h.rot += (h.left ? -1 : 1) * 3 * dt;
        h.life -= dt;
      }
      _halves.removeWhere((h) => h.life <= 0 || h.y > _size.height + 80);
      for (var i = 0; i < _trail.length; i++) {
        _trail[i] = (p: _trail[i].p, age: _trail[i].age + dt);
      }
      _trail.removeWhere((t) => t.age > .25);
      if (_bgT < 1) _bgT = min(1.0, _bgT + dt / 1.2);
      if (_banner > 0) _banner = max(0.0, _banner - dt);
    }
    if (mounted) setState(() {});
  }

  void _gameOver() {
    if (_over) return;
    _over = true;
    _best = max(_best, _score);
    // Pay coins for the score earned so far (only the part not yet paid).
    final earned = _score ~/ _fruitsPerCoin;
    final delta = earned - _coinsPaid;
    if (delta > 0) {
      GameWallet.coins.value += delta * _coinMult;
      _coinsPaid = earned;
    }
  }

  void _launch() {
    final w = _size.width, h = _size.height;
    final x = w * (.15 + _rnd.nextDouble() * .7);
    final peak = h * (.55 + _rnd.nextDouble() * .3);
    final vy = -sqrt(2 * _g * peak);
    final vx = (w / 2 - x) * (.2 + _rnd.nextDouble() * .5);
    final bomb = _level >= 2 && _rnd.nextDouble() < min(.26, .07 + _level * .03);
    _fruits.add(_Fruit(x, h + 40, vx, vy,
        bomb ? '💣' : _emojis[_rnd.nextInt(_emojis.length)], bomb));
  }

  void _cutFruit(_Fruit f) {
    f.cut = true;
    _score++;
    HapticFeedback.selectionClick();
    _halves.add(_Half(f.x, f.y, f.vx - 90, f.vy * .3, f.rot, f.e, true));
    _halves.add(_Half(f.x, f.y, f.vx + 90, f.vy * .3, f.rot, f.e, false));
    _fruits.remove(f);
  }

  /// Double Strike: also cuts the nearest other fruit on screen.
  void _cutBonus(_Fruit from) {
    _Fruit? best;
    var bd = double.infinity;
    for (final o in _fruits) {
      if (o == from || o.cut || o.bomb) continue;
      if (o.y < 0 || o.y > _size.height) continue;
      final d = (Offset(o.x, o.y) - Offset(from.x, from.y)).distanceSquared;
      if (d < bd) {
        bd = d;
        best = o;
      }
    }
    if (best != null) _cutFruit(best);
  }

  void _slice(Offset a, Offset b) {
    for (final f in List.of(_fruits)) {
      if (f.cut) continue;
      if (_dist(Offset(f.x, f.y), a, b) < 38) {
        if (f.bomb) {
          f.cut = true;
          if (_dodge > 0) {
            _fruits.remove(f);
            HapticFeedback.lightImpact();
          } else {
            HapticFeedback.heavyImpact();
            _gameOver();
          }
        } else {
          _cutFruit(f);
          if (_double > 0) _cutBonus(f);
        }
      }
    }
    _checkLevel();
  }

  void _checkLevel() {
    final lv = _level;
    if (lv == _shownLevel) return;
    _shownLevel = lv;
    _prevIdx = _themeIdx;
    _themeIdx = (lv - 1) % _themes.length;
    _bgT = 0;
    _banner = 2.4;
    if (_lives < _maxLives) _lives++;
    HapticFeedback.mediumImpact();
  }

  double _dist(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final l2 = ab.distanceSquared;
    if (l2 == 0) return (p - a).distance;
    final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / l2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  // ── power-ups ───────────────────────────────────────────────────────────

  void _useDouble() {
    if (_over || _double > 0 || !GameStock.owns('double_strike')) return;
    GameStock.spend('double_strike');
    _double = _doubleSecs;
    HapticFeedback.lightImpact();
  }

  void _useDodge() {
    if (_over || _dodge > 0 || !GameStock.owns('bomb_dodger')) return;
    GameStock.spend('bomb_dodger');
    _dodge = _dodgeSecs;
    HapticFeedback.lightImpact();
  }

  void _useSlow() {
    if (_over || _slow > 0 || !GameStock.owns('slow_mo')) return;
    GameStock.spend('slow_mo');
    _slow = _slowSecs;
    HapticFeedback.lightImpact();
  }

  Future<void> _openShop() async {
    setState(() => _paused = true);
    await showItemShop(context,
        title: 'FRUIT CUTTER SHOP', items: _shopItems, withAds: true);
    if (!mounted) return;
    setState(() {
      _paused = false;
      _prev = null;
      _applyPerks();
    });
  }

  // ── restart / revive ────────────────────────────────────────────────────

  void _restart() {
    _fruits.clear();
    _halves.clear();
    _trail.clear();
    _score = 0;
    _heartApplied = false;
    _lives = 3;
    _applyPerks();
    _time = 0;
    _spawn = .5;
    _over = false;
    _prev = null;
    _revivesUsed = 0;
    _coinsPaid = 0;
    _shownLevel = 1;
    _themeIdx = 0;
    _prevIdx = 0;
    _bgT = 1;
    _banner = 0;
    _double = 0;
    _dodge = 0;
    _slow = 0;
  }

  void _revive() {
    // Clear the screen (including the bomb), refill lives, keep the score.
    _fruits.clear();
    _halves.clear();
    _trail.clear();
    _lives = _maxLives;
    _spawn = 1.0;
    _prev = null;
    _over = false;
    _revivesUsed++;
  }

  void _reviveWithCoins() {
    if (GameWallet.coins.value < _reviveCost || _revivesUsed >= _maxRevives) {
      return;
    }
    GameWallet.coins.value -= _reviveCost;
    setState(_revive);
  }

  Future<void> _playAgain() async {
    if (_adBusy) return;
    _adBusy = true;
    final ok = await adOrNoAd(context);
    _adBusy = false;
    if (ok && mounted) setState(_restart);
  }

  Future<void> _reviveWithAd() async {
    if (_adBusy || _revivesUsed >= _maxRevives) return;
    _adBusy = true;
    final ok = await watchAds(context, 1);
    _adBusy = false;
    if (!ok || !mounted) return;
    setState(_revive);
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  Widget _btn(String label, VoidCallback? onTap) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: SizedBox(
          width: double.infinity,
          child: ElevatedButton(onPressed: onTap, child: Text(label)),
        ),
      );

  Widget _powerBtn(String emoji, String key, double active, Color color,
      VoidCallback onTap) {
    final count = GameStock.count(key);
    final on = active > 0;
    final enabled = count > 0 && !on && !_over;
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: (enabled || on) ? 1 : 0.45,
        child: Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [
              color.withValues(alpha: 0.95),
              color.withValues(alpha: 0.5),
            ]),
            border: Border.all(color: Colors.white, width: on ? 3 : 1.5),
            boxShadow: [
              BoxShadow(
                  color: color.withValues(alpha: 0.6), blurRadius: on ? 16 : 6)
            ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(emoji, style: const TextStyle(fontSize: 22)),
              Text(on ? '${active.ceil()}s' : 'x$count',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w800)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _overPanel() {
    final canRevive = _revivesUsed < _maxRevives;
    final earned = (_score ~/ _fruitsPerCoin) * _coinMult;
    const white = TextStyle(color: Colors.white);
    return Positioned.fill(
      child: Container(
        color: Colors.black54,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: 290,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Game over',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 32,
                          fontWeight: FontWeight.w900)),
                  Text('Level $_level   •   Score $_score   Best $_best',
                      style: white.copyWith(fontSize: 15)),
                  Text('+$earned coins',
                      style: white.copyWith(fontSize: 14, color: Colors.white70)),
                  const SizedBox(height: 10),
                  // Shop + Play again always at the top when the player fails.
                  _btn('Shop', _openShop),
                  _btn('Watch ad to play again', _playAgain),
                  if (canRevive) _btn('Watch ad to revive', _reviveWithAd),
                  if (canRevive)
                    ValueListenableBuilder<int>(
                      valueListenable: GameWallet.coins,
                      builder: (_, v, _) => _btn('Revive  ($_reviveCost coins)',
                          v >= _reviveCost ? _reviveWithCoins : null),
                    )
                  else
                    Text('No revives left this game',
                        style: white.copyWith(fontSize: 13)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = _themes[_themeIdx];
    final progress = (_score % _fruitsPerLevel) / _fruitsPerLevel;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Fruit Cutter'),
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
      body: LayoutBuilder(builder: (context, c) {
        _size = Size(c.maxWidth, c.maxHeight);
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onPanStart: (d) => _prev = d.localPosition,
                onPanUpdate: (d) {
                  if (_paused) return;
                  final p = d.localPosition;
                  if (_prev != null && !_over) _slice(_prev!, p);
                  _trail.add((p: p, age: 0));
                  _prev = p;
                },
                onPanEnd: (_) => _prev = null,
                child: CustomPaint(painter: _CutterPainter(this)),
              ),
            ),
            Positioned(
              top: 8,
              left: 12,
              child: Text('Score $_score',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w900,
                      shadows: [Shadow(color: Colors.black, blurRadius: 4)])),
            ),
            Positioned(
              top: 8,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 30),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('LEVEL $_level',
                            style: TextStyle(
                                color: theme.deco,
                                fontSize: 14,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1.5,
                                shadows: const [
                                  Shadow(color: Colors.black, blurRadius: 4)
                                ])),
                        const SizedBox(height: 3),
                        SizedBox(
                          width: 100,
                          height: 5,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: progress,
                              backgroundColor: Colors.black38,
                              valueColor: AlwaysStoppedAnimation(theme.deco),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 12,
              child: Text('❤️' * _lives.clamp(0, 9),
                  style: const TextStyle(fontSize: 22)),
            ),
            if (!_over)
              Positioned(
                left: 0,
                right: 0,
                bottom: 14,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _powerBtn('⚔️', 'double_strike', _double,
                        const Color(0xFFE53935), _useDouble),
                    const SizedBox(width: 12),
                    _powerBtn('🛡️', 'bomb_dodger', _dodge,
                        const Color(0xFF1E88E5), _useDodge),
                    const SizedBox(width: 12),
                    _powerBtn('🐌', 'slow_mo', _slow, const Color(0xFF8E24AA),
                        _useSlow),
                  ],
                ),
              ),
            if (_banner > 0)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: Opacity(
                      opacity: min(1.0, _banner),
                      child: Text('LEVEL $_level\n${theme.name}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 38,
                              height: 1.2,
                              fontWeight: FontWeight.w900,
                              shadows: [
                                Shadow(color: Colors.black, blurRadius: 8)
                              ])),
                    ),
                  ),
                ),
              ),
            if (_paused)
              const Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: Text('Paused',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 28,
                            fontWeight: FontWeight.w900)),
                  ),
                ),
              ),
            if (_over) _overPanel(),
          ],
        );
      }),
    );
  }
}

class _CutterPainter extends CustomPainter {
  _CutterPainter(this.s);
  final _CutterState s;
  static final Map<String, TextPainter> _cache = {};

  static final List<Offset> _stars = () {
    final r = Random(3);
    return List.generate(46, (_) => Offset(r.nextDouble(), r.nextDouble() * .7));
  }();

  static TextPainter _tp(String e) => _cache.putIfAbsent(e, () {
        return TextPainter(
          text: TextSpan(text: e, style: const TextStyle(fontSize: 62)),
          textDirection: TextDirection.ltr,
        )..layout();
      });

  void _draw(Canvas c, String e, double x, double y, double rot,
      {bool? left}) {
    final tp = _tp(e);
    c.save();
    c.translate(x, y);
    c.rotate(rot);
    if (left != null) {
      c.clipRect(left
          ? Rect.fromLTWH(-tp.width / 2, -tp.height, tp.width / 2, tp.height * 2)
          : Rect.fromLTWH(0, -tp.height, tp.width / 2, tp.height * 2));
    }
    tp.paint(c, Offset(-tp.width / 2, -tp.height / 2));
    c.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final a = _themes[s._prevIdx], b = _themes[s._themeIdx];
    final t = Curves.easeInOut.transform(s._bgT.clamp(0.0, 1.0).toDouble());
    final top = Color.lerp(a.top, b.top, t)!;
    final bottom = Color.lerp(a.bottom, b.bottom, t)!;
    final deco = Color.lerp(a.deco, b.deco, t)!;
    final rect = Offset.zero & size;

    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, bottom],
        ).createShader(rect),
    );

    // stars fade in/out for night themes
    final starA = (a.stars ? 1 - t : 0.0) + (b.stars ? t : 0.0);
    if (starA > 0.02) {
      for (var k = 0; k < _stars.length; k++) {
        final tw = 0.5 + 0.5 * sin(s._time * 2 + k);
        canvas.drawCircle(
          Offset(_stars[k].dx * size.width, _stars[k].dy * size.height),
          k % 3 == 0 ? 1.8 : 1.2,
          Paint()..color = Colors.white.withValues(alpha: starA * tw),
        );
      }
    }

    // sun / moon
    final c0 = Offset(size.width * .8, size.height * .16);
    canvas.drawCircle(c0, 46, Paint()..color = deco.withValues(alpha: .18));
    canvas.drawCircle(c0, 28, Paint()..color = deco.withValues(alpha: .85));

    for (final f in s._fruits) {
      _draw(canvas, f.e, f.x, f.y, f.rot);
    }
    for (final h in s._halves) {
      _draw(canvas, h.e, h.x, h.y, h.rot, left: h.left);
    }
    for (var i = 1; i < s._trail.length; i++) {
      final p0 = s._trail[i - 1], p1 = s._trail[i];
      final col = s._double > 0 ? const Color(0xFFFF8A80) : Colors.white;
      canvas.drawLine(
        p0.p,
        p1.p,
        Paint()
          ..color = col.withValues(alpha: (1 - p1.age / .25).clamp(0, 1))
          ..strokeWidth = s._double > 0 ? 8 : 5
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}