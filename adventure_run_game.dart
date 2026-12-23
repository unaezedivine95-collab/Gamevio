import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:gamevio/services/supabase_service.dart';

import '../ads/smartlink_ad.dart';
import '../ads/support_ads.dart';
import 'paystack_checkouts.dart';

// ───────────────────────── Wild Run (temple style) ─────────────────────────
// The explorer now runs INTO the screen along a jungle temple path.
//   • Swipe LEFT / RIGHT  - change lane
//   • Swipe UP (or tap)   - jump over stone blocks, logs and fire
//   • Swipe DOWN          - slide under low stone gates
//   • Dodge tall totem pillars by changing lane
// Players can pay in Naira OR Dollars (Paystack). Prices:
//  - Revive           (N1,500  / $1):  continue after dying
//  - Invisible Runner (N15,000 / $10): 10 ghost charges, 10 s each
//  - High Boot        (N1,500  / $1):  permanent higher jump
//  - Speed Runner     (N7,500  / $5):  5 boosts, 8 s each, faster + invincible

const int _maxRevives = 2;

/// A price in both currencies (whole naira / whole dollars).
class _Price {
  const _Price(this.naira, this.usd);
  final int naira, usd;

  int of(PayCurrency c) => c == PayCurrency.ngn ? naira : usd;

  String show(PayCurrency c) =>
      c == PayCurrency.ngn ? _naira(naira) : '\$$usd';

  String get label => '${_naira(naira)} / \$$usd';
}

const _Price _revivePrice = _Price(1500, 1);
const _Price _ghostPrice = _Price(15000, 10);
const _Price _bootPrice = _Price(1500, 1);
const _Price _speedPrice = _Price(7500, 5);

const int _ghostCharges = 10;
const double _ghostSeconds = 10;

const int _speedCharges = 5;
const double _speedSeconds = 8;

/// Coins live in memory only (score bragging / HUD). Revive is paid with money.
class GameWallet {
  static final ValueNotifier<int> coins = ValueNotifier<int>(0);
  static int best = 0;
}

/// Purchased items. The SERVER (Supabase) is the source of truth, so a
/// player cannot edit them. This is only a local copy for the UI.
class Inventory {
  static int ghost = 0;
  static int speed = 0;
  static bool highBoot = false;

  static Future<void> load() async {
    try {
      await SupabaseService.retryPending();
      final m = await SupabaseService.fetchInventory();
      ghost = (m?['ghost'] as int?) ?? 0;
      speed = (m?['speed'] as int?) ?? 0;
      highBoot = (m?['high_boot'] as bool?) ?? false;
    } catch (_) {
      // offline: keep whatever we had
    }
  }
}

// ── world constants (1 unit = 1 lane width) ──
const double _camD = 7.0; // camera distance (perspective strength)
const double _viewZ = 64; // how far ahead we draw
const double _runnerH = 1.7; // runner height in units
const double _gravU = 36; // units / s^2
const double _baseJump = 11.5;
const double _bootJump = 13.5;
const double _slideSecs = 0.75;

enum _Phase { ready, running, paused, over }

/// kind: 0 carved stone block, 1 fallen log, 2 fire brazier (all JUMP over),
///       3 low stone gate (SLIDE under), 4 tall totem pillar (change LANE).
class _Obs {
  _Obs(this.z, this.lane, this.kind);
  double z;
  final int lane; // -1, 0, 1
  final int kind;
}

class _Coin {
  _Coin(this.z, this.lane, this.height);
  double z;
  final int lane;
  final double height;
  bool taken = false;
}

class _Dr {
  _Dr(this.z, this.f);
  final double z;
  final VoidCallback f;
}

class _Pal {
  const _Pal(this.c);
  final List<Color> c;
  Color get skyT => c[0];
  Color get skyB => c[1];
  Color get fog => c[2];
  Color get grass => c[3];
  Color get grassF => c[4];
  Color get roadA => c[5];
  Color get roadB => c[6];
  Color get curb => c[7];
  Color get leaf1 => c[8];
  Color get leaf2 => c[9];
  Color get trunk => c[10];

  static _Pal lerp(_Pal a, _Pal b, double t) => _Pal([
        for (var i = 0; i < a.c.length; i++) Color.lerp(a.c[i], b.c[i], t)!,
      ]);
}

const List<_Pal> _pals = [
  // day
  _Pal([
    Color(0xFF4FB3F0), Color(0xFFCFEFFF), Color(0xFFDDF1E4), Color(0xFF2E7D32),
    Color(0xFF4CAF50), Color(0xFFB59B76), Color(0xFFA68C68), Color(0xFF6E6252),
    Color(0xFF1B5E20), Color(0xFF43A047), Color(0xFF5D4037),
  ]),
  // sunset
  _Pal([
    Color(0xFF7B3F8C), Color(0xFFFFB074), Color(0xFFF2B08A), Color(0xFF2F5D32),
    Color(0xFF4F7A3A), Color(0xFFA78462), Color(0xFF977555), Color(0xFF5E4A3E),
    Color(0xFF1F4D2A), Color(0xFF4E8A3A), Color(0xFF4E342E),
  ]),
  // night
  _Pal([
    Color(0xFF070E2B), Color(0xFF2B3E7A), Color(0xFF2A3A62), Color(0xFF14301F),
    Color(0xFF1F4A33), Color(0xFF5A5F78), Color(0xFF4D526B), Color(0xFF30344A),
    Color(0xFF0D2A1B), Color(0xFF1D4A35), Color(0xFF2B1D17),
  ]),
];

const TextStyle _hudStyle = TextStyle(
  color: Colors.white,
  fontSize: 20,
  fontWeight: FontWeight.w800,
  shadows: [Shadow(color: Colors.black54, blurRadius: 4, offset: Offset(0, 1))],
);

String _naira(int n) {
  final s = n.toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return 'N$b';
}

class AdventureRunGame extends StatefulWidget {
  const AdventureRunGame({super.key});

  @override
  State<AdventureRunGame> createState() => _AdventureRunGameState();
}

class _AdventureRunGameState extends State<AdventureRunGame>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final Random _rnd = Random();
  late final Ticker _ticker;
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);
  Duration _last = Duration.zero;

  _Phase _phase = _Phase.ready;
  double _anim = 0;
  double _dist = 0; // distance run (units)
  double _speed = 14;
  int _lane = 0; // target lane -1..1
  double _laneX = 0; // smoothed lane position
  double _h = 0; // jump height (units)
  double _vy = 0;
  double _slide = 0; // seconds of slide left
  bool _slideQueued = false;
  double _invuln = 0;
  double _ghost = 0; // seconds of invisible-runner left
  double _boost = 0; // seconds of speed-runner left
  double _jumpBuf = 0;
  double _spawnIn = 40;
  int _runCoins = 0;
  int _revivesUsed = 0;
  int _shownScore = -1;
  bool _paying = false;

  // swipe tracking
  double _swDx = 0, _swDy = 0;
  bool _swiped = false;

  final List<_Obs> _obstacles = [];
  final List<_Coin> _coins = [];

  int get _score => (_dist * 0.8).floor();
  bool get _onGround => _h <= 0.001 && _vy <= 0;
  double get _jumpSpeed => Inventory.highBoot ? _bootJump : _baseJump;
  bool get _protected => _invuln > 0 || _ghost > 0 || _boost > 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Inventory.load().then((_) {
      if (mounted) setState(() {});
    });
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _phase == _Phase.running) {
      setState(() => _phase = _Phase.paused);
    }
  }

  // ── loop ────────────────────────────────────────────────────────────────

  void _onTick(Duration elapsed) {
    final dt =
        ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05).toDouble();
    _last = elapsed;
    _anim += dt;
    if (_phase == _Phase.running) _update(dt);
    _frame.value++;
    final shown = _score * 1000 + _ghost.ceil() * 10 + _boost.ceil();
    if (shown != _shownScore && mounted) {
      _shownScore = shown;
      setState(() {});
    }
  }

  void _update(double dt) {
    var sp = min(30.0, 14 + _dist * 0.0025);
    if (_boost > 0) sp *= 1.45;
    _speed = sp;
    final dx = sp * dt;
    _dist += dx;
    if (_invuln > 0) _invuln = max(0.0, _invuln - dt);
    if (_ghost > 0) _ghost = max(0.0, _ghost - dt);
    if (_boost > 0) _boost = max(0.0, _boost - dt);
    if (_jumpBuf > 0) _jumpBuf = max(0.0, _jumpBuf - dt);
    if (_slide > 0) _slide = max(0.0, _slide - dt);

    // smooth lane change
    _laneX += (_lane - _laneX) * min(1.0, dt * 13);

    // jump physics
    if (!_onGround) {
      _vy -= _gravU * dt;
      _h += _vy * dt;
      if (_h <= 0) {
        _h = 0;
        _vy = 0;
        if (_slideQueued) {
          _slideQueued = false;
          _slide = _slideSecs;
        }
        if (_jumpBuf > 0) {
          _vy = _jumpSpeed;
          _jumpBuf = 0;
          _slide = 0;
        }
      }
    }

    for (final o in _obstacles) {
      o.z -= dx;
    }
    for (final c in _coins) {
      c.z -= dx;
    }
    _obstacles.removeWhere((o) => o.z < -2.2);
    _coins.removeWhere((c) => c.z < -2.2 || c.taken);

    _spawnIn -= dx;
    if (_spawnIn <= 0) _spawnRow();

    _collide();
  }

  int _pick() {
    final r = _rnd.nextDouble();
    if (r < 0.25) return 0;
    if (r < 0.42) return 1;
    if (r < 0.60) return 2;
    if (r < 0.80 && _dist > 200) return 3;
    return 4;
  }

  void _spawnRow() {
    const z = _viewZ;
    final kinds = <int>[-1, -1, -1];
    final r = _rnd.nextDouble();
    if (_dist > 150 && r > 0.88) {
      // a full-width wall of logs (jump) or low gates (slide)
      final k = _rnd.nextBool() ? 1 : 3;
      kinds[0] = k;
      kinds[1] = k;
      kinds[2] = k;
    } else if (r < 0.42) {
      kinds[_rnd.nextInt(3)] = _pick();
    } else {
      final free = _rnd.nextInt(3);
      for (var i = 0; i < 3; i++) {
        if (i != free) kinds[i] = _pick();
      }
    }
    for (var i = 0; i < 3; i++) {
      if (kinds[i] >= 0) _obstacles.add(_Obs(z, i - 1, kinds[i]));
    }
    // coins
    if (_rnd.nextDouble() < 0.6) {
      final freeLanes = [
        for (var i = 0; i < 3; i++)
          if (kinds[i] < 0) i
      ];
      if (freeLanes.isNotEmpty) {
        final ln = freeLanes[_rnd.nextInt(freeLanes.length)] - 1;
        for (var k = 0; k < 6; k++) {
          _coins.add(_Coin(z - 4 + k * 1.7, ln, 0.6));
        }
      } else if (kinds[1] == 1) {
        for (var k = 0; k < 7; k++) {
          final t = k / 6;
          _coins.add(_Coin(z - 3 + k * 1.0, 0, 0.7 + sin(pi * t) * 1.3));
        }
      }
    }
    _spawnIn = 10 + _speed * 0.55 + _rnd.nextDouble() * 7;
  }

  void _collide() {
    // coins
    for (final c in _coins) {
      if (c.taken) continue;
      if (c.z > -0.7 && c.z < 0.7 &&
          (c.lane - _laneX).abs() < 0.65 &&
          (c.height - (_h + 0.9)).abs() < 1.1) {
        c.taken = true;
        _runCoins++;
        GameWallet.coins.value++;
        HapticFeedback.selectionClick();
      }
    }
    if (_protected) return;
    for (final o in _obstacles) {
      if (o.z > 0.55 || o.z < -0.55) continue;
      if ((o.lane - _laneX).abs() > 0.58) continue;
      final bool hit;
      switch (o.kind) {
        case 3:
          hit = _slide <= 0 || !_onGround;
        case 4:
          hit = true;
        default:
          hit = _h < 0.75;
      }
      if (hit) {
        _die();
        return;
      }
    }
  }

  void _die() {
    if (_score > GameWallet.best) GameWallet.best = _score;
    HapticFeedback.heavyImpact();
    setState(() => _phase = _Phase.over);
  }

  // ── actions ─────────────────────────────────────────────────────────────

  void _start() {
    _obstacles.clear();
    _coins.clear();
    _dist = 0;
    _speed = 14;
    _lane = 0;
    _laneX = 0;
    _h = 0;
    _vy = 0;
    _slide = 0;
    _slideQueued = false;
    _invuln = 0;
    _ghost = 0;
    _boost = 0;
    _jumpBuf = 0;
    _spawnIn = 40;
    _runCoins = 0;
    _revivesUsed = 0;
    _shownScore = -1;
    _phase = _Phase.running;
  }

  void _jump() {
    if (_onGround) {
      _vy = _jumpSpeed;
      _slide = 0;
      HapticFeedback.selectionClick();
    } else {
      _jumpBuf = 0.12;
    }
  }

  void _slideDown() {
    if (_onGround) {
      _slide = _slideSecs;
    } else {
      _vy = -20;
      _slideQueued = true;
    }
  }

  void _moveLane(int d) {
    final n = (_lane + d).clamp(-1, 1);
    if (n != _lane) {
      _lane = n;
      HapticFeedback.selectionClick();
    }
  }

  void _onTap() {
    switch (_phase) {
      case _Phase.ready:
        setState(_start);
      case _Phase.running:
        _jump();
      case _Phase.paused:
        setState(() => _phase = _Phase.running);
      case _Phase.over:
        break;
    }
  }

  void _onSwipe(double dx, double dy) {
    if (dx.abs() > dy.abs()) {
      _moveLane(dx > 0 ? 1 : -1);
    } else if (dy < 0) {
      _jump();
    } else {
      _slideDown();
    }
  }

  void _togglePause() {
    if (_phase == _Phase.running) {
      setState(() => _phase = _Phase.paused);
    } else if (_phase == _Phase.paused) {
      setState(() => _phase = _Phase.running);
    }
  }

  void _revive() {
    _obstacles.removeWhere((o) => o.z < 38);
    _coins.removeWhere((c) => c.z < 38);
    _spawnIn = 18;
    _h = 0;
    _vy = 0;
    _slide = 0;
    _jumpBuf = 0;
    _invuln = 2.5;
    _revivesUsed++;
    _phase = _Phase.running;
  }

  // ── payments (Naira or Dollars) ─────────────────────────────────────────

  Future<PayCurrency?> _pickCurrency(BuildContext ctx, _Price price) {
    return showDialog<PayCurrency>(
      context: ctx,
      builder: (dCtx) => SimpleDialog(
        backgroundColor: const Color(0xFF1A1250),
        title: Text('Pay with', style: _hudStyle.copyWith(fontSize: 18)),
        children: [
          for (final c in PayCurrency.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dCtx, c),
              child: Text(
                c == PayCurrency.ngn
                    ? 'Naira  (${price.show(c)})'
                    : 'Dollars  (${price.show(c)})',
                style: _hudStyle.copyWith(fontSize: 16),
              ),
            ),
        ],
      ),
    );
  }

  /// Asks for a currency, opens Paystack, then has the server confirm the
  /// payment. Returns true only once the server confirms it.
  Future<bool> _charge(
      BuildContext ctx, _Price price, String title, String key) async {
    final cur = await _pickCurrency(ctx, price);
    if (cur == null) return false;
    if (!ctx.mounted) return false;

    final ref = await payWithPaystack(
      ctx,
      amount: price.of(cur),
      currency: cur,
      title: title,
      itemKey: key,
    );
    if (ref == null) {
      if (mounted) _toast('Payment not completed');
      return false;
    }

    if (mounted) _toast('Confirming payment...');
    final ok = await SupabaseService.verifyPayment(ref, key, cur.code);
    if (!ok && mounted) {
      _toast('Could not confirm yet. It will retry next time you '
          'open the game. Ref: $ref');
    }
    return ok;
  }

  Future<void> _reviveWithPayment() async {
    if (_paying || _revivesUsed >= _maxRevives) return;
    setState(() => _paying = true);
    final ok = await _charge(context, _revivePrice, 'Revive', 'revive');
    if (!mounted) return;
    setState(() {
      _paying = false;
      if (ok) _revive();
    });
  }

  void _playAgain() => setState(_start);

  void _useGhost() {
    if (_phase != _Phase.running || Inventory.ghost <= 0 || _ghost > 0) return;
    Inventory.ghost--;
    SupabaseService.useItem('ghost').catchError((_) {
      Inventory.load();
    });
    setState(() => _ghost = _ghostSeconds);
    HapticFeedback.lightImpact();
  }

  void _useSpeed() {
    if (_phase != _Phase.running || Inventory.speed <= 0 || _boost > 0) return;
    Inventory.speed--;
    SupabaseService.useItem('speed').catchError((_) {
      Inventory.load();
    });
    setState(() => _boost = _speedSeconds);
    HapticFeedback.lightImpact();
  }

  void _toast(String m) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 2)));
  }

  // ── shop ────────────────────────────────────────────────────────────────

  Future<void> _openShop() async {
    final wasRunning = _phase == _Phase.running;
    if (wasRunning) setState(() => _phase = _Phase.paused);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          Future<void> buy(String key, String title, _Price price) async {
            final ok = await _charge(ctx, price, title, key);
            if (!mounted || !ok) return;
            await Inventory.load();
            setSheet(() {});
            setState(() {});
            _toast('$title purchased!');
          }

          return Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF1A1250), Color(0xFF0B1030)],
              ),
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 44,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text('POWER-UP SHOP',
                      style: _hudStyle.copyWith(fontSize: 22, letterSpacing: 2)),
                  const SizedBox(height: 12),
                  _ShopTile(
                    emoji: '👻',
                    name: 'Invisible Runner',
                    desc: 'Pass through blocks without dying. '
                        '$_ghostCharges uses, ${_ghostSeconds.toInt()}s each.',
                    price: _ghostPrice.label,
                    owned: 'Owned: ${Inventory.ghost}',
                    color: const Color(0xFF7E57C2),
                    onBuy: () => buy('ghost', 'Invisible Runner', _ghostPrice),
                  ),
                  _ShopTile(
                    emoji: '🥾',
                    name: 'High Boot',
                    desc: 'Jump higher - forever.',
                    price: _bootPrice.label,
                    owned: Inventory.highBoot ? 'Owned' : 'Not owned',
                    color: const Color(0xFF26A69A),
                    disabled: Inventory.highBoot,
                    onBuy: () => buy('boot', 'High Boot', _bootPrice),
                  ),
                  _ShopTile(
                    emoji: '⚡',
                    name: 'Speed Runner',
                    desc: 'Super speed + invincible. '
                        '$_speedCharges uses, ${_speedSeconds.toInt()}s each.',
                    price: _speedPrice.label,
                    owned: 'Owned: ${Inventory.speed}',
                    color: const Color(0xFFFFA000),
                    onBuy: () => buy('speed', 'Speed Runner', _speedPrice),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (mounted && wasRunning) setState(() => _phase = _Phase.paused);
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D1B3D),
      appBar: AppBar(
        title: const Text('Wild Run'),
        actions: [
          IconButton(
            tooltip: 'Shop',
            onPressed: _openShop,
            icon: const Icon(Icons.shopping_bag_rounded),
          ),
        ],
      ),
      body: ClipRect(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _onTap,
                onPanStart: (_) {
                  _swDx = 0;
                  _swDy = 0;
                  _swiped = false;
                },
                onPanUpdate: (d) {
                  if (_phase != _Phase.running || _swiped) return;
                  _swDx += d.delta.dx;
                  _swDy += d.delta.dy;
                  if (max(_swDx.abs(), _swDy.abs()) > 22) {
                    _swiped = true;
                    _onSwipe(_swDx, _swDy);
                  }
                },
                onPanEnd: (_) => _swiped = false,
                child: RepaintBoundary(
                  child: CustomPaint(painter: _ScenePainter(this)),
                ),
              ),
            ),
            _hud(),
            if (_phase == _Phase.running || _phase == _Phase.paused)
              _powerButtons(),
            if (_phase == _Phase.ready) _readyOverlay(),
            if (_phase == _Phase.paused)
              const Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: Text('Paused - tap to resume', style: _hudStyle),
                  ),
                ),
              ),
            if (_phase == _Phase.over) _overPanel(),
          ],
        ),
      ),
    );
  }

  Widget _pill(Widget child) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white24),
        ),
        child: child,
      );

  Widget _hud() {
    return Positioned(
      top: 6,
      left: 12,
      right: 4,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$_score', style: _hudStyle.copyWith(fontSize: 28)),
              Text('BEST ${max(GameWallet.best, _score)}',
                  style: _hudStyle.copyWith(fontSize: 12)),
              if (Inventory.highBoot)
                Text('🥾 High Boot', style: _hudStyle.copyWith(fontSize: 11)),
            ],
          ),
          const Spacer(),
          ValueListenableBuilder<int>(
            valueListenable: GameWallet.coins,
            builder: (_, v, _) => _pill(Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 18,
                  height: 18,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFFC107),
                    shape: BoxShape.circle,
                    border: Border.fromBorderSide(
                        BorderSide(color: Color(0xFFFFA000), width: 2)),
                  ),
                ),
                const SizedBox(width: 6),
                Text('$v', style: _hudStyle.copyWith(fontSize: 16)),
              ],
            )),
          ),
          if (_phase == _Phase.running || _phase == _Phase.paused)
            IconButton(
              onPressed: _togglePause,
              icon: Icon(
                _phase == _Phase.paused ? Icons.play_arrow : Icons.pause,
                color: Colors.white,
              ),
            )
          else
            const SizedBox(width: 12),
        ],
      ),
    );
  }

  Widget _powerBtn({
    required String emoji,
    required int count,
    required double active,
    required Color color,
    required VoidCallback onTap,
  }) {
    final on = active > 0;
    final enabled = count > 0 && !on;
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: (enabled || on) ? 1 : 0.45,
        child: Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [
              color.withValues(alpha: 0.95),
              color.withValues(alpha: 0.5),
            ]),
            border: Border.all(color: Colors.white, width: on ? 3 : 1.5),
            boxShadow: [
              BoxShadow(color: color.withValues(alpha: 0.6), blurRadius: on ? 16 : 6)
            ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(emoji, style: const TextStyle(fontSize: 24)),
              Text(on ? '${active.ceil()}s' : 'x$count',
                  style: _hudStyle.copyWith(fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _powerButtons() {
    return Positioned(
      left: 12,
      bottom: 14,
      child: Row(
        children: [
          _powerBtn(
            emoji: '👻',
            count: Inventory.ghost,
            active: _ghost,
            color: const Color(0xFF7E57C2),
            onTap: _useGhost,
          ),
          const SizedBox(width: 10),
          _powerBtn(
            emoji: '⚡',
            count: Inventory.speed,
            active: _boost,
            color: const Color(0xFFFFA000),
            onTap: _useSpeed,
          ),
        ],
      ),
    );
  }

  Widget _readyOverlay() {
    return Positioned.fill(
      child: Stack(
        children: [
          IgnorePointer(
            child: Align(
              alignment: const Alignment(0, -0.55),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('WILD RUN',
                        style: _hudStyle.copyWith(
                            fontSize: 48,
                            letterSpacing: 4,
                            color: const Color(0xFFFFE082))),
                    const SizedBox(height: 6),
                    Text('Escape the lost temple!',
                        style: _hudStyle.copyWith(fontSize: 16)),
                    const SizedBox(height: 14),
                    Text('⬅️ ➡️  Swipe to change lane',
                        style: _hudStyle.copyWith(fontSize: 14)),
                    Text('⬆️  Swipe up to JUMP',
                        style: _hudStyle.copyWith(fontSize: 14)),
                    Text('⬇️  Swipe down to SLIDE',
                        style: _hudStyle.copyWith(fontSize: 14)),
                    const SizedBox(height: 14),
                    Text('TAP TO START',
                        style: _hudStyle.copyWith(
                            fontSize: 18, color: const Color(0xFFFFD54F))),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 14,
            child: Center(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF7E57C2),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(30)),
                ),
                onPressed: _openShop,
                icon: const Icon(Icons.shopping_bag_rounded),
                label: const Text('POWER-UP SHOP',
                    style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _btn(String label, VoidCallback? onTap, {Color? color, IconData? icon}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SizedBox(
        width: double.infinity,
        height: 46,
        child: ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: color,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          onPressed: onTap,
          icon: Icon(icon ?? Icons.circle, size: icon == null ? 0 : 20),
          label: Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
      ),
    );
  }

  Widget _overPanel() {
    final canRevive = _revivesUsed < _maxRevives;
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.65),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Container(
                width: 310,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFF2A1B6B), Color(0xFF120B38)],
                  ),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: Colors.white24),
                  boxShadow: const [
                    BoxShadow(color: Colors.black54, blurRadius: 24),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('GAME OVER',
                        style: _hudStyle.copyWith(
                            fontSize: 30,
                            letterSpacing: 2,
                            color: const Color(0xFFFF5252))),
                    const SizedBox(height: 4),
                    Text('Score $_score   •   Best ${GameWallet.best}',
                        style: _hudStyle.copyWith(fontSize: 15)),
                    Text('Coins this run $_runCoins',
                        style: _hudStyle.copyWith(fontSize: 12)),
                    const SizedBox(height: 12),
                    // Shop + Play again always at the top when the player fails.
                    shopNudge(_openShop),
                    _btn('Play again (free)',
                        () => supportThen(context, _playAgain),
                        color: const Color(0xFF1565C0), icon: Icons.replay),
                    if (canRevive)
                      _btn(
                        _paying
                            ? 'Processing...'
                            : 'Revive  (${_revivePrice.label})',
                        _paying ? null : _reviveWithPayment,
                        color: const Color(0xFF2E7D32),
                        icon: Icons.favorite,
                      )
                    else
                      Text('No revives left this run',
                          style: _hudStyle.copyWith(fontSize: 13)),
                    const SupportUsButton(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ShopTile extends StatelessWidget {
  const _ShopTile({
    required this.emoji,
    required this.name,
    required this.desc,
    required this.price,
    required this.owned,
    required this.color,
    required this.onBuy,
    this.disabled = false,
  });
  final String emoji, name, desc, price, owned;
  final Color color;
  final VoidCallback onBuy;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(colors: [
          color.withValues(alpha: 0.55),
          color.withValues(alpha: 0.18),
        ]),
        border: Border.all(color: color.withValues(alpha: 0.9)),
      ),
      child: Row(
        children: [
          Text(emoji, style: const TextStyle(fontSize: 34)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: _hudStyle.copyWith(fontSize: 16)),
                const SizedBox(height: 2),
                Text(desc,
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 2),
                Text(owned,
                    style: const TextStyle(
                        color: Color(0xFFFFE082),
                        fontSize: 12,
                        fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: disabled ? null : onBuy,
                child: Text(disabled ? 'OWNED' : price,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontWeight: FontWeight.w900, fontSize: 12)),
              ),
              const SizedBox(height: 6),
              // "Support us" beside every item -> opens the Adsterra ad.
              const SupportAdButton(),
            ],
          ),
        ],
      ),
    );
  }
}

// ───────────────────────── painter (pseudo-3D) ─────────────────────────

class _ScenePainter extends CustomPainter {
  _ScenePainter(this.g) : super(repaint: g._frame);
  final _AdventureRunGameState g;

  double W = 0, H = 0, hor = 0, py = 0, cx = 0, lanePx = 0, curveAmt = 0;
  late _Pal pal;
  double night = 0;
  double _fogK = 0;

  static final List<Offset> _stars = () {
    final r = Random(7);
    return List.generate(46, (_) => Offset(r.nextDouble(), r.nextDouble() * 0.9));
  }();

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;

  // ── projection ──
  double _s(double z) => _camD / (_camD + z);
  double _gy(double s) => hor + (py - hor) * s;
  double _sh(double s) =>
      curveAmt * pow((1 - s).clamp(0.0, 1.0), 1.6).toDouble();
  double _gx(double lane, double s) => cx + _sh(s) + lane * lanePx * s;
  Color _fc(Color c) => Color.lerp(c, pal.fog, _fogK)!;
  void _setFog(double s) {
    _fogK = (pow((1 - s).clamp(0.0, 1.0), 1.2).toDouble() * 0.9)
        .clamp(0.0, 0.9)
        .toDouble();
  }

  static double _hash(int n) {
    final x = sin(n * 12.9898 + 4.1414) * 43758.5453;
    return x - x.floorToDouble();
  }

  @override
  void paint(Canvas canvas, Size size) {
    W = size.width;
    H = size.height;
    hor = H * 0.33;
    py = H * 0.80;
    cx = W / 2;
    lanePx = min(W * 0.25, H * 0.16);

    final d = g._dist;
    final p = (d / 1800) % 3.0;
    final i = p.floor() % 3;
    final t = p - p.floor();
    final t2 = ((t - 0.65) / 0.35).clamp(0.0, 1.0).toDouble();
    pal = _Pal.lerp(_pals[i], _pals[(i + 1) % 3], t2);
    night = i == 0 ? 0.0 : (i == 1 ? t2 : 1 - t2);
    curveAmt = (sin(d * 0.0011) * 0.6 + sin(d * 0.0029 + 1.3) * 0.4) * W * 0.42;
    _fogK = 0;

    _sky(canvas);
    _distant(canvas);
    _ground(canvas);
    _road(canvas);

    // everything with depth, sorted far -> near
    final items = <_Dr>[];
    _collectTrees(canvas, items);
    for (final o in g._obstacles) {
      if (o.z < -1.8 || o.z > _viewZ + 2) continue;
      items.add(_Dr(o.z, () => _obs(canvas, o)));
    }
    for (final c in g._coins) {
      if (c.taken || c.z < -1.8 || c.z > _viewZ + 2) continue;
      items.add(_Dr(c.z, () => _coinAt(canvas, c)));
    }
    items.add(_Dr(0.0, () => _player(canvas)));
    items.sort((a, b) => b.z.compareTo(a.z));
    for (final it in items) {
      it.f();
    }

    _atmosphere(canvas);
  }

  // ── sky & far scenery ─────────────────────────────────────────────────

  void _sky(Canvas canvas) {
    final sky = Rect.fromLTWH(0, 0, W, hor + 4);
    canvas.drawRect(
      sky,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [pal.skyT, pal.skyB],
        ).createShader(sky),
    );
    if (night > 0.02) {
      for (var k = 0; k < _stars.length; k++) {
        final tw = 0.5 + 0.5 * sin(g._anim * 2 + k);
        canvas.drawCircle(
          Offset(_stars[k].dx * W, _stars[k].dy * hor),
          k % 3 == 0 ? 1.7 : 1.1,
          Paint()..color = Colors.white.withValues(alpha: night * tw),
        );
      }
    }
    final sunA = (1 - night).clamp(0.0, 1.0).toDouble();
    final sc = Offset(W * 0.72 + curveAmt * 0.05, hor * 0.5 + night * 14);
    canvas.drawCircle(
        sc,
        hor * 0.2,
        Paint()
          ..shader = RadialGradient(colors: [
            const Color(0xFFFFF3B0).withValues(alpha: 0.55 * sunA),
            const Color(0xFFFFF3B0).withValues(alpha: 0),
          ]).createShader(Rect.fromCircle(center: sc, radius: hor * 0.2)));
    canvas.drawCircle(sc, hor * 0.07,
        Paint()..color = const Color(0xFFFFD54F).withValues(alpha: sunA));
    if (night > 0.02) {
      canvas.drawCircle(sc, hor * 0.06,
          Paint()..color = const Color(0xFFF5F5DC).withValues(alpha: night));
      final cr = Paint()..color = const Color(0xFFD7D7B8).withValues(alpha: night);
      canvas.drawCircle(sc.translate(-hor * 0.02, -hor * 0.012), hor * 0.012, cr);
      canvas.drawCircle(sc.translate(hor * 0.02, hor * 0.02), hor * 0.009, cr);
    }
    final cloud = Colors.white.withValues(alpha: 0.85 - 0.6 * night);
    final span = W + 200;
    for (var k = 0; k < 4; k++) {
      final x = ((k * W * 0.42 - g._anim * 5 - curveAmt * 0.1) % span + span) % span - 100;
      final y = hor * (0.16 + 0.17 * ((k * 37) % 3));
      _cloud(canvas, Offset(x, y), 0.9 + (k % 3) * 0.3, cloud);
    }
  }

  void _cloud(Canvas c, Offset o, double sc, Color col) {
    final pnt = Paint()..color = col;
    c.drawOval(Rect.fromCenter(center: o, width: 60 * sc, height: 20 * sc), pnt);
    c.drawOval(
        Rect.fromCenter(center: o.translate(-15 * sc, -7 * sc), width: 32 * sc, height: 22 * sc), pnt);
    c.drawOval(
        Rect.fromCenter(center: o.translate(12 * sc, -9 * sc), width: 36 * sc, height: 26 * sc), pnt);
  }

  void _ridge(Canvas c, double base, double amp, double off, double f1,
      double f2, Color col) {
    final path = Path()..moveTo(0, base + 4);
    for (double x = 0; x <= W + 8; x += 8) {
      final y = base -
          (sin((x + off) * f1) * amp * 0.6 +
              sin((x + off) * f2 + 1) * amp * 0.4 +
              amp * 0.6);
      path.lineTo(x, y);
    }
    path
      ..lineTo(W + 8, base + 4)
      ..close();
    c.drawPath(path, Paint()..color = col);
  }

  void _distant(Canvas canvas) {
    _ridge(canvas, hor + 2, hor * 0.34, curveAmt * 0.12, 0.011, 0.029,
        Color.lerp(pal.leaf1, pal.fog, 0.72)!);
    // temple silhouette at the vanishing point
    final tx = cx + _sh(0.1);
    final tc = Color.lerp(pal.leaf1, pal.fog, 0.55)!;
    final tp = Paint()..color = tc;
    var tw = W * 0.34;
    var ty = hor + 2;
    final th = hor * 0.055;
    for (var k = 0; k < 5; k++) {
      canvas.drawRect(Rect.fromLTWH(tx - tw / 2, ty - th, tw, th), tp);
      ty -= th;
      tw *= 0.78;
    }
    canvas.drawRect(Rect.fromLTWH(tx - tw * 0.4, ty - th * 1.4, tw * 0.8, th * 1.4), tp);
    canvas.drawPath(
        Path()
          ..moveTo(tx - tw * 0.5, ty - th * 1.4)
          ..lineTo(tx, ty - th * 2.6)
          ..lineTo(tx + tw * 0.5, ty - th * 1.4)
          ..close(),
        tp);
    _ridge(canvas, hor + 4, hor * 0.2, curveAmt * 0.3 + 90, 0.017, 0.043,
        Color.lerp(pal.leaf1, pal.fog, 0.5)!);
  }

  void _ground(Canvas canvas) {
    final r = Rect.fromLTWH(0, hor, W, H - hor);
    canvas.drawRect(
      r,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(pal.grassF, pal.fog, 0.55)!, pal.grass],
        ).createShader(r),
    );
    // far jungle line
    final jc = Color.lerp(pal.leaf1, pal.fog, 0.6)!;
    for (double x = -10; x < W + 14; x += 12) {
      final rad = 9 + _hash((x ~/ 12) + 500) * 14;
      canvas.drawCircle(Offset(x, hor + 3), rad, Paint()..color = jc);
    }
  }

  // ── the temple path ───────────────────────────────────────────────────

  void _road(Canvas canvas) {
    const bandL = 2.0;
    const half = 1.75;
    final phase = g._dist % bandL;
    final base = (g._dist / bandL).floor();
    final nB = (_viewZ / bandL).ceil() + 1;
    for (var k = nB; k >= -1; k--) {
      final zN = k * bandL - phase;
      final zF = zN + bandL;
      final sN = _s(zN), sF = _s(zF);
      final yN = _gy(sN), yF = _gy(sF);
      _setFog(sF);
      final id = base + k;
      final even = id.isEven;

      Path quad(double a, double b) => Path()
        ..moveTo(_gx(a, sF), yF)
        ..lineTo(_gx(b, sF), yF)
        ..lineTo(_gx(b, sN), yN)
        ..lineTo(_gx(a, sN), yN)
        ..close();

      // curbs (stone border)
      final curbC = _fc(even ? pal.curb : Color.lerp(pal.curb, Colors.black, 0.18)!);
      canvas.drawPath(quad(-half - 0.4, -half), Paint()..color = curbC);
      canvas.drawPath(quad(half, half + 0.4), Paint()..color = curbC);
      // path
      canvas.drawPath(quad(-half, half),
          Paint()..color = _fc(even ? pal.roadA : pal.roadB));

      // cracks / grout
      final lw = max(0.7, 2.2 * sN);
      canvas.drawLine(
          Offset(_gx(-half, sN), yN),
          Offset(_gx(half, sN), yN),
          Paint()
            ..color = Colors.black.withValues(alpha: 0.16)
            ..strokeWidth = lw);
      final hh = _hash(id * 3 + 1);
      if (hh > 0.45) {
        final lane = (_hash(id * 5 + 2) * 2 - 1) * 1.2;
        canvas.drawLine(
            Offset(_gx(lane, sN), yN),
            Offset(_gx(lane + 0.5 * (hh - 0.7), (sN + sF) / 2), (yN + yF) / 2),
            Paint()
              ..color = Colors.black.withValues(alpha: 0.2)
              ..strokeWidth = lw * 0.8);
      }
      // lane lines
      final lp = Paint()
        ..color = Colors.black.withValues(alpha: 0.10)
        ..strokeWidth = max(0.6, 1.6 * sN);
      for (final ln in [-0.5, 0.5]) {
        canvas.drawLine(Offset(_gx(ln, sN), yN), Offset(_gx(ln, sF), yF), lp);
      }
    }
  }

  // ── trees, torches ────────────────────────────────────────────────────

  void _collectTrees(Canvas canvas, List<_Dr> items) {
    const sp = 3.0;
    final base = (g._dist / sp).floor();
    final ph = g._dist % sp;
    final n = (_viewZ / sp).ceil() + 2;
    for (var k = 0; k < n; k++) {
      final z = k * sp - ph;
      if (z < -1.2) continue;
      final idx = base + k;
      for (var side = -1; side <= 1; side += 2) {
        final seed = idx * 2 + (side > 0 ? 1 : 0);
        final r1 = _hash(seed * 7 + 3);
        if (r1 > 0.1) {
          final off = 2.55 + r1 * 2.1;
          final type = (_hash(seed * 11 + 5) * 3).floor();
          final tall = 3.0 + _hash(seed * 13 + 7) * 2.6;
          final zz = z;
          final sd = side;
          items.add(_Dr(zz, () => _treeAt(canvas, zz, sd * off, type, tall, r1)));
        }
        // second, deeper row
        final r2 = _hash(seed * 17 + 9);
        if (r2 > 0.35) {
          final off = 6.0 + r2 * 4.5;
          final type = (_hash(seed * 19 + 1) * 3).floor();
          final tall = 3.6 + _hash(seed * 23 + 2) * 2.8;
          final zz = z + sp * 0.5;
          final sd = side;
          items.add(_Dr(zz, () => _treeAt(canvas, zz, sd * off, type, tall, r2)));
        }
        // torch posts
        if (idx % 4 == 0) {
          final zz = z;
          final sd = side;
          items.add(_Dr(zz, () => _torchAt(canvas, zz, sd * 2.4)));
        }
      }
    }
  }

  void _treeAt(Canvas c, double z, double lane, int type, double hu, double r) {
    if (z < -1.2) return;
    final s = _s(z);
    _setFog(s);
    final x = _gx(lane, s), y = _gy(s), u = lanePx * s;
    // ground shadow
    c.drawOval(
        Rect.fromCenter(center: Offset(x, y), width: u * 1.6, height: u * 0.4),
        Paint()..color = Colors.black.withValues(alpha: 0.18));
    switch (type) {
      case 0:
        _broadleaf(c, x, y, u, hu, r);
      case 1:
        _conifer(c, x, y, u, hu, r);
      default:
        _palm(c, x, y, u, hu, r);
    }
  }

  void _broadleaf(Canvas c, double x, double y, double u, double hu, double r) {
    final th = hu * u;
    final tw = 0.3 * u;
    final trunk = Path()
      ..moveTo(x - tw * 0.8, y)
      ..quadraticBezierTo(x - tw * 0.4, y - th * 0.2, x - tw * 0.35, y - th * 0.58)
      ..lineTo(x + tw * 0.35, y - th * 0.58)
      ..quadraticBezierTo(x + tw * 0.4, y - th * 0.2, x + tw * 0.8, y)
      ..close();
    c.drawPath(trunk, Paint()..color = _fc(pal.trunk));
    c.drawPath(
        Path()
          ..moveTo(x + tw * 0.1, y)
          ..lineTo(x + tw * 0.1, y - th * 0.58)
          ..lineTo(x + tw * 0.35, y - th * 0.58)
          ..quadraticBezierTo(x + tw * 0.4, y - th * 0.2, x + tw * 0.8, y)
          ..close(),
        Paint()..color = _fc(Color.lerp(pal.trunk, Colors.black, 0.35)!));
    final dark = _fc(Color.lerp(pal.leaf1, const Color(0xFF0B2E12), 0.2)!);
    final mid = _fc(Color.lerp(pal.leaf1, pal.leaf2, 0.5)!);
    final light = _fc(Color.lerp(pal.leaf2, const Color(0xFFC0CA33), r * 0.3)!);
    final cy = y - th * 0.68;
    final R = th * 0.3;
    void blob(double dx, double dy, double rad, Color col) =>
        c.drawCircle(Offset(x + dx * R, cy + dy * R), rad * R, Paint()..color = col);
    blob(-0.75, 0.25, 0.85, dark);
    blob(0.75, 0.3, 0.8, dark);
    blob(0, -0.3, 1.05, mid);
    blob(-0.4, -0.6, 0.7, light);
    blob(0.45, -0.65, 0.6, light);
    blob(0.1, -0.95, 0.45, light);
  }

  void _conifer(Canvas c, double x, double y, double u, double hu, double r) {
    final th = hu * u;
    c.drawRect(Rect.fromLTWH(x - 0.1 * u, y - th * 0.2, 0.2 * u, th * 0.2),
        Paint()..color = _fc(pal.trunk));
    for (var j = 0; j < 4; j++) {
      final t = j / 3;
      final y0 = y - th * (0.12 + j * 0.2);
      final half = th * (0.27 - j * 0.045);
      final col = _fc(Color.lerp(pal.leaf1, pal.leaf2, t * 0.8)!);
      c.drawPath(
          Path()
            ..moveTo(x - half, y0)
            ..lineTo(x, y0 - th * 0.34)
            ..lineTo(x + half, y0)
            ..close(),
          Paint()..color = col);
      c.drawPath(
          Path()
            ..moveTo(x + half * 0.1, y0)
            ..lineTo(x, y0 - th * 0.34)
            ..lineTo(x + half, y0)
            ..close(),
          Paint()..color = Colors.black.withValues(alpha: 0.12));
    }
  }

  void _palm(Canvas c, double x, double y, double u, double hu, double r) {
    final th = hu * u;
    final lean = (r - 0.5) * th * 0.35;
    final top = Offset(x + lean, y - th * 0.82);
    final tw = 0.18 * u;
    c.drawPath(
        Path()
          ..moveTo(x - tw, y)
          ..quadraticBezierTo(x + lean * 0.2, y - th * 0.4, top.dx - tw * 0.5, top.dy)
          ..lineTo(top.dx + tw * 0.5, top.dy)
          ..quadraticBezierTo(x + lean * 0.2 + tw, y - th * 0.4, x + tw, y)
          ..close(),
        Paint()..color = _fc(Color.lerp(pal.trunk, const Color(0xFF8D6E63), 0.4)!));
    final leaf = _fc(pal.leaf2);
    final leafD = _fc(pal.leaf1);
    final sway = sin(g._anim * 1.5 + r * 6) * 0.04 * th;
    for (var f = 0; f < 8; f++) {
      final a = f / 8 * 2 * pi;
      final len = th * 0.42;
      final tip = top + Offset(cos(a) * len + sway, sin(a) * len * 0.35 + len * 0.28);
      final mid = top + Offset(cos(a) * len * 0.55, sin(a) * len * 0.2 - len * 0.18);
      final p = Path()
        ..moveTo(top.dx, top.dy)
        ..quadraticBezierTo(mid.dx, mid.dy - len * 0.1, tip.dx, tip.dy)
        ..quadraticBezierTo(mid.dx, mid.dy + len * 0.18, top.dx, top.dy)
        ..close();
      c.drawPath(p, Paint()..color = f.isEven ? leaf : leafD);
    }
    c.drawCircle(top, 0.12 * u, Paint()..color = _fc(const Color(0xFF6D4C2F)));
  }

  void _torchAt(Canvas c, double z, double lane) {
    if (z < -1.2) return;
    final s = _s(z);
    _setFog(s);
    final x = _gx(lane, s), y = _gy(s), u = lanePx * s;
    final w = 0.34 * u, h = 1.25 * u;
    final body = Rect.fromLTWH(x - w / 2, y - h, w, h);
    c.drawRect(
        body,
        Paint()
          ..shader = LinearGradient(colors: [
            _fc(const Color(0xFF8C8980)),
            _fc(const Color(0xFF5F5C55)),
          ]).createShader(body));
    c.drawRect(Rect.fromLTWH(x - w * 0.75, y - h - 0.1 * u, w * 1.5, 0.12 * u),
        Paint()..color = _fc(const Color(0xFF6E6B63)));
    final fy = y - h - 0.12 * u;
    final glowR = u * (0.9 + night * 0.9);
    final gc = Offset(x, fy - 0.2 * u);
    c.drawCircle(
        gc,
        glowR,
        Paint()
          ..shader = RadialGradient(colors: [
            const Color(0xFFFFB300).withValues(alpha: 0.35 + 0.3 * night),
            const Color(0xFFFFB300).withValues(alpha: 0),
          ]).createShader(Rect.fromCircle(center: gc, radius: glowR)));
    _flame(c, x, fy, 0.5 * u, 0.28 * u, 0);
  }

  void _flame(Canvas c, double bx, double by, double fh, double fw, double seed) {
    final t = g._anim * 9 + seed;
    final h1 = fh * (0.85 + 0.15 * sin(t));
    final sway = sin(t * 0.8) * fw * 0.3;
    Path fl(double hh, double ww) => Path()
      ..moveTo(bx - ww, by)
      ..quadraticBezierTo(bx - ww * 0.9, by - hh * 0.5, bx + sway, by - hh)
      ..quadraticBezierTo(bx + ww * 0.9, by - hh * 0.45, bx + ww, by)
      ..close();
    c.drawPath(fl(h1, fw), Paint()..color = const Color(0xFFFF6D00));
    c.drawPath(fl(h1 * 0.72, fw * 0.66), Paint()..color = const Color(0xFFFFC400));
    c.drawPath(fl(h1 * 0.4, fw * 0.34), Paint()..color = const Color(0xFFFFF59D));
  }

  // ── obstacles ─────────────────────────────────────────────────────────

  void _shadow(Canvas c, double x, double y, double w, double u) {
    c.drawOval(Rect.fromCenter(center: Offset(x, y), width: w, height: u * 0.24),
        Paint()..color = Colors.black.withValues(alpha: 0.28));
  }

  void _obs(Canvas c, _Obs o) {
    final s = _s(o.z);
    _setFog(s);
    final x = _gx(o.lane.toDouble(), s), y = _gy(s), u = lanePx * s;
    switch (o.kind) {
      case 0:
        _block(c, x, y, u);
      case 1:
        _log(c, x, y, u);
      case 2:
        _fire(c, x, y, u);
      case 3:
        _gate(c, x, y, u);
      default:
        _pillar(c, x, y, u);
    }
  }

  void _block(Canvas c, double x, double y, double u) {
    final w = 0.86 * u, h = 0.82 * u, d = 0.34 * u;
    _shadow(c, x, y, w * 1.25, u);
    final front = Rect.fromLTWH(x - w / 2, y - h, w, h);
    c.drawRect(
        front,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_fc(const Color(0xFF9E9B8E)), _fc(const Color(0xFF6B685F))],
          ).createShader(front));
    final top = Path()
      ..moveTo(front.left, front.top)
      ..lineTo(front.left + d * 0.35, front.top - d)
      ..lineTo(front.right - d * 0.35, front.top - d)
      ..lineTo(front.right, front.top)
      ..close();
    c.drawPath(top, Paint()..color = _fc(const Color(0xFFBDBAAC)));
    // moss
    final moss = Paint()..color = _fc(const Color(0xFF4F8F3A));
    c.drawOval(
        Rect.fromCenter(center: Offset(x - w * 0.15, front.top - d * 0.5), width: w * 0.55, height: d * 0.55),
        moss);
    c.drawOval(
        Rect.fromCenter(center: Offset(x + w * 0.3, front.top + h * 0.06), width: w * 0.3, height: h * 0.14),
        moss);
    // brick lines
    final ln = Paint()
      ..color = Colors.black.withValues(alpha: 0.3)
      ..strokeWidth = max(0.8, u * 0.022);
    for (var r = 1; r <= 2; r++) {
      final yy = front.top + h * r / 3;
      c.drawLine(Offset(front.left, yy), Offset(front.right, yy), ln);
      final off = r.isOdd ? 0.3 : 0.65;
      c.drawLine(Offset(front.left + w * off, yy - h / 3), Offset(front.left + w * off, yy), ln);
    }
    // carved glyph
    final gc = Offset(x, front.top + h * 0.5);
    final gp = Paint()
      ..color = _fc(const Color(0xFF3F3D37))
      ..style = PaintingStyle.stroke
      ..strokeWidth = max(0.8, u * 0.04);
    c.drawCircle(gc, h * 0.2, gp);
    c.drawLine(gc.translate(-h * 0.2, 0), gc.translate(h * 0.2, 0), gp);
    c.drawLine(gc.translate(0, -h * 0.2), gc.translate(0, h * 0.2), gp);
    c.drawRect(
        front,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = max(0.8, u * 0.025));
  }

  void _log(Canvas c, double x, double y, double u) {
    final w = 0.98 * u, h = 0.7 * u;
    _shadow(c, x, y, w * 1.1, u);
    final body = RRect.fromRectAndRadius(
        Rect.fromLTWH(x - w / 2, y - h, w, h), Radius.circular(h * 0.45));
    c.drawRRect(
        body,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              _fc(const Color(0xFF9A6C45)),
              _fc(const Color(0xFF6B4528)),
              _fc(const Color(0xFF4A2D18)),
            ],
          ).createShader(body.outerRect));
    final bark = Paint()
      ..color = Colors.black.withValues(alpha: 0.25)
      ..strokeWidth = max(0.8, u * 0.02)
      ..style = PaintingStyle.stroke;
    for (var r = 1; r <= 3; r++) {
      final yy = y - h + h * r / 4;
      final p = Path()..moveTo(x - w * 0.46, yy);
      for (var k = 1; k <= 6; k++) {
        p.lineTo(x - w * 0.46 + w * 0.92 * k / 6, yy + sin(k * 1.7 + r) * h * 0.03);
      }
      c.drawPath(p, bark);
    }
    // broken ends
    final end = Paint()..color = _fc(const Color(0xFFD2A878));
    c.drawOval(Rect.fromCenter(center: Offset(x - w / 2 + 0.02 * u, y - h / 2), width: 0.12 * u, height: h * 0.8), end);
    c.drawOval(Rect.fromCenter(center: Offset(x + w / 2 - 0.02 * u, y - h / 2), width: 0.12 * u, height: h * 0.8), end);
    // moss + vines
    final moss = Paint()..color = _fc(const Color(0xFF4F8F3A));
    c.drawOval(Rect.fromCenter(center: Offset(x - w * 0.2, y - h * 0.9), width: w * 0.4, height: h * 0.25), moss);
    c.drawOval(Rect.fromCenter(center: Offset(x + w * 0.25, y - h * 0.95), width: w * 0.25, height: h * 0.2), moss);
    c.drawLine(Offset(x + w * 0.1, y - h), Offset(x + w * 0.14, y - h * 0.55),
        Paint()
          ..color = _fc(const Color(0xFF2E7D32))
          ..strokeWidth = max(1, u * 0.04)
          ..strokeCap = StrokeCap.round);
  }

  void _fire(Canvas c, double x, double y, double u) {
    _shadow(c, x, y, 0.9 * u, u);
    final gc = Offset(x, y - 0.5 * u);
    final gr = u * 1.1;
    c.drawCircle(
        gc,
        gr,
        Paint()
          ..shader = RadialGradient(colors: [
            const Color(0xFFFF6D00).withValues(alpha: 0.45),
            const Color(0xFFFF6D00).withValues(alpha: 0),
          ]).createShader(Rect.fromCircle(center: gc, radius: gr)));
    // stone bowl
    final bowl = Path()
      ..moveTo(x - 0.38 * u, y - 0.3 * u)
      ..lineTo(x + 0.38 * u, y - 0.3 * u)
      ..lineTo(x + 0.26 * u, y)
      ..lineTo(x - 0.26 * u, y)
      ..close();
    c.drawPath(bowl, Paint()..color = _fc(const Color(0xFF6B685F)));
    c.drawPath(
        Path()
          ..moveTo(x + 0.05 * u, y - 0.3 * u)
          ..lineTo(x + 0.38 * u, y - 0.3 * u)
          ..lineTo(x + 0.26 * u, y)
          ..lineTo(x + 0.05 * u, y)
          ..close(),
        Paint()..color = Colors.black.withValues(alpha: 0.2));
    c.drawOval(Rect.fromCenter(center: Offset(x, y - 0.3 * u), width: 0.78 * u, height: 0.14 * u),
        Paint()..color = _fc(const Color(0xFF3B3934)));
    // flames
    _flame(c, x - 0.17 * u, y - 0.3 * u, 0.62 * u, 0.16 * u, 0);
    _flame(c, x + 0.17 * u, y - 0.3 * u, 0.58 * u, 0.16 * u, 2);
    _flame(c, x, y - 0.3 * u, 0.85 * u, 0.22 * u, 4);
  }

  void _gate(Canvas c, double x, double y, double u) {
    final pw = 0.2 * u;
    final top = 1.6 * u;
    _shadow(c, x, y, 1.2 * u, u);
    final stone = _fc(const Color(0xFF7D7A70));
    final stoneD = _fc(const Color(0xFF55524A));
    for (final sd in [-1.0, 1.0]) {
      final px = x + sd * 0.5 * u - pw / 2;
      final r = Rect.fromLTWH(px, y - top, pw, top);
      c.drawRect(
          r,
          Paint()
            ..shader = LinearGradient(colors: [stone, stoneD]).createShader(r));
      // moss on post
      c.drawRect(Rect.fromLTWH(px, y - top * 0.35, pw, top * 0.08),
          Paint()..color = _fc(const Color(0xFF4F8F3A)));
    }
    // lintel (heavy slab - SLIDE under it)
    final lintel = Rect.fromLTRB(x - 0.64 * u, y - top, x + 0.64 * u, y - 0.72 * u);
    c.drawRect(
        lintel,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_fc(const Color(0xFF9A978B)), _fc(const Color(0xFF5E5B52))],
          ).createShader(lintel));
    c.drawRect(
        lintel,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.4)
          ..style = PaintingStyle.stroke
          ..strokeWidth = max(0.8, u * 0.03));
    // carved band
    final band = Paint()
      ..color = _fc(const Color(0xFF3F3D37))
      ..strokeWidth = max(0.8, u * 0.03);
    final by = lintel.top + lintel.height * 0.5;
    for (var k = 0; k < 6; k++) {
      final bx = lintel.left + lintel.width * (0.1 + k * 0.16);
      c.drawLine(Offset(bx, by - u * 0.07), Offset(bx + u * 0.08, by + u * 0.07), band);
    }
    // red gem
    c.drawCircle(Offset(x, by), u * 0.07, Paint()..color = const Color(0xFFE53935));
    // hanging vines
    final vine = Paint()
      ..color = _fc(const Color(0xFF2E7D32))
      ..strokeWidth = max(1, u * 0.035)
      ..strokeCap = StrokeCap.round;
    for (final vx in [-0.38, -0.1, 0.22, 0.4]) {
      final len = (0.1 + _hash((vx * 100).toInt() + 40) * 0.2) * u;
      c.drawLine(Offset(x + vx * u, lintel.bottom), Offset(x + vx * u + 0.02 * u, lintel.bottom + len), vine);
    }
  }

  void _pillar(Canvas c, double x, double y, double u) {
    final w = 0.78 * u, h = 2.5 * u;
    _shadow(c, x, y, w * 1.4, u);
    // base
    c.drawRect(Rect.fromLTWH(x - w * 0.62, y - 0.22 * u, w * 1.24, 0.22 * u),
        Paint()..color = _fc(const Color(0xFF4A4741)));
    final body = Rect.fromLTWH(x - w / 2, y - h, w, h - 0.2 * u);
    c.drawRect(
        body,
        Paint()
          ..shader = LinearGradient(
            colors: [
              _fc(const Color(0xFF6B675F)),
              _fc(const Color(0xFF4B4842)),
              _fc(const Color(0xFF3A3834)),
            ],
          ).createShader(body));
    final ln = Paint()
      ..color = Colors.black.withValues(alpha: 0.35)
      ..strokeWidth = max(0.8, u * 0.025);
    for (var k = 1; k < 5; k++) {
      final yy = body.top + body.height * k / 5;
      c.drawLine(Offset(body.left, yy), Offset(body.right, yy), ln);
    }
    // carved face
    final fy = body.top + body.height * 0.3;
    final eye = Paint()..color = _fc(const Color(0xFFFFB300));
    c.drawRect(Rect.fromCenter(center: Offset(x - w * 0.2, fy), width: w * 0.2, height: u * 0.1), eye);
    c.drawRect(Rect.fromCenter(center: Offset(x + w * 0.2, fy), width: w * 0.2, height: u * 0.1), eye);
    final carve = Paint()
      ..color = _fc(const Color(0xFF26241F))
      ..strokeWidth = max(1, u * 0.05)
      ..strokeCap = StrokeCap.round;
    c.drawLine(Offset(x, fy), Offset(x, fy + u * 0.22), carve);
    c.drawRect(Rect.fromCenter(center: Offset(x, fy + u * 0.42), width: w * 0.5, height: u * 0.14),
        Paint()..color = _fc(const Color(0xFF26241F)));
    for (var k = 0; k < 4; k++) {
      c.drawLine(Offset(x - w * 0.18 + k * w * 0.12, fy + u * 0.36),
          Offset(x - w * 0.18 + k * w * 0.12, fy + u * 0.48), ln);
    }
    // cap
    c.drawRect(Rect.fromLTWH(x - w * 0.62, y - h - 0.02 * u, w * 1.24, 0.2 * u),
        Paint()..color = _fc(const Color(0xFF5A5750)));
    c.drawOval(Rect.fromCenter(center: Offset(x, y - h - 0.02 * u), width: w * 1.1, height: u * 0.12),
        Paint()..color = _fc(const Color(0xFF7A766C)));
    // moss strip
    c.drawRect(Rect.fromLTWH(x - w / 2, y - h * 0.4, w * 0.35, h * 0.1),
        Paint()..color = _fc(const Color(0xFF4F8F3A)));
  }

  void _coinAt(Canvas c, _Coin k) {
    final s = _s(k.z);
    _setFog(s);
    final x = _gx(k.lane.toDouble(), s);
    final y = _gy(s) - k.height * lanePx * s;
    final u = lanePx * s;
    final r = 0.2 * u;
    final sx = cos(g._anim * 5 + k.z * 0.7).abs().clamp(0.25, 1.0).toDouble();
    c.drawCircle(Offset(x, y), r * 1.7,
        Paint()..color = const Color(0xFFFFD54F).withValues(alpha: 0.18));
    c.drawOval(Rect.fromCenter(center: Offset(x, y), width: r * 2 * sx, height: r * 2),
        Paint()..color = _fc(const Color(0xFFFFB300)));
    c.drawOval(
        Rect.fromCenter(center: Offset(x, y), width: (r * 2 - 0.1 * u) * sx, height: r * 2 - 0.1 * u),
        Paint()..color = _fc(const Color(0xFFFFD54F)));
    if (sx > 0.55) {
      c.drawLine(
        Offset(x, y - r * 0.45),
        Offset(x, y + r * 0.45),
        Paint()
          ..color = _fc(const Color(0xFFFFB300))
          ..strokeWidth = max(1, u * 0.05)
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  // ── atmosphere ────────────────────────────────────────────────────────

  void _atmosphere(Canvas canvas) {
    final fr = Rect.fromLTWH(0, hor - H * 0.09, W, H * 0.24);
    canvas.drawRect(
      fr,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            pal.fog.withValues(alpha: 0),
            pal.fog.withValues(alpha: 0.55),
            pal.fog.withValues(alpha: 0),
          ],
          stops: const [0, 0.45, 1],
        ).createShader(fr),
    );
    // speed lines when boosting
    if (g._boost > 0) {
      final o = Offset(cx + _sh(0.1), hor);
      final lp = Paint()
        ..color = Colors.white.withValues(alpha: 0.28)
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      for (var k = 0; k < 18; k++) {
        final a = pi * (0.05 + 0.9 * k / 17);
        final t = (g._anim * 2.2 + k * 0.37) % 1.0;
        final r0 = H * (0.18 + 0.7 * t);
        final r1 = r0 + H * 0.12;
        canvas.drawLine(o + Offset(cos(a) * r0 * 1.2, sin(a) * r0),
            o + Offset(cos(a) * r1 * 1.2, sin(a) * r1), lp);
      }
    }
    // vignette
    final rect = Rect.fromLTWH(0, 0, W, H);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          center: Alignment.center,
          radius: 0.95,
          colors: [
            Colors.transparent,
            Colors.black.withValues(alpha: 0.22 + 0.22 * night),
          ],
          stops: const [0.55, 1.0],
        ).createShader(rect),
    );
  }

  // ── the explorer (seen from behind) ──────────────────────────────────

  void _player(Canvas c) {
    final ghost = g._ghost > 0;
    final boost = g._boost > 0;
    if (g._invuln > 0 && !ghost && !boost && (g._anim * 10).floor() % 2 == 0) {
      return;
    }
    _fogK = 0;
    final dead = g._phase == _Phase.over;
    final run = g._phase == _Phase.running;
    final air = g._h > 0.05;
    final sliding = g._slide > 0 && !air;
    final u = _runnerH * lanePx / 100;
    final gx = cx + g._laneX * lanePx;
    final feetY = py - g._h * lanePx;
    final ph = g._anim * 13 * (boost ? 1.4 : 1.0);

    // ground shadow
    final sh = (1 - (g._h / 2.4).clamp(0.0, 1.0).toDouble() * 0.5);
    c.drawOval(
        Rect.fromCenter(center: Offset(gx, py + 2), width: 36 * u * sh, height: 9 * u * sh),
        Paint()..color = Colors.black.withValues(alpha: 0.32));

    // speed aura / trail
    if (boost) {
      c.drawCircle(
          Offset(gx, feetY - 50 * u),
          62 * u,
          Paint()
            ..shader = RadialGradient(colors: [
              const Color(0xFFFFC107).withValues(alpha: 0.4),
              const Color(0xFFFFC107).withValues(alpha: 0),
            ]).createShader(
                Rect.fromCircle(center: Offset(gx, feetY - 50 * u), radius: 62 * u)));
    }
    if (ghost) {
      c.drawCircle(
          Offset(gx, feetY - 50 * u),
          66 * u,
          Paint()
            ..shader = RadialGradient(colors: [
              const Color(0xFF7E57C2).withValues(alpha: 0.5),
              const Color(0xFF7E57C2).withValues(alpha: 0),
            ]).createShader(
                Rect.fromCircle(center: Offset(gx, feetY - 50 * u), radius: 66 * u)));
      c.saveLayer(null, Paint()..color = Colors.white.withValues(alpha: 0.5));
    }

    c.save();
    c.translate(gx, feetY);
    c.rotate((g._lane - g._laneX) * 0.14);
    if (sliding) c.scale(1.12, 0.56);
    if (dead) c.rotate(1.35);
    _human(c, u, ph, run, air, dead);
    c.restore();

    if (ghost) c.restore();
  }

  void _human(Canvas c, double u, double ph, bool run, bool air, bool dead) {
    Offset P(double x, double y) => Offset(x * u, y * u);
    Paint stroke(Color col, double w) => Paint()
      ..color = col
      ..strokeWidth = w * u
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    const skin = Color(0xFFE0AC83);
    const skinD = Color(0xFFC48E65);
    const hair = Color(0xFF2A1B12);
    const shirt = Color(0xFF6B7A3F);
    const shirtD = Color(0xFF4C5A2B);
    const pants = Color(0xFF5A4630);
    const pantsD = Color(0xFF45341F);
    const boot = Color(0xFF2A1E16);
    const pack = Color(0xFF8A5A2B);
    const packD = Color(0xFF5E3C1B);
    const band = Color(0xFFC62828);
    const hat = Color(0xFF7A5634);
    const hatD = Color(0xFF4A3220);

    final b = run && !air ? -sin(ph * 2).abs() * 1.6 : 0.0;

    // ── legs ──
    for (final sd in [-1.0, 1.0]) {
      double lift;
      if (air) {
        lift = sd < 0 ? 0.9 : 0.4;
      } else if (run) {
        lift = max(0.0, sin(ph + (sd > 0 ? 0 : pi)));
      } else {
        lift = 0;
      }
      final hip = P(sd * 5.2, -50 + b);
      final knee = P(sd * (6.2 + lift * 1.2), -27 - lift * 12 + b * 0.5);
      final foot = P(sd * (7 + lift * 0.6), -4 - lift * 22);
      c.drawLine(hip, knee, stroke(pants, 10.5));
      c.drawLine(knee, foot, stroke(pantsD, 8.6));
      // knee patch
      c.drawCircle(knee, 3.2 * u, Paint()..color = pantsD.withValues(alpha: 0.7));
      // boot
      final bootR = RRect.fromRectAndRadius(
          Rect.fromCenter(center: foot.translate(0, -1.2 * u), width: 10.5 * u, height: 8.5 * u),
          Radius.circular(3 * u));
      c.drawRRect(bootR, Paint()..color = boot);
      c.drawLine(foot.translate(-4 * u, -4.6 * u), foot.translate(4 * u, -4.6 * u),
          stroke(const Color(0xFF5A4636), 1.4));
      if (lift > 0.25) {
        // sole faces the camera when the foot kicks back
        c.drawOval(
            Rect.fromCenter(center: foot.translate(0, 1.6 * u), width: 8.6 * u, height: 3 * u),
            Paint()..color = const Color(0xFF8C7B6B));
      }
    }

    // ── torso ──
    final a = P(-15, -83 + b), bb = P(15, -83 + b);
    final cc = P(10.5, -50 + b), dd = P(-10.5, -50 + b);
    final torso = Path()
      ..moveTo(a.dx, a.dy)
      ..quadraticBezierTo(0, P(0, -87 + b).dy, bb.dx, bb.dy)
      ..quadraticBezierTo(P(14, -66 + b).dx, P(14, -66 + b).dy, cc.dx, cc.dy)
      ..lineTo(dd.dx, dd.dy)
      ..quadraticBezierTo(P(-14, -66 + b).dx, P(-14, -66 + b).dy, a.dx, a.dy)
      ..close();
    final tb = torso.getBounds();
    c.drawPath(
        torso,
        Paint()
          ..shader = const LinearGradient(
            colors: [shirtD, shirt, shirtD],
            stops: [0, 0.5, 1],
          ).createShader(tb));
    // spine seam + shoulder yoke
    c.drawLine(P(0, -82 + b), P(0, -52 + b),
        stroke(shirtD.withValues(alpha: 0.6), 0.8));
    c.drawLine(P(-14, -76 + b), P(14, -76 + b),
        stroke(shirtD.withValues(alpha: 0.55), 0.9));
    // belt
    c.drawRect(Rect.fromPoints(P(-11, -52 + b), P(11, -49 + b)),
        Paint()..color = pantsD);

    // ── backpack ──
    final bp = RRect.fromRectAndRadius(
        Rect.fromCenter(center: P(0, -68 + b), width: 19 * u, height: 25 * u),
        Radius.circular(5 * u));
    c.drawRRect(
        bp,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [pack, packD],
          ).createShader(bp.outerRect));
    c.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromCenter(center: P(0, -75 + b), width: 19 * u, height: 9 * u),
            Radius.circular(4 * u)),
        Paint()..color = packD);
    for (final sx in [-4.5, 4.5]) {
      c.drawRect(Rect.fromCenter(center: P(sx, -72 + b), width: 2.4 * u, height: 3.4 * u),
          Paint()..color = const Color(0xFFC9A44C));
    }
    // bedroll on top
    final roll = RRect.fromRectAndRadius(
        Rect.fromCenter(center: P(0, -82.5 + b), width: 23 * u, height: 6 * u),
        Radius.circular(3 * u));
    c.drawRRect(roll, Paint()..color = const Color(0xFFD7C29B));
    c.drawLine(P(-5, -85 + b), P(-5, -80 + b), stroke(const Color(0xFF8D7A55), 1));
    c.drawLine(P(5, -85 + b), P(5, -80 + b), stroke(const Color(0xFF8D7A55), 1));
    // straps
    for (final sd in [-1.0, 1.0]) {
      c.drawLine(P(sd * 9, -82 + b), P(sd * 9.5, -57 + b), stroke(packD, 2.2));
    }

    // ── arms ──
    for (final sd in [-1.0, 1.0]) {
      double a2;
      if (air) {
        a2 = sd < 0 ? -0.7 : 0.6;
      } else if (run) {
        a2 = sin(ph + (sd > 0 ? pi : 0));
      } else {
        a2 = 0;
      }
      final sh = P(sd * 15.5, -80 + b);
      final el = P(sd * 20, -67 + b - a2 * 4);
      final hd = P(sd * (17.5 - a2 * 2), -53 + b - a2 * 12);
      c.drawLine(sh, el, stroke(shirt, 7.2));
      c.drawCircle(el, 3.8 * u, Paint()..color = shirtD);
      c.drawLine(el, hd, stroke(skin, 5.4));
      c.drawCircle(hd, 3.3 * u, Paint()..color = skinD);
      c.drawCircle(hd.translate(-0.6 * u, -0.6 * u), 2.7 * u, Paint()..color = skin);
    }

    // ── neck + bandana ──
    c.drawRect(Rect.fromPoints(P(-3.5, -90 + b), P(3.5, -83 + b)),
        Paint()..color = skinD);
    c.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromPoints(P(-6, -87.5 + b), P(6, -83.5 + b)), Radius.circular(2 * u)),
        Paint()..color = band);
    final wob = sin(g._anim * 12) * 1.5;
    c.drawPath(
        Path()
          ..moveTo(P(5, -86 + b).dx, P(5, -86 + b).dy)
          ..lineTo(P(10.5 + wob, -81 + b).dx, P(10.5 + wob, -81 + b).dy)
          ..lineTo(P(5.5, -83 + b).dx, P(5.5, -83 + b).dy)
          ..close(),
        Paint()..color = band);

    // ── head (back of the head: hair, ears, hat) ──
    final hc = P(0, -95 + b);
    c.drawOval(Rect.fromCenter(center: hc.translate(-7.1 * u, 0), width: 2.8 * u, height: 4.6 * u),
        Paint()..color = skinD);
    c.drawOval(Rect.fromCenter(center: hc.translate(7.1 * u, 0), width: 2.8 * u, height: 4.6 * u),
        Paint()..color = skinD);
    c.drawCircle(hc, 7.4 * u, Paint()..color = hair);
    c.drawArc(Rect.fromCenter(center: hc, width: 13 * u, height: 13 * u), pi * 1.1,
        pi * 0.5, false, stroke(Colors.white.withValues(alpha: 0.12), 1.4));
    // hair nape
    c.drawRect(Rect.fromPoints(P(-4.5, -91 + b), P(4.5, -88.5 + b)),
        Paint()..color = hair);
    // hat brim + crown
    c.drawOval(Rect.fromCenter(center: P(0, -99.5 + b), width: 26 * u, height: 7 * u),
        Paint()..color = hatD);
    c.drawOval(Rect.fromCenter(center: P(0, -100.2 + b), width: 26 * u, height: 6.2 * u),
        Paint()..color = hat);
    final crown = RRect.fromRectAndRadius(
        Rect.fromCenter(center: P(0, -105 + b), width: 14.5 * u, height: 10 * u),
        Radius.circular(4.5 * u));
    c.drawRRect(crown, Paint()..color = hat);
    c.drawRect(Rect.fromPoints(P(-7.2, -102.4 + b), P(7.2, -100.4 + b)),
        Paint()..color = hatD);
    c.drawLine(P(0, -109.5 + b), P(0, -105 + b), stroke(hatD, 1.2));
  }
}