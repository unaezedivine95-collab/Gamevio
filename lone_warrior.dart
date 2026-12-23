import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../net/lan.dart';
import '../widgets/mode_select.dart';
import 'adventure_run_game.dart' show GameWallet;
import 'paystack_checkout.dart';

// ───────────────────────── Stick Fight ─────────────────────────
// 1v1 in multiplayer (2 phones over Wi-Fi/hotspot). Solo = endless levels vs
// the computer. Enemies arrive batch by batch (waves). After every 2 normal
// fighters a GIANT joins, robot-bees (flying, shooting) appear from level 2,
// and every 5th level ends with a boss giant.
//
// Moves: punch + sword (alternating swipes), kick (alternating legs, flying
// kick in the air), gun. Hold ◀ / ▶ while attacking to strike that way.
// Control buttons can be dragged anywhere (🎛 button in the bottom bar).
//
// Shop: coins buy skins + Big Hero. Real money (₦ or $, Paystack) buys allies,
// upgrades, revives and the Volcano stage. Payment uses the in-app Paystack
// popup (paystack_checkout.dart, PUBLIC key only). Rate: ₦1,500 = $1.
//
// When the player is defeated the SHOP opens straight away with the
// "Play again" button at the top. Every shop item has a "Support us" button
// (opens the Adsterra link). Pressing "Play again" always shows a popup
// asking the player to support us by watching an ad (optional, no reward).
//
// Progress: the level you reach is saved. "Play again" and re-opening the
// game continue from the level you failed.
// Purchases are applied to the running fight instantly.

class LoneWarriorGame extends StatelessWidget {
  const LoneWarriorGame({super.key});

  @override
  Widget build(BuildContext context) => ModeSelect(
        title: 'Stick Fight',
        emoji: '🥊',
        maxPeers: 1,
        soloLabel: 'Play vs Computer',
        builder: (c, s) => _FightPlay(session: s),
      );
}

// ── Adsterra sponsor link (optional "Support us", never gives a reward) ──
const String _smartlinkUrl =
    'https://asiafilm.org/4/9673251dc89e53a87938c75c7cf6b1a9';

// ── tuning ──────────────────────────────────────────────────────────────
const double _aw = 800, _ah = 400, _gy = 335; // arena size, ground line
const double _minX = 40, _maxX = 760;
const double _maxAmmo = 8;
const int _reviveCost = 100; // coins
const int _maxRevives = 2; // coin revives per run (paid revives unlimited)
const int _levelCoins = 40; // coins earned for clearing a level
const double _giantScale = 1.5; // Big Hero == normal giant size
const int _nairaPerDollar = 1500; // ₦1,500 = $1 (₦7,500 = $5, ₦15,000 = $10)

// attack ids: 1 punch, 2 kick, 3 sword, 4 gun
const List<double> _dur = [0, .30, .42, .62, .32]; // whole move length
const List<double> _hitAt = [0, .10, .16, .26, .10]; // when it connects
const List<double> _reach = [0, 52, 64, 86, 0];
const List<double> _dmg = [0, 6, 9, 16, 7];
const List<double> _kbF = [0, 150, 240, 340, 70]; // knockback
const List<double> _stunT = [0, .18, .26, .36, .14];

const Color _yellow = Color(0xFFFFE100);
const Color _allyGreen = Color(0xFF69F0AE);
const List<Color> _oppPalette = [
  Color(0xFFFF3D3D), Color(0xFF29B6F6), Color(0xFFE040FB), Color(0xFF00E676),
  Color(0xFFFF6E40), Color(0xFF7C4DFF), Color(0xFFFFFFFF), Color(0xFFFF4081),
  Color(0xFF1DE9B6), Color(0xFF448AFF),
];
Color _oppColor(int level) => _oppPalette[(level - 1) % _oppPalette.length];

int _bestLevel = 0;

// ── coin shop (skins + Big Hero) ────────────────────────────────────────
class _Item {
  const _Item(this.id, this.name, this.emoji, this.type, this.cost, this.desc,
      [this.color]);
  final String id, name, emoji, desc;
  final int type; // 0 colour, 2 size
  final int cost; // coins
  final Color? color;
}

const List<_Item> _shopItems = [
  _Item('c_yellow', 'Yellow', '🟨', 0, 0, 'Default colour', _yellow),
  _Item('c_cyan', 'Cyan', '🟦', 0, 120, 'Stickman colour', Color(0xFF00E5FF)),
  _Item('c_lime', 'Lime', '🟩', 0, 120, 'Stickman colour', Color(0xFF76FF03)),
  _Item('c_pink', 'Pink', '🟪', 0, 120, 'Stickman colour', Color(0xFFFF4081)),
  _Item('c_orange', 'Orange', '🟧', 0, 120, 'Stickman colour', Color(0xFFFF9100)),
  _Item('big', 'Big Hero', '💪', 2, 350,
      'Giant-sized body, +30% health, longer reach'),
];

// ── real-money shop (₦ or $ via Paystack popup) ─────────────────────────
// Naira price is the base; the dollar price is naira / 1500.
class _Pay {
  const _Pay(this.id, this.name, this.emoji, this.naira, this.desc,
      [this.max = 1]);
  final String id, name, emoji, desc;
  final int naira, max;

  /// Dollar price (₦1,500 -> $1, ₦7,500 -> $5, ₦15,000 -> $10).
  int get usd => naira ~/ _nairaPerDollar;
}

const List<_Pay> _payItems = [
  _Pay('ally_man', 'Extra Fighter', '🥷', 1500,
      'A stickman ally fights beside you every level', 3),
  _Pay('ally_giant', 'Giant Ally', '🦍', 7500,
      'A giant ally smashes enemies for you', 2),
  _Pay('ally_bee', 'Robot-Bee Ally', '🐝', 15000,
      'A flying robot-bee with a gun backs you up', 2),
  _Pay('gun', 'Bigger & Faster Gun', '🔫', 15000,
      'Bigger, faster bullets, more damage, quick reload'),
  _Pay('life', 'Stronger Life', '❤️', 15000, '+30% health per level', 3),
  _Pay('punch', 'Stronger Punch', '👊', 1500, '+20% punch damage per level', 5),
  _Pay('kick', 'Stronger Kick', '🦵', 1500, '+20% kick damage per level', 5),
  _Pay('knife', 'Stronger Knife Cut', '⚔️', 1500,
      '+20% sword damage per level', 5),
  _Pay('revive', 'Revive', '💖', 1500,
      'Come back from defeat instantly (stackable)', 99),
  _Pay('stage_volcano', 'Volcano Temple Stage', '🌋', 15000,
      'Brand-new fiery battle stage'),
];

_Pay _pay(String id) => _payItems.firstWhere((p) => p.id == id);

String _naira(int n) =>
    '₦${n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ',')}';

String _dollar(int n) => '\$$n';

/// Price text in the currency the player picked.
String _price(_Pay p) => _Save.usd ? _dollar(p.usd) : _naira(p.naira);

// ── saved data (survives app restarts) ──────────────────────────────────
class _Save {
  static SharedPreferences? _p;
  static bool loaded = false;
  static final Map<String, int> inv = {}; // paid goods: id -> count
  static final Set<String> owned = {'c_yellow'}; // coin items
  static final Set<String> refs = {}; // Paystack references already delivered
  static final Map<String, List<double>> layout = {}; // button positions
  static String colorId = 'c_yellow';
  static bool gunOn = false, bigOn = false;
  static int stage = 0;
  static double btnScale = 1;
  static int level = 1; // solo: level the player is on / failed at
  static bool usd = false; // shop currency: false = ₦, true = $

  static Future<void> load() async {
    if (loaded) return;
    try {
      final p = _p = await SharedPreferences.getInstance();
      final raw = p.getString('sf_data');
      if (raw != null) {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        inv
          ..clear()
          ..addAll((m['inv'] as Map? ?? {})
              .map((k, v) => MapEntry(k.toString(), (v as num).toInt())));
        owned
          ..clear()
          ..addAll(List<String>.from(m['own'] as List? ?? const ['c_yellow']));
        owned.add('c_yellow');
        refs
          ..clear()
          ..addAll(List<String>.from(m['refs'] as List? ?? const []));
        layout.clear();
        (m['lay'] as Map? ?? {}).forEach((k, v) {
          layout[k.toString()] =
              List<double>.from((v as List).map((e) => (e as num).toDouble()));
        });
        colorId = (m['col'] as String?) ?? 'c_yellow';
        gunOn = m['gun'] == true;
        bigOn = m['big'] == true;
        stage = (m['stage'] as num?)?.toInt() ?? 0;
        btnScale = (m['bs'] as num?)?.toDouble() ?? 1;
        level = max(1, (m['lvl'] as num?)?.toInt() ?? 1);
        usd = m['usd'] == true;
      }
    } catch (_) {}
    loaded = true;
  }

  static void save() {
    try {
      _p?.setString(
        'sf_data',
        jsonEncode({
          'inv': inv,
          'own': owned.toList(),
          'refs': refs.toList(),
          'lay': layout,
          'col': colorId,
          'gun': gunOn,
          'big': bigOn,
          'stage': stage,
          'bs': btnScale,
          'lvl': level,
          'usd': usd,
        }),
      );
    } catch (_) {}
  }
}

int _n(String id) => _Save.inv[id] ?? 0;

Color get _eqColor {
  for (final i in _shopItems) {
    if (i.id == _Save.colorId && i.color != null) return i.color!;
  }
  return _yellow;
}

bool get _eqGun => _Save.gunOn && _n('gun') > 0;
bool get _eqBig => _Save.bigOn && _Save.owned.contains('big');

double _lerp(double a, double b, double t) => a + (b - a) * t;
double _ease(double t) => t * t * (3 - 2 * t);
double _r1(double v) => (v * 10).round() / 10;

TextStyle _title(Color c, double size) => TextStyle(
      color: c,
      fontSize: size,
      fontWeight: FontWeight.w900,
      letterSpacing: 2,
      shadows: const [Shadow(color: Colors.black87, blurRadius: 8)],
    );

// ── models ──────────────────────────────────────────────────────────────

/// Simulation fighter (host / solo only). team 0 = you + allies, 1 = enemies.
class _F {
  _F(this.id);
  final int id;
  double x = 200, h = 0, vy = 0, kb = 0;
  double hp = 100, maxHp = 100;
  int face = 1;
  int atk = 0;
  double atkT = 0;
  bool hitDone = false, aerial = false;
  double stun = 0, inv = 0;
  double ammo = _maxAmmo;
  bool alive = true, moving = false;
  bool l = false, r = false;
  int buf = 0;
  double bufT = 0, jumpBuf = 0;
  double speed = 200, dmgMul = 1, scale = 1;
  double mulP = 1, mulK = 1, mulS = 1; // upgrade multipliers
  bool giant = false, gunBig = false, bee = false;
  int combo = 0, kcombo = 0, team = 0;
  // computer brain
  bool ai = false, useGun = false, useSword = false;
  double think = 0, react = .5, aggr = .3, dodge = 0, pref = 50;
  double hover = 70, phase = 0, shootCd = 1, shootRate = 2; // robot-bees
  int mv = 0;
}

class _Bul {
  _Bul(this.x, this.h, this.vx, this.team, this.dmg, this.big);
  double x, h, vx, dmg;
  final int team;
  final bool big;
  double life = 1.6;
}

/// What gets drawn (same on host and guest).
class _VF {
  double x = 0, h = 0, tx = 0, th = 0, hp = 100, maxHp = 100;
  int face = 1, atk = 0, combo = 0, kc = 0, team = 0;
  double ph = 0, ammo = _maxAmmo, flash = 0, scale = 1;
  bool stun = false,
      alive = true,
      mv = false,
      blink = false,
      gun = false,
      giant = false,
      bee = false;

  void apply(List<num> a, {required bool snap}) {
    tx = a[0].toDouble();
    th = a[1].toDouble();
    if (snap) {
      x = tx;
      h = th;
    }
    hp = a[2].toDouble();
    maxHp = a[3].toDouble();
    face = a[4].toInt();
    atk = a[5].toInt();
    ph = a[6].toDouble();
    stun = a[7] == 1;
    ammo = a[8].toDouble();
    alive = a[9] == 1;
    mv = a[10] == 1;
    blink = a[11] == 1;
    if (a.length > 15) {
      scale = a[12].toDouble();
      gun = a[13] == 1;
      giant = a[14] == 1;
      combo = a[15].toInt();
    }
    if (a.length > 18) {
      team = a[16].toInt();
      bee = a[17] == 1;
      kc = a[18].toInt();
    }
  }
}

class _Sp {
  _Sp(this.x, this.y, this.vx, this.vy, this.life, this.col);
  double x, y, vx, vy, life;
  final Color col;
}

/// Expanding shockwave ring spawned on every hit.
class _Ring {
  _Ring(this.x, this.y, this.col, this.big);
  final double x, y;
  final Color col;
  final bool big;
  double life = _ringLife;
}

const double _ringLife = .3;

enum _Ph { intro, fight, over }

// ── game widget ─────────────────────────────────────────────────────────

class _FightPlay extends StatefulWidget {
  const _FightPlay({required this.session});

  /// null = playing alone against the computer.
  final LanSession? session;

  @override
  State<_FightPlay> createState() => _FightPlayState();
}

class _FightPlayState extends State<_FightPlay>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _rnd = Random();
  late final Ticker _ticker;
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);
  Duration _last = Duration.zero;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _net;

  LanSession? get s => widget.session;
  bool get solo => s == null;
  bool get _isHost => solo || s!.isHost;
  int get me => _isHost ? 0 : 1;
  bool _isBoss(int lv) => solo && lv % 5 == 0;
  int get _stage =>
      (_Save.stage == 1 && _n('stage_volcano') > 0) ? 1 : 0;

  /// Level a new solo session starts on: the saved level (the one the player
  /// reached / failed at), never forced back to 1.
  int get _startLevel => solo ? max(1, _Save.level) : 1;

  // simulation (host / solo)
  final List<_F> _fs = [_F(0), _F(1)];
  final List<_Bul> _bullets = [];
  double _phT = 0;
  double _hitStop = 0; // tiny freeze on heavy hits (impact feel)

  // waves (solo)
  final List<List<int>> _pending = []; // 0 grunt, 1 giant, 2 bee, 3 boss
  int _waveNo = 0, _waveTotal = 0, _totalEnemies = 0;
  bool _hasGiantLevel = false;
  double _waveDelay = 0;
  int get _left =>
      _fs.where((e) => e.team == 1 && e.alive).length +
      _pending.fold<int>(0, (a, w) => a + w.length);

  // shared view
  final List<_VF> _vf = [_VF(), _VF()];
  List<List<num>> _bv = [];
  int _level = 1;
  _Ph _ph = _Ph.intro;
  int _winner = -1;
  List<int> _wins = [0, 0];
  double _anim = 0;

  // effects
  final List<double> _lastHp = [100, 100];
  final List<_Sp> _sparks = [];
  final List<_Ring> _rings = [];
  double _shake = 0, _shX = 0, _shY = 0;

  // local input
  bool _l = false, _r = false;
  bool _gJ = false; // guest: jump latch
  int _gA = 0; // guest: attack latch

  // ui state
  bool _paused = false,
      _gone = false,
      _showOver = false,
      _shop = false,
      _edit = false,
      _payBusy = false;
  String? _adStatus; // small status line (revive / shop messages)
  int _revivesUsed = 0;

  Color get _accent =>
      _stage == 1 ? const Color(0xFFFF6D00) : _oppColor(_level);
  Color _colorOf(int i) {
    if (i == me) return _eqColor;
    if (solo && i < _vf.length && _vf[i].team == 0) return _allyGreen;
    return _oppColor(_level);
  }

  void _ui() {
    if (mounted) setState(() {});
  }

  // ── lifecycle ─────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations(
        [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    _ticker = createTicker(_tick);
    if (_isHost) {
      _setupLevel(_startLevel);
      if (!solo) {
        final peers = s!.host!.peers;
        if (peers.isNotEmpty) {
          _subs.add(peers[0].stream.listen(_onGuestMsg));
        }
        _net = Timer.periodic(
            const Duration(milliseconds: 33), (_) => _broadcast());
      }
    } else {
      _subs.add(s!.client!.stream.listen(_onHostMsg));
      _net = Timer.periodic(const Duration(milliseconds: 33), (_) => _sendIn());
    }
    _ticker.start();
    _Save.load().then((_) {
      if (!mounted) return;
      // saved data (level, upgrades, allies...) is now available: rebuild the
      // opening level with it, as long as the fight has not started yet.
      if (_isHost && _ph == _Ph.intro) _setupLevel(_startLevel);
      _ui();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _frame.dispose();
    _net?.cancel();
    for (final x in _subs) {
      x.cancel();
    }
    s?.close();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (solo &&
        state != AppLifecycleState.resumed &&
        !_paused &&
        _ph == _Ph.fight &&
        !_showOver &&
        !_shop) {
      setState(() => _paused = true);
    }
  }

  // ── Adsterra sponsor link (optional, no reward) ───────────────────────

  Future<void> _openSponsor() async {
    try {
      await launchUrl(
        Uri.parse(_smartlinkUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
    if (mounted) setState(() => _adStatus = 'Thank you for supporting us! ❤️');
  }

  /// Popup shown every time the player presses "Play again": asks them to
  /// support us by watching an ad. Fully optional, they can skip it.
  Future<void> _askSupport(VoidCallback proceed) async {
    final watch = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF14142B),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.pinkAccent, width: 1.5),
        ),
        title: Text('❤️ Support us', style: _title(Colors.white, 18)),
        content: const Text(
          'Stick Fight is free thanks to players like you. Watching a short '
          'ad helps us keep making new levels and stages.\n\n'
          'It is optional, there is no reward, and you can skip it.',
          style: TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('No thanks, play',
                style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Watch an ad ❤️'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (watch == true) await _openSponsor();
    if (!mounted) return;
    setState(proceed);
  }

  // ── payments (in-app Paystack popup, public key only) ─────────────────

  Future<void> _buyPaid(_Pay it, {bool? usd}) async {
    if (_payBusy) return;
    final useUsd = usd ?? _Save.usd;
    if (_n(it.id) >= it.max) {
      setState(() => _adStatus = '${it.name}: maximum reached');
      return;
    }
    setState(() {
      _payBusy = true;
      _adStatus = 'Opening secure checkout...';
    });
    final ref = await payWithPaystack(
      context,
      amountNaira: it.naira,
      title: it.name,
      itemKey: it.id,
      currency: useUsd ? 'USD' : 'NGN',
      amountUsd: it.usd,
    );
    if (!mounted) return;
    setState(() {
      _payBusy = false;
      if (ref == null) {
        _adStatus = 'Payment not completed.';
      } else if (_redeem(ref, it.id)) {
        _onDelivered(it.id); // show the goods in the game right now
        _adStatus = '✅ Payment successful: ${it.name}!';
      } else {
        _adStatus = 'That payment was already delivered.';
      }
    });
  }

  /// Delivers the goods once per Paystack reference.
  bool _redeem(String ref, String item) {
    if (_Save.refs.contains(ref)) return false;
    if (!_payItems.any((p) => p.id == item)) return false;
    _Save.refs.add(ref);
    _Save.inv[item] = _n(item) + 1;
    if (item == 'gun') _Save.gunOn = true;
    if (item == 'stage_volcano') _Save.stage = 1;
    _Save.save();
    return true;
  }

  /// Puts a just-bought item into the running game (no restart needed).
  void _onDelivered(String id) {
    if (!solo) return;
    if (id == 'ally_man') {
      _addLiveAlly(0);
    } else if (id == 'ally_giant') {
      _addLiveAlly(1);
    } else if (id == 'ally_bee') {
      _addLiveAlly(2);
    }
    _applyLoadout();
  }

  /// A bought ally joins the fight immediately, next to the player.
  void _addLiveAlly(int type) {
    if (!solo || _fs.isEmpty) return;
    final pl = _fs[0];
    final k = _fs.where((e) => e.team == 0 && !identical(e, pl)).length;
    _addAlly(type, k);
    _fs.last.x = (pl.x - 40 - k * 20).clamp(_minX, _maxX).toDouble();
    _lastHp
      ..clear()
      ..addAll(_fs.map((f) => f.hp));
    _publishView();
  }

  /// Re-applies skins / Big Hero / upgrades / gun to the live player.
  void _applyLoadout() {
    if (!solo || _fs.isEmpty) return;
    final p = _fs[0];
    final big = _eqBig;
    final oldMax = p.maxHp;
    p
      ..maxHp = 100.0 * (big ? 1.3 : 1.0) * (1 + .3 * _n('life'))
      ..dmgMul = big ? 1.15 : 1
      ..scale = big ? _giantScale : 1
      ..gunBig = _eqGun
      ..mulP = 1 + .2 * _n('punch')
      ..mulK = 1 + .2 * _n('kick')
      ..mulS = 1 + .2 * _n('knife');
    if (p.alive) {
      p.hp = min(p.maxHp, max(1.0, p.hp + (p.maxHp - oldMax)));
    }
    if (_lastHp.isNotEmpty) _lastHp[0] = p.hp;
  }

  // ── networking ────────────────────────────────────────────────────────

  List<num> _snap(_F f) => <num>[
        _r1(f.x), _r1(f.h), _r1(f.hp), _r1(f.maxHp), f.face,
        f.atk,
        f.atk == 0 ? 0.0 : (f.atkT / _dur[f.atk]).clamp(0.0, 1.0),
        f.stun > 0 ? 1 : 0, _r1(f.ammo), f.alive ? 1 : 0,
        f.moving ? 1 : 0, f.inv > .6 ? 1 : 0,
        _r1(f.scale), f.gunBig ? 1 : 0, f.giant ? 1 : 0, f.combo,
        f.team, f.bee ? 1 : 0, f.kcombo,
      ];

  void _broadcast() {
    if (_gone) return;
    s?.host?.broadcast({
      't': 's',
      'f': [for (final f in _fs) _snap(f)],
      'b': _bv,
      'lv': _level,
      'ph': _ph.index,
      'w': _winner,
      'sc': _wins,
    });
  }

  void _sendIn() {
    if (_gone) return;
    s?.client?.send({'t': 'in', 'l': _l, 'r': _r, 'j': _gJ, 'a': _gA});
    _gJ = false;
    _gA = 0;
  }

  void _onGuestMsg(dynamic m) {
    final t = m['t'];
    if (t == 'in') {
      if (_fs.length < 2) return;
      final p = _fs[1];
      p.l = m['l'] == true;
      p.r = m['r'] == true;
      if (m['j'] == true) p.jumpBuf = .12;
      final a = m['a'];
      if (a is int && a > 0) _queue(p, a);
    } else if (t == '_closed') {
      _gone = true;
      _net?.cancel();
      _ui();
    }
  }

  void _onHostMsg(dynamic m) {
    final t = m['t'];
    if (t == 's') {
      final fl = m['f'] as List;
      while (_vf.length < fl.length) {
        _vf.add(_VF());
      }
      for (var i = 0; i < fl.length; i++) {
        final v = _vf[i];
        v.apply(List<num>.from(fl[i] as List), snap: false);
        if ((v.tx - v.x).abs() > 140 || (v.th - v.h).abs() > 140) {
          v.x = v.tx;
          v.h = v.th;
        }
      }
      _bv = (m['b'] as List).map((e) => List<num>.from(e as List)).toList();
      final lv = m['lv'] as int;
      final ph = _Ph.values[m['ph'] as int];
      final w = m['w'] as int;
      final sc = List<int>.from(m['sc'] as List);
      final changed = lv != _level ||
          ph != _ph ||
          w != _winner ||
          sc[0] != _wins[0] ||
          sc[1] != _wins[1];
      _level = lv;
      _ph = ph;
      _winner = w;
      _wins = sc;
      if (changed) _ui();
    } else if (t == '_closed') {
      _gone = true;
      _net?.cancel();
      _ui();
    }
  }

  // ── level setup / waves / difficulty ──────────────────────────────────

  void _resetF(_F f, double x, int face) {
    f
      ..x = x
      ..h = 0
      ..vy = 0
      ..kb = 0
      ..face = face
      ..atk = 0
      ..atkT = 0
      ..hitDone = false
      ..stun = 0
      ..inv = 0
      ..ammo = _maxAmmo
      ..alive = true
      ..moving = false
      ..l = false
      ..r = false
      ..buf = 0
      ..bufT = 0
      ..jumpBuf = 0
      ..think = .3 + f.id * .12
      ..mv = 0;
  }

  /// Enemy batches for a level. After every 2 normal fighters a giant joins,
  /// robot-bees fly in from level 2, boss giant alone in the last wave.
  List<List<int>> _planWaves(int lv, bool boss) {
    final grunts = min(12, 1 + (lv * 2) ~/ 3);
    var giants = (lv >= 3 && !boss) ? min(3, grunts ~/ 2) : 0;
    var bees = lv >= 2 ? min(6, lv ~/ 2) : 0;
    final seq = <int>[];
    var gl = grunts, n = 0;
    while (gl > 0) {
      seq.add(0);
      gl--;
      n++;
      if (n % 2 == 0 && giants > 0) {
        seq.add(1);
        giants--;
      }
      if (n % 3 == 0 && bees > 0) {
        seq.add(2);
        bees--;
      }
    }
    while (giants > 0) {
      seq.add(1);
      giants--;
    }
    while (bees > 0) {
      seq.add(2);
      bees--;
    }
    final per = lv >= 9 ? 4 : 3;
    final out = <List<int>>[];
    for (var i = 0; i < seq.length; i += per) {
      out.add(seq.sublist(i, min(seq.length, i + per)));
    }
    if (boss) out.add([3]);
    return out;
  }

  void _addAlly(int type, int k) {
    final a = _F(_fs.length);
    _resetF(a, max(_minX, 150.0 - k * 26), 1);
    a
      ..team = 0
      ..ai = true
      ..face = 1;
    if (type == 2) {
      a
        ..bee = true
        ..maxHp = 70
        ..speed = 190
        ..dmgMul = 1.3
        ..hover = 60 + _rnd.nextDouble() * 40
        ..pref = 150 + _rnd.nextDouble() * 60
        ..phase = _rnd.nextDouble() * 6
        ..shootRate = 1.2;
      a.h = a.hover;
    } else if (type == 1) {
      a
        ..giant = true
        ..scale = _giantScale
        ..maxHp = 320
        ..dmgMul = 1.3
        ..speed = 165
        ..react = .3
        ..aggr = .5
        ..dodge = 0
        ..useSword = true
        ..useGun = false;
    } else {
      a
        ..maxHp = 90
        ..dmgMul = .95
        ..speed = 195
        ..react = .3
        ..aggr = .42
        ..dodge = .25
        ..useSword = true
        ..useGun = true;
    }
    a.hp = a.maxHp;
    _fs.add(a);
  }

  void _makeEnemy(_F e, int type, int k, bool fromLeft) {
    final lvf = _level.toDouble();
    final crowd = _totalEnemies > 3 ? .8 : 1.0;
    final x = fromLeft ? 60.0 + k * 50 : 740.0 - k * 50;
    _resetF(e, x, fromLeft ? 1 : -1);
    e
      ..team = 1
      ..ai = true
      ..maxHp = min(380.0, 55 + 10 * lvf)
      ..dmgMul = min(2.0, .7 + .06 * lvf) * crowd
      ..speed = min(240.0, 145 + 6 * lvf)
      ..react = max(.12, .55 - .04 * lvf) * (1 + .1 * k)
      ..aggr = min(.85, .26 + .05 * lvf)
      ..dodge = min(.55, .04 * lvf)
      ..useGun = _level >= 2
      ..useSword = _level >= 3
      ..scale = 1;
    if (type == 2) {
      e
        ..bee = true
        ..maxHp = min(120.0, 18 + 3 * lvf)
        ..speed = min(190.0, 110 + 4 * lvf)
        ..dmgMul = min(1.8, .8 + .04 * lvf)
        ..hover = 55 + _rnd.nextDouble() * 50
        ..pref = 180 + _rnd.nextDouble() * 80
        ..phase = _rnd.nextDouble() * 6
        ..shootRate = max(.9, 2.2 - .06 * lvf)
        ..shootCd = 1 + _rnd.nextDouble()
        ..face = fromLeft ? 1 : -1;
      e.h = e.hover;
    } else if (type == 1 || type == 3) {
      final boss = type == 3;
      e
        ..giant = true
        ..scale = boss ? 1.75 : _giantScale
        ..useGun = false
        ..useSword = true;
      e.maxHp *= boss ? 4.2 : 3.2;
      e.dmgMul *= boss ? 1.9 : 1.6;
      e.speed *= .8;
    }
    e.hp = e.maxHp;
  }

  void _spawnWave({bool ui = true}) {
    if (_pending.isEmpty) return;
    final pl = _fs[0];
    _fs.removeWhere((e) => e.team == 1 || (!e.alive && !identical(e, pl)));
    final w = _pending.removeAt(0);
    _waveNo++;
    final fromLeft = pl.x > 470;
    var k = 0;
    for (final t in w) {
      final f = _F(_fs.length);
      _makeEnemy(f, t, k++, fromLeft);
      _fs.add(f);
    }
    _lastHp
      ..clear()
      ..addAll(_fs.map((f) => f.hp));
    _publishView();
    if (ui) _ui();
  }

  void _setupLevel(int lv) {
    _level = lv;
    if (solo && lv > _bestLevel) _bestLevel = lv;
    // remember the level so "Play again" / re-opening the game resumes here
    if (solo && _Save.loaded) {
      _Save.level = lv;
      _Save.save();
    }
    final boss = _isBoss(lv);
    final big = solo && _eqBig;

    _fs
      ..clear()
      ..add(_F(0));
    final p = _fs[0];
    _resetF(p, 200, 1);
    p
      ..team = 0
      ..ai = false
      ..l = _l
      ..r = _r
      ..maxHp = solo ? 100.0 * (big ? 1.3 : 1.0) * (1 + .3 * _n('life')) : 100.0
      ..speed = 200
      ..dmgMul = big ? 1.15 : 1
      ..scale = big ? _giantScale : 1
      ..gunBig = solo && _eqGun
      ..mulP = solo ? 1 + .2 * _n('punch') : 1
      ..mulK = solo ? 1 + .2 * _n('kick') : 1
      ..mulS = solo ? 1 + .2 * _n('knife') : 1;
    p.hp = p.maxHp;

    _pending.clear();
    _waveNo = 0;
    _waveTotal = 0;
    _totalEnemies = 0;
    _waveDelay = 0;
    _hitStop = 0;
    _hasGiantLevel = false;

    if (solo) {
      var k = 0;
      for (var i = 0; i < _n('ally_man'); i++) {
        _addAlly(0, k++);
      }
      for (var i = 0; i < _n('ally_giant'); i++) {
        _addAlly(1, k++);
      }
      for (var i = 0; i < _n('ally_bee'); i++) {
        _addAlly(2, k++);
      }
      final waves = _planWaves(lv, boss);
      _pending.addAll(waves);
      _waveTotal = waves.length;
      _totalEnemies = waves.fold<int>(0, (a, w) => a + w.length);
      _hasGiantLevel = waves.any((w) => w.contains(1) || w.contains(3));
      _spawnWave(ui: false);
    } else {
      final e = _F(1);
      _resetF(e, 520, -1);
      e
        ..team = 1
        ..ai = false;
      e.hp = e.maxHp;
      _fs.add(e);
    }

    _bullets.clear();
    _ph = _Ph.intro;
    _phT = 1.7;
    _winner = -1;
    _lastHp
      ..clear()
      ..addAll(_fs.map((f) => f.hp));
    _publishView();
  }

  void _publishView() {
    while (_vf.length > _fs.length) {
      _vf.removeLast();
    }
    while (_vf.length < _fs.length) {
      _vf.add(_VF());
    }
    for (var i = 0; i < _fs.length; i++) {
      _vf[i].apply(_snap(_fs[i]), snap: true);
    }
    _bv = [
      for (final b in _bullets)
        <num>[b.x, b.h, b.vx > 0 ? 1 : -1, b.team, b.big ? 1 : 0],
    ];
  }

  // ── main loop ─────────────────────────────────────────────────────────

  void _tick(Duration el) {
    final dt =
        ((el - _last).inMicroseconds / 1e6).clamp(0.0, .05).toDouble();
    _last = el;
    _anim += dt;
    if (_isHost) {
      final frozen = _paused || _gone || _showOver || _shop || (_edit && solo);
      if (!frozen) {
        if (_hitStop > 0) {
          _hitStop -= dt; // brief freeze-frame on a heavy hit
        } else {
          _simulate(dt);
        }
      }
      _publishView();
    } else {
      final k = min(1.0, dt * 16);
      for (final v in _vf) {
        v.x += (v.tx - v.x) * k;
        v.h += (v.th - v.h) * k;
      }
      for (final b in _bv) {
        final speed = (b.length > 4 && b[4] == 1) ? 950 : 650;
        b[0] = b[0] + b[2] * speed * dt; // keep bullets flying between packets
      }
    }
    _fx(dt);
    _frame.value++;
  }

  void _simulate(double dt) {
    switch (_ph) {
      case _Ph.intro:
        for (final f in _fs) {
          _stepF(f, dt, false);
        }
        _phT -= dt;
        if (_phT <= 0) {
          _ph = _Ph.fight;
          _ui();
        }
      case _Ph.fight:
        for (final f in _fs) {
          _stepF(f, dt, true);
        }
        _separateAll();
        _stepBullets(dt);
        if (_ph == _Ph.fight && _waveDelay > 0) {
          _waveDelay -= dt;
          if (_waveDelay <= 0) {
            _waveDelay = 0;
            _spawnWave();
          }
        }
        if (_ph == _Ph.over) _bullets.clear();
      case _Ph.over:
        for (final f in _fs) {
          _stepF(f, dt, false);
        }
        _phT -= dt;
        if (_phT <= 0) _afterOver();
    }
  }

  void _afterOver() {
    if (solo) {
      if (_winner == 0) {
        _setupLevel(_level + 1);
        _ui();
      } else if (!_showOver) {
        _showOver = true;
        _ui();
      }
    } else if (!_gone) {
      _setupLevel(_level + 1); // new round, opponent colour changes
      _ui();
    }
  }

  int _reward() => _levelCoins + (_level - 1) * 4;

  /// Nearest living opponent of [f] (null when nobody is left to fight).
  _F? _target(_F f) {
    _F? best;
    var bd = 1e9;
    for (final e in _fs) {
      if (e.team == f.team || !e.alive) continue;
      final d = (e.x - f.x).abs();
      if (d < bd) {
        bd = d;
        best = e;
      }
    }
    return best;
  }

  double _mulOf(_F f, int a) =>
      a == 1 ? f.mulP : (a == 2 ? f.mulK : (a == 3 ? f.mulS : 1.0));

  void _stepF(_F f, double dt, bool act) {
    if (f.bee) {
      _stepBee(f, dt, act);
      return;
    }
    f.inv = max(0.0, f.inv - dt);
    f.stun = max(0.0, f.stun - dt);
    if (act && f.alive) {
      final o = _target(f);
      f.ammo = min(_maxAmmo, f.ammo + (f.gunBig ? 1.3 : .7) * dt);
      if (f.ai) _ai(f, o, dt);
      if (o != null && f.atk == 0 && f.stun <= 0) {
        f.face = o.x >= f.x ? 1 : -1;
      }
      if (f.bufT > 0) {
        f.bufT -= dt;
        if (f.bufT <= 0) f.buf = 0;
      }
      if (f.jumpBuf > 0) f.jumpBuf = max(0.0, f.jumpBuf - dt);
      if (f.buf != 0 && f.atk == 0 && f.stun <= 0) {
        _startAtk(f, f.buf);
        f.buf = 0;
      }
      if (f.jumpBuf > 0 && f.h <= 0 && f.vy <= 0 && f.stun <= 0) {
        f.vy = 520;
        f.jumpBuf = 0;
      }
      if (f.atk != 0) {
        f.atkT += dt * ((f.atk == 4 && f.gunBig) ? 1.7 : 1.0);
        _atkEffects(f);
        if (f.atkT >= _dur[f.atk]) {
          f.atk = 0;
          f.atkT = 0;
        }
      }
    }
    final dir = f.alive ? ((f.r ? 1 : 0) - (f.l ? 1 : 0)).toDouble() : 0.0;
    final canMove = act && f.alive && f.stun <= 0 && (f.atk == 0 || f.h > 0);
    f.moving = canMove && dir != 0;
    var vx = f.kb;
    if (canMove) vx += dir * f.speed;
    f.kb -= f.kb * min(1.0, 6 * dt);
    f.x = (f.x + vx * dt).clamp(_minX, _maxX).toDouble();
    if (f.h > 0 || f.vy > 0) {
      f.vy -= 1500 * dt;
      f.h += f.vy * dt;
      if (f.h <= 0) {
        f.h = 0;
        f.vy = 0;
      }
    }
  }

  /// Flying robot-bee (enemy or ally): hovers, keeps its distance, shoots.
  void _stepBee(_F f, double dt, bool act) {
    f.inv = max(0.0, f.inv - dt);
    f.stun = max(0.0, f.stun - dt);
    f.phase += dt;
    f.x = (f.x + f.kb * dt).clamp(_minX, _maxX).toDouble();
    f.kb -= f.kb * min(1.0, 6 * dt);
    if (f.atk != 0) {
      f.atkT += dt;
      if (f.atkT >= .16) {
        f.atk = 0;
        f.atkT = 0;
      }
    }
    f.moving = false;
    if (!f.alive) {
      f.vy -= 1500 * dt;
      f.h += f.vy * dt;
      if (f.h <= 0) {
        f.h = 0;
        f.vy = 0;
      }
      return;
    }
    if (!act) {
      f.h = max(6.0, f.hover + sin(f.phase * 2.2) * 30);
      return;
    }
    final o = _target(f);
    double dir = 0;
    if (o != null) {
      f.face = o.x >= f.x ? 1 : -1;
      final d = (o.x - f.x).abs();
      if (f.stun <= 0) {
        if (d > f.pref + 40) {
          dir = o.x >= f.x ? 1 : -1;
        } else if (d < f.pref - 40) {
          dir = o.x >= f.x ? -1 : 1;
        }
      }
      f.shootCd -= dt;
      if (f.stun <= 0 && f.shootCd <= 0 && d > 80 && d < 440) {
        f.shootCd = f.shootRate * (.8 + _rnd.nextDouble() * .5);
        f.atk = 4;
        f.atkT = 0;
        _bullets.add(_Bul(f.x + f.face * 22, f.h + 8, f.face * 430.0, f.team,
            4.5 * f.dmgMul, false));
      }
    } else if (f.team == 0) {
      final dx = _fs[0].x - f.x;
      if (dx.abs() > 90) dir = dx > 0 ? 1 : -1;
    }
    if (f.stun <= 0) {
      f.x = (f.x + dir * f.speed * dt).clamp(_minX, _maxX).toDouble();
    }
    f.moving = dir != 0;
    f.h = max(6.0, f.hover + sin(f.phase * 2.2) * 34);
  }

  void _startAtk(_F f, int t) {
    if (t == 4) {
      if (f.ammo < 1) return;
      f.ammo -= 1;
    }
    // hold ◀ / ▶ while attacking to strike in that direction
    if (!f.ai && f.l != f.r) f.face = f.r ? 1 : -1;
    if (t == 1 || t == 3) f.combo = 1 - f.combo; // swipe right / swipe left
    if (t == 1) f.kb += f.face * 110.0; // punch: step into the blow
    if (t == 3) f.kb += f.face * 150.0; // sword: lunge into the slash
    if (t == 2) {
      f.kcombo = 1 - f.kcombo; // right leg / left leg
      f.aerial = f.h > 8; // flying kick
      f.kb += f.face * (f.aerial ? 300.0 : 120.0); // lunge forward
    } else {
      f.aerial = false;
    }
    f.atk = t;
    f.atkT = 0;
    f.hitDone = false;
  }

  void _queue(_F f, int a) {
    f.buf = a;
    f.bufT = .2;
  }

  void _atkEffects(_F f) {
    final a = f.atk;
    if (f.hitDone || f.atkT < _hitAt[a]) return;
    f.hitDone = true;
    if (a == 4) {
      _bullets.add(_Bul(
        f.x + f.face * 34 * f.scale,
        f.h + 58 * f.scale,
        f.face * (f.gunBig ? 950.0 : 650.0),
        f.team,
        _dmg[4] * f.dmgMul * (f.gunBig ? 1.7 : 1.0),
        f.gunBig,
      ));
      return;
    }
    final aer = f.aerial && a == 2;
    final reach = _reach[a] * f.scale + (aer ? 20 : 0);
    final dmg = _dmg[a] * f.dmgMul * _mulOf(f, a) * (aer ? 1.35 : 1.0);
    for (final o in _fs) {
      if (o.team == f.team || !o.alive) continue;
      final dx = (o.x - f.x) * f.face;
      if (dx < -14 || dx > reach + (o.scale - 1) * 14) continue;
      final okH = o.bee
          ? ((o.h + 24) - (f.h + 35)).abs() < 48
          : (o.h - f.h).abs() < (aer ? 75.0 : 55.0) * max(1.0, f.scale);
      if (!okH) continue;
      _hurt(o, dmg, f.face, _kbF[a], _stunT[a], f.team);
    }
  }

  void _stepBullets(double dt) {
    for (final b in _bullets) {
      b.x += b.vx * dt;
      b.life -= dt;
      if (b.x < 0 || b.x > _aw) b.life = 0;
      if (b.life <= 0) continue;
      for (final t in _fs) {
        if (t.team == b.team || !t.alive) continue;
        final hit = t.bee
            ? ((b.x - t.x).abs() < 22 && b.h > t.h - 6 && b.h < t.h + 46)
            : ((b.x - t.x).abs() < 14 * t.scale &&
                b.h > t.h + 6 &&
                b.h < t.h + 100 * t.scale);
        if (hit) {
          b.life = 0;
          _hurt(t, b.dmg, b.vx > 0 ? 1 : -1, _kbF[4] * (b.big ? 1.6 : 1.0),
              _stunT[4], b.team);
          break;
        }
      }
    }
    _bullets.removeWhere((b) => b.life <= 0);
  }

  void _hurt(_F v, double dmg, int dir, double kb, double stun, int by) {
    if (_ph != _Ph.fight || !v.alive || v.inv > 0) return;
    // heavy melee hits freeze the game for a split second (impact feel)
    if (kb >= 140) _hitStop = max(_hitStop, min(.08, .03 + dmg * .003));
    if (v.giant) {
      kb *= .35; // giants barely get pushed
      stun *= .5;
    }
    v.hp -= dmg;
    v.atk = 0;
    v.atkT = 0;
    v.buf = 0;
    v.stun = stun;
    v.inv = stun + .08;
    v.kb = dir * kb;
    if (v.hp <= 0) {
      v.hp = 0;
      v.alive = false;
      v.vy = 260;
      v.kb = dir * 320.0;
      HapticFeedback.mediumImpact();
      if (solo) {
        if (identical(v, _fs[0])) {
          _ph = _Ph.over;
          _winner = 1;
          _phT = 1.3;
        } else if (v.team == 1) {
          if (_fs.every((e) => e.team != 1 || !e.alive)) {
            if (_pending.isEmpty) {
              _ph = _Ph.over;
              _winner = 0;
              GameWallet.coins.value += _reward();
              _phT = 2.6;
            } else {
              _waveDelay = 1.5; // next batch is coming
            }
          }
        }
      } else {
        _ph = _Ph.over;
        _winner = by;
        _wins[by]++;
        _phT = 2.6;
      }
      _ui();
    }
  }

  void _separateAll() {
    for (var i = 0; i < _fs.length; i++) {
      for (var j = i + 1; j < _fs.length; j++) {
        final a = _fs[i], b = _fs[j];
        if (a.h > 25 || b.h > 25 || !a.alive || !b.alive) continue;
        final minGap = 28.0 * (a.scale + b.scale) / 2;
        final gap = (b.x - a.x).abs();
        if (gap < minGap) {
          final dir = b.x >= a.x ? 1.0 : -1.0;
          final push = (minGap - gap) / 2;
          a.x = (a.x - dir * push).clamp(_minX, _maxX).toDouble();
          b.x = (b.x + dir * push).clamp(_minX, _maxX).toDouble();
        }
      }
    }
  }

  // ── computer fighters (enemies + allies) ──────────────────────────────

  void _ai(_F f, _F? o, double dt) {
    if (f.stun > 0) return;
    f.think -= dt;
    if (f.think <= 0) {
      f.think = f.react * (.7 + _rnd.nextDouble() * .8);
      if (o == null) {
        // nobody to fight: allies stay close to you, enemies wait
        if (f.team == 0) {
          final dx = _fs[0].x - f.x;
          f.mv = dx.abs() > 90 ? (dx > 0 ? 1 : -1) : 0;
        } else {
          f.mv = 0;
        }
      } else {
        final dx = o.x - f.x;
        final d = dx.abs();
        final toward = dx >= 0 ? 1 : -1;

        // spacing: sword users (and giants) like a bit more room
        f.pref = (f.useSword ? 58.0 : 28.0) * f.scale + _rnd.nextDouble() * 20;
        if (d > f.pref + 8) {
          f.mv = toward;
        } else if (d < f.pref - 24) {
          f.mv = -toward;
        } else {
          f.mv = _rnd.nextDouble() < .5
              ? 0
              : (_rnd.nextBool() ? toward : -toward);
        }

        // defence: dodge melee by jumping/backing off, jump over bullets
        if (o.atk != 0 &&
            o.atk != 4 &&
            d < 110 &&
            !f.giant &&
            _rnd.nextDouble() < f.dodge) {
          if (_rnd.nextBool()) {
            f.jumpBuf = .1;
          } else {
            f.mv = -toward;
          }
        }
        for (final b in _bullets) {
          if (b.team == f.team) continue;
          final ahead = (f.x - b.x) * (b.vx > 0 ? 1 : -1);
          if (ahead > 0 &&
              ahead < 320 &&
              b.h > f.h + 6 &&
              b.h < f.h + 100 * f.scale &&
              _rnd.nextDouble() < f.dodge * 1.4) {
            f.jumpBuf = .1;
            break;
          }
        }

        // offence
        if (f.atk == 0 && _rnd.nextDouble() < f.aggr) {
          var a = 0;
          final reachMul = f.scale;
          if (d <= 52 * reachMul) {
            a = _rnd.nextBool() ? 1 : 2;
            if (f.useSword && _rnd.nextDouble() < .3) a = 3;
            if (f.giant && _rnd.nextDouble() < .55) a = 3;
          } else if (d <= 66 * reachMul) {
            a = 2;
          } else if (d <= 86 * reachMul && f.useSword) {
            a = 3;
          } else if (d > 150 && f.useGun && f.ammo >= 1 && _rnd.nextDouble() < .5) {
            a = 4;
          }
          if (a != 0) _queue(f, a);
        }
      }
    }
    f.l = f.mv < 0;
    f.r = f.mv > 0;
  }

  // ── effects (works the same on host and guest) ────────────────────────

  void _fx(double dt) {
    while (_lastHp.length < _vf.length) {
      _lastHp.add(_vf[_lastHp.length].hp);
    }
    while (_lastHp.length > _vf.length) {
      _lastHp.removeLast();
    }
    for (var i = 0; i < _vf.length; i++) {
      final v = _vf[i];
      final lost = _lastHp[i] - v.hp;
      if (lost > .01) {
        v.flash = .16;
        _shake = min(12.0, _shake + 3 + lost * .6);
        if (i == me) HapticFeedback.lightImpact();
        final other = _vf[min(_vf.length - 1, i == 0 ? 1 : 0)];
        final away = v.x >= other.x ? 1.0 : -1.0;
        // shockwave ring at the point of impact
        _rings.add(_Ring(
          v.x,
          _gy - v.h - 55 * v.scale,
          lost >= 10 ? const Color(0xFFFFC107) : Colors.white,
          lost >= 10,
        ));
        final n = min(34, 10 + (lost * 1.4).round());
        for (var k = 0; k < n; k++) {
          _sparks.add(_Sp(
            v.x,
            _gy - v.h - 40 * v.scale - _rnd.nextDouble() * 40,
            away * (60 + _rnd.nextDouble() * 320),
            -(_rnd.nextDouble() - .2) * 360,
            .35 + _rnd.nextDouble() * .3,
            k % 3 == 0
                ? Colors.white
                : (k % 3 == 1 ? const Color(0xFFFFC107) : _accent),
          ));
        }
      }
      _lastHp[i] = v.hp;
      if (v.flash > 0) v.flash = max(0.0, v.flash - dt);
    }
    for (final sp in _sparks) {
      sp.x += sp.vx * dt;
      sp.y += sp.vy * dt;
      sp.vy += 800 * dt;
      sp.life -= dt;
    }
    _sparks.removeWhere((e) => e.life <= 0);
    for (final r in _rings) {
      r.life -= dt;
    }
    _rings.removeWhere((r) => r.life <= 0);
    _shake *= exp(-12 * dt);
    _shX = (_rnd.nextDouble() - .5) * _shake * 2;
    _shY = (_rnd.nextDouble() - .5) * _shake * 2;
  }

  // ── input ─────────────────────────────────────────────────────────────

  void _setDir({bool? l, bool? r}) {
    if (l != null) _l = l;
    if (r != null) _r = r;
    if (_isHost) {
      _fs[0].l = _l;
      _fs[0].r = _r;
    } else {
      _sendIn();
    }
  }

  void _press(int a) {
    if (_isHost) {
      _queue(_fs[0], a);
    } else {
      _gA = a;
      _sendIn();
    }
  }

  void _jump() {
    if (_isHost) {
      _fs[0].jumpBuf = .12;
    } else {
      _gJ = true;
      _sendIn();
    }
  }

  void _togglePause() => setState(() => _paused = !_paused);

  // ── movable control buttons ───────────────────────────────────────────

  Offset _defPos(String id, Size sz) {
    final b = 62.0 * _Save.btnScale;
    const m = 14.0;
    final w = sz.width, h = sz.height;
    switch (id) {
      case 'L':
        return Offset(16, h - m - b);
      case 'R':
        return Offset(16 + b + 12, h - m - b);
      case 'J':
        return Offset(16 + (b + 12) / 2, h - m - b * 2 - 12);
      case 'G':
        return Offset(w - 16 - b * 2 - 10, h - m - b * 2 - 10);
      case 'S':
        return Offset(w - 16 - b, h - m - b * 2 - 10);
      case 'P':
        return Offset(w - 16 - b * 2 - 10, h - m - b);
      default: // 'K'
        return Offset(w - 16 - b, h - m - b);
    }
  }

  Offset _padPos(String id, Size sz) {
    final f = _Save.layout[id];
    if (f != null && f.length == 2) {
      return Offset(f[0] * sz.width, f[1] * sz.height);
    }
    return _defPos(id, sz);
  }

  void _dragPad(String id, Offset d, Size sz) {
    final b = 62.0 * _Save.btnScale;
    final o = _padPos(id, sz) + d;
    final x = o.dx.clamp(0.0, max(0.0, sz.width - b)).toDouble();
    final y = o.dy.clamp(0.0, max(0.0, sz.height - b)).toDouble();
    setState(() => _Save.layout[id] = [x / sz.width, y / sz.height]);
  }

  void _toggleEdit() {
    setState(() {
      _edit = !_edit;
      _l = false;
      _r = false;
      if (_isHost && _fs.isNotEmpty) {
        _fs[0].l = false;
        _fs[0].r = false;
      }
    });
    if (!_edit) _Save.save();
  }

  void _scalePads(double d) {
    setState(() => _Save.btnScale = (_Save.btnScale + d).clamp(.7, 1.5).toDouble());
  }

  // ── revive / restart ──────────────────────────────────────────────────

  void _revive() {
    final p = _fs[0];
    p
      ..alive = true
      ..hp = p.maxHp * .7
      ..h = 0
      ..vy = 0
      ..stun = 0
      ..atk = 0
      ..buf = 0
      ..kb = 0
      ..ammo = _maxAmmo
      ..inv = 2.2;
    for (final e in _fs) {
      if (e.team != 1 || !e.alive) continue;
      e
        ..atk = 0
        ..buf = 0
        ..stun = .3
        ..kb = (e.x >= p.x ? 1 : -1) * 300.0;
    }
    _lastHp[0] = p.hp;
    _ph = _Ph.fight;
    _winner = -1;
    _showOver = false;
    _adStatus = null;
  }

  void _reviveWithCoins() {
    if (GameWallet.coins.value < _reviveCost || _revivesUsed >= _maxRevives) {
      return;
    }
    GameWallet.coins.value -= _reviveCost;
    _revivesUsed++;
    setState(_revive);
  }

  void _reviveWithToken() {
    final have = _n('revive');
    if (have <= 0) return;
    _Save.inv['revive'] = have - 1;
    _Save.save();
    setState(_revive);
  }

  /// Play again = retry the level the player failed (not level 1).
  void _restart() {
    _revivesUsed = 0;
    _adStatus = null;
    _showOver = false;
    _setupLevel(solo ? max(1, _level) : 1);
  }

  /// Optional: start the whole run over from level 1.
  void _restartFromStart() {
    _revivesUsed = 0;
    _adStatus = null;
    _showOver = false;
    _setupLevel(1);
  }

  /// Always shows the "support us" popup first, then retries the level.
  void _playAgain() => _askSupport(_restart);

  void _playFromStart() => _askSupport(_restartFromStart);

  // ── coin shop ─────────────────────────────────────────────────────────

  bool _isEq(_Item it) =>
      it.type == 0 ? _Save.colorId == it.id : _Save.bigOn;

  void _applyEquip(_Item it) {
    if (it.type == 0) {
      _Save.colorId = it.id;
    } else {
      _Save.bigOn = !_Save.bigOn;
    }
    _Save.save();
    _applyLoadout(); // Big Hero shows up right away
  }

  void _buyItem(_Item it) {
    if (GameWallet.coins.value < it.cost) {
      setState(() => _adStatus = 'Not enough coins. Clear levels to earn more.');
      return;
    }
    GameWallet.coins.value -= it.cost;
    setState(() {
      _Save.owned.add(it.id);
      if (it.type == 2) _Save.bigOn = false; // _applyEquip toggles it on
      _applyEquip(it);
      _adStatus = '${it.name} unlocked and equipped!';
    });
  }

  // ── UI ────────────────────────────────────────────────────────────────

  Widget _pad(String id, String label, Color color, Size sz,
      {VoidCallback? onDown, VoidCallback? onUp}) {
    final b = 62.0 * _Save.btnScale;
    final o = _padPos(id, sz);
    final face = Container(
      width: b,
      height: b,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          center: const Alignment(-.3, -.4),
          radius: 1.0,
          colors: [color.withValues(alpha: .40), Colors.black87],
        ),
        border: Border.all(color: _edit ? Colors.white : color, width: 2.5),
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: .45), blurRadius: 12),
        ],
      ),
      alignment: Alignment.center,
      child: Text(label, style: TextStyle(fontSize: 26 * _Save.btnScale)),
    );
    final Widget w = _edit
        ? GestureDetector(
            onPanUpdate: (d) => _dragPad(id, d.delta, sz),
            child: face,
          )
        : Listener(
            onPointerDown: (_) => onDown?.call(),
            onPointerUp: (_) => onUp?.call(),
            onPointerCancel: (_) => onUp?.call(),
            child: face,
          );
    return Positioned(left: o.dx, top: o.dy, child: w);
  }

  Widget _controls() => Positioned.fill(
        child: LayoutBuilder(builder: (ctx, bc) {
          final sz = Size(bc.maxWidth, bc.maxHeight);
          return Stack(children: [
            _pad('L', '◀', Colors.white, sz,
                onDown: () => _setDir(l: true), onUp: () => _setDir(l: false)),
            _pad('R', '▶', Colors.white, sz,
                onDown: () => _setDir(r: true), onUp: () => _setDir(r: false)),
            _pad('J', '⬆️', Colors.cyanAccent, sz, onDown: _jump),
            _pad('G', '🔫', Colors.amberAccent, sz, onDown: () => _press(4)),
            _pad('S', '⚔️', Colors.lightBlueAccent, sz,
                onDown: () => _press(3)),
            _pad('P', '👊', Colors.redAccent, sz, onDown: () => _press(1)),
            _pad('K', '🦵', Colors.orangeAccent, sz, onDown: () => _press(2)),
            Positioned(
              bottom: 6,
              left: 0,
              right: 0,
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (solo)
                  IconButton(
                    onPressed: _togglePause,
                    icon: Icon(_paused ? Icons.play_arrow : Icons.pause,
                        color: Colors.white70),
                  ),
                if (solo)
                  IconButton(
                    onPressed: () => setState(() => _shop = true),
                    icon: const Icon(Icons.storefront,
                        color: Colors.amberAccent),
                  ),
                IconButton(
                  tooltip: 'Move buttons',
                  onPressed: _toggleEdit,
                  icon: Icon(Icons.open_with,
                      color: _edit ? Colors.greenAccent : Colors.white70),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: Colors.white70),
                ),
              ]),
            ),
            if (solo)
              Positioned(
                top: 50,
                left: 0,
                right: 0,
                child: Center(
                  child: ValueListenableBuilder<int>(
                    valueListenable: GameWallet.coins,
                    builder: (_, v, _) => Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.amber.withValues(alpha: .5)),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Container(
                          width: 14,
                          height: 14,
                          decoration: const BoxDecoration(
                            color: Color(0xFFFFC107),
                            shape: BoxShape.circle,
                            border: Border.fromBorderSide(BorderSide(
                                color: Color(0xFFFFA000), width: 2)),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text('$v', style: _title(Colors.white, 13)),
                        if (_n('revive') > 0) ...[
                          const SizedBox(width: 10),
                          const Text('💖', style: TextStyle(fontSize: 12)),
                          const SizedBox(width: 3),
                          Text('${_n('revive')}',
                              style: _title(Colors.white, 13)),
                        ],
                      ]),
                    ),
                  ),
                ),
              ),
          ]);
        }),
      );

  Widget _editBar() => Positioned(
        top: 6,
        left: 0,
        right: 0,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.greenAccent, width: 1.5),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('Drag any button', style: _title(Colors.greenAccent, 11)),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => _scalePads(-.1),
                icon: const Icon(Icons.remove_circle, color: Colors.white70),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => _scalePads(.1),
                icon: const Icon(Icons.add_circle, color: Colors.white70),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _Save.layout.clear();
                  _Save.btnScale = 1;
                }),
                child: const Text('Reset'),
              ),
              ElevatedButton(onPressed: _toggleEdit, child: const Text('Done')),
            ]),
          ),
        ),
      );

  Widget _banner(String big, {String? small, Color color = _yellow}) =>
      Positioned.fill(
        child: IgnorePointer(
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(big, style: _title(color, 46)),
                if (small != null) Text(small, style: _title(Colors.white, 16)),
              ]),
            ),
          ),
        ),
      );

  /// Defeat screen: the SHOP opens right away with the "Play again" icon
  /// button at the top, nudging the player to buy something to win.
  Widget _overPanel() {
    final tokens = _n('revive');
    final canCoin = _revivesUsed < _maxRevives;
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: .96),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Column(children: [
                  // ── top bar: title + PLAY AGAIN icon button ──
                  Row(children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('DEFEATED', style: _title(Colors.redAccent, 22)),
                          Text('Level $_level   •   Best $_bestLevel',
                              style: _title(Colors.white, 11)),
                        ],
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: _playAgain,
                      icon: const Icon(Icons.replay),
                      label: Text('Play again (Lv $_level)'),
                    ),
                    IconButton(
                      tooltip: 'Exit',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close, color: Colors.white70),
                    ),
                  ]),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      '💡 Get stronger! Buy a Revive, an ally or an upgrade '
                      'to beat Level $_level.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.amberAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                  Row(children: [
                    _currencyToggle(),
                    const Spacer(),
                    ValueListenableBuilder<int>(
                      valueListenable: GameWallet.coins,
                      builder: (_, v, _) => Text('🪙 $v',
                          style: const TextStyle(
                              color: Colors.amberAccent,
                              fontWeight: FontWeight.bold)),
                    ),
                  ]),
                  // quick revive buttons
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        if (tokens > 0)
                          ElevatedButton(
                            onPressed: _reviveWithToken,
                            child: Text('💖 Revive  ($tokens owned)'),
                          ),
                        if (canCoin)
                          ValueListenableBuilder<int>(
                            valueListenable: GameWallet.coins,
                            builder: (_, v, _) => ElevatedButton(
                              onPressed:
                                  v >= _reviveCost ? _reviveWithCoins : null,
                              child: Text('Revive with coins  ($_reviveCost)'),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(child: ListView(children: _shopRows())),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TextButton(
                        onPressed: _playFromStart,
                        child: const Text(
                          'Restart from Level 1',
                          style: TextStyle(color: Colors.white54, fontSize: 11),
                        ),
                      ),
                      TextButton(
                        onPressed: _openSponsor,
                        child: const Text(
                          '❤ Support us (optional ad, no reward)',
                          style: TextStyle(
                              color: Colors.pinkAccent, fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                        _adStatus ??
                            'Earn coins by clearing levels (+${_reward()} each).',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 11)),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// "Support us" button shown beside every shop item. Opens the Adsterra
  /// link. It never gives a reward.
  Widget _supportBtn() => GestureDetector(
        onTap: _openSponsor,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: Colors.pinkAccent.withValues(alpha: .15),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.pinkAccent),
          ),
          child: const Text(
            '❤ Support us',
            style: TextStyle(
                color: Colors.pinkAccent,
                fontSize: 10,
                fontWeight: FontWeight.w900),
          ),
        ),
      );

  Widget _shopCard({
    required Widget leading,
    required String title,
    required String sub,
    required Widget trailing,
    bool highlight = false,
  }) =>
      Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
              colors: [Color(0xFF1B1B38), Color(0xFF111124)]),
          borderRadius: BorderRadius.circular(12),
          border:
              Border.all(color: highlight ? Colors.greenAccent : Colors.white24),
        ),
        child: Row(children: [
          SizedBox(width: 34, child: Center(child: leading)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold)),
                Text(sub,
                    style: const TextStyle(color: Colors.white54, fontSize: 11)),
              ],
            ),
          ),
          const SizedBox(width: 6),
          // Support us button beside every good
          _supportBtn(),
          const SizedBox(width: 6),
          trailing,
        ]),
      );

  Widget _hdr(String t) => Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 2),
        child: Text(t, style: _title(Colors.amberAccent, 12)),
      );

  Widget _payRow(_Pay it) {
    final have = _n(it.id);
    final maxed = have >= it.max;
    Widget trailing;
    var hl = false;
    if (it.id == 'gun' && have > 0) {
      hl = _Save.gunOn;
      trailing = ElevatedButton(
        onPressed: () => setState(() {
          _Save.gunOn = !_Save.gunOn;
          _Save.save();
          _applyLoadout();
        }),
        child: Text(_Save.gunOn ? 'Unequip' : 'Equip'),
      );
    } else if (it.id == 'stage_volcano' && have > 0) {
      hl = _Save.stage == 1;
      trailing = ElevatedButton(
        onPressed: () => setState(() {
          _Save.stage = 1;
          _Save.save();
        }),
        child: Text(_Save.stage == 1 ? 'In use' : 'Use'),
      );
    } else if (maxed) {
      trailing = const Text('MAX',
          style: TextStyle(
              color: Colors.greenAccent, fontWeight: FontWeight.w900));
    } else {
      trailing = ElevatedButton(
        onPressed: _payBusy ? null : () => _buyPaid(it),
        child: Text(_price(it)),
      );
    }
    final own = have > 0
        ? (it.max > 1 ? '   •   Owned: $have' : '   •   Owned')
        : '';
    return _shopCard(
      leading: Text(it.emoji, style: const TextStyle(fontSize: 24)),
      title: it.name,
      sub: '${it.desc}$own',
      trailing: trailing,
      highlight: hl,
    );
  }

  Widget _coinRow(_Item it) {
    final owned = _Save.owned.contains(it.id);
    final eq = owned && _isEq(it);
    return _shopCard(
      leading: it.type == 0
          ? Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: it.color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
            )
          : Text(it.emoji, style: const TextStyle(fontSize: 24)),
      title: it.name,
      sub: it.desc,
      highlight: eq,
      trailing: ElevatedButton(
        onPressed: () {
          if (owned) {
            setState(() => _applyEquip(it));
          } else {
            _buyItem(it);
          }
        },
        child: Text(owned
            ? (eq ? (it.type == 0 ? 'Equipped' : 'Unequip') : 'Equip')
            : '${it.cost} coins'),
      ),
    );
  }

  Widget _curChip(String label, bool on, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: on ? Colors.greenAccent : Colors.white10,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: on ? Colors.greenAccent : Colors.white24),
          ),
          child: Text(label,
              style: TextStyle(
                  color: on ? Colors.black : Colors.white70,
                  fontWeight: FontWeight.w900,
                  fontSize: 12)),
        ),
      );

  Widget _currencyToggle() => Row(mainAxisSize: MainAxisSize.min, children: [
        _curChip('₦ Naira', !_Save.usd, () {
          setState(() {
            _Save.usd = false;
            _Save.save();
          });
        }),
        const SizedBox(width: 6),
        _curChip('\$ Dollar', _Save.usd, () {
          setState(() {
            _Save.usd = true;
            _Save.save();
          });
        }),
      ]);

  /// All shop rows (used by the in-game shop and the defeat screen).
  List<Widget> _shopRows() => <Widget>[
        _hdr('ALLIES  -  they fight beside you every level'),
        _payRow(_pay('ally_man')),
        _payRow(_pay('ally_giant')),
        _payRow(_pay('ally_bee')),
        _hdr('UPGRADES'),
        _payRow(_pay('gun')),
        _payRow(_pay('life')),
        _payRow(_pay('punch')),
        _payRow(_pay('kick')),
        _payRow(_pay('knife')),
        _hdr('REVIVE'),
        _payRow(_pay('revive')),
        _hdr('STAGES'),
        _shopCard(
          leading: const Text('🌆', style: TextStyle(fontSize: 24)),
          title: 'Neon City',
          sub: 'Default stage',
          highlight: _stage == 0,
          trailing: ElevatedButton(
            onPressed: () => setState(() {
              _Save.stage = 0;
              _Save.save();
            }),
            child: Text(_stage == 0 ? 'In use' : 'Use'),
          ),
        ),
        _payRow(_pay('stage_volcano')),
        _hdr('SKINS & SIZE  (coins)'),
        for (final it in _shopItems) _coinRow(it),
      ];

  Widget _shopPanel() {
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: .95),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Column(children: [
                  Row(children: [
                    Text('SHOP', style: _title(_yellow, 24)),
                    const SizedBox(width: 12),
                    _currencyToggle(),
                    const Spacer(),
                    ValueListenableBuilder<int>(
                      valueListenable: GameWallet.coins,
                      builder: (_, v, _) => Text('🪙 $v',
                          style: const TextStyle(
                              color: Colors.amberAccent,
                              fontWeight: FontWeight.bold)),
                    ),
                    IconButton(
                      onPressed: () => setState(() {
                        _shop = false;
                        _adStatus = null;
                      }),
                      icon: const Icon(Icons.close, color: Colors.white70),
                    ),
                  ]),
                  Expanded(child: ListView(children: _shopRows())),
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 6),
                    child: Text(
                        _adStatus ??
                            'Pay in ₦ or \$ through Paystack  (₦1,500 = \$1).',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 11)),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _overlays() {
    if (_gone) {
      return [
        Positioned.fill(
          child: Container(
            color: Colors.black87,
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('Opponent left the match', style: _title(Colors.white, 20)),
                const SizedBox(height: 12),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Exit'),
                ),
              ]),
            ),
          ),
        ),
      ];
    }
    if (_shop) return [_shopPanel()];
    if (_edit) return [_editBar()];
    if (_paused) {
      return [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _togglePause,
            child: Container(
              color: Colors.black54,
              child: Center(
                  child: Text('PAUSED - tap to resume',
                      style: _title(Colors.white, 22))),
            ),
          ),
        ),
      ];
    }
    if (_showOver) return [_overPanel()];
    if (_ph == _Ph.intro) {
      final boss = _isBoss(_level);
      final small = solo
          ? '$_totalEnemies enem${_totalEnemies == 1 ? 'y' : 'ies'}'
              '  •  $_waveTotal wave${_waveTotal == 1 ? '' : 's'}'
              '${_hasGiantLevel ? '  •  GIANT' : ''}'
          : 'GET READY';
      return [
        _banner(
          solo ? (boss ? 'BOSS FIGHT' : 'LEVEL $_level') : 'ROUND $_level',
          small: small,
          color: boss ? Colors.redAccent : _yellow,
        ),
      ];
    }
    if (_ph == _Ph.over) {
      if (solo) {
        return [
          _winner == 0
              ? _banner('LEVEL CLEARED!',
                  small: '+${_reward()} coins', color: Colors.greenAccent)
              : _banner('K.O.', color: Colors.redAccent),
        ];
      }
      return [
        _winner == me
            ? _banner('YOU WIN!',
                small: '${_wins[0]} - ${_wins[1]}', color: Colors.greenAccent)
            : _banner('YOU LOSE',
                small: '${_wins[0]} - ${_wins[1]}', color: Colors.redAccent),
      ];
    }
    if (solo && _ph == _Ph.fight && _waveDelay > 0 && _pending.isNotEmpty) {
      return [
        _banner('WAVE ${_waveNo + 1}',
            small: '$_left enemies left', color: Colors.orangeAccent),
      ];
    }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(painter: _FightPainter(this)),
            ),
          ),
          Positioned.fill(
            child: SafeArea(
              child: Stack(children: [_controls(), ..._overlays()]),
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────── painter ─────────────────────────

class _FightPainter extends CustomPainter {
  _FightPainter(this.g) : super(repaint: g._frame);
  final _FightPlayState g;

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;

  // static scenery data
  static final List<Rect> _bld = () {
    final r = Random(11);
    final out = <Rect>[];
    for (double x = -320; x < 1120; x += 58) {
      final w = 40 + r.nextDouble() * 32;
      final h = 50 + r.nextDouble() * 150;
      out.add(Rect.fromLTWH(x, 300 - h, w, h));
    }
    return out;
  }();
  static final List<Rect> _farB = () {
    final r = Random(23);
    final out = <Rect>[];
    for (double x = -340; x < 1140; x += 44) {
      final w = 30 + r.nextDouble() * 26;
      final h = 60 + r.nextDouble() * 120;
      out.add(Rect.fromLTWH(x, 300 - h, w, h));
    }
    return out;
  }();
  static final List<Offset> _stars = () {
    final r = Random(5);
    return [
      for (var i = 0; i < 70; i++)
        Offset(r.nextDouble() * 1400 - 300, r.nextDouble() * 250 - 60),
    ];
  }();
  static final List<Offset> _ridge = () {
    final r = Random(7);
    final out = <Offset>[];
    for (double x = -320; x <= 1120; x += 60) {
      out.add(Offset(x, 300 - (50 + r.nextDouble() * 100)));
    }
    return out;
  }();
  static final List<List<double>> _embers = () {
    final r = Random(31);
    return [
      for (var i = 0; i < 40; i++)
        [
          r.nextDouble() * 900 - 50, // x
          18 + r.nextDouble() * 40, // speed
          r.nextDouble() * 6.28, // phase
          1 + r.nextDouble() * 2.2, // size
        ],
    ];
  }();
  static final List<List<Offset>> _cracks = () {
    final r = Random(41);
    final out = <List<Offset>>[];
    for (var i = 0; i < 14; i++) {
      var p = Offset(r.nextDouble() * 1000 - 100, 306 + r.nextDouble() * 80);
      final pts = <Offset>[p];
      for (var k = 0; k < 4; k++) {
        p = Offset(p.dx + (r.nextDouble() - .5) * 90, p.dy + 6 + r.nextDouble() * 26);
        pts.add(p);
      }
      out.add(pts);
    }
    return out;
  }();
  static const List<double> _pillarX = [-30, 110, 270, 690, 840];

  @override
  void paint(Canvas canvas, Size size) {
    final s = min(size.width / _aw, size.height / _ah);
    final ox = (size.width - _aw * s) / 2;
    final oy = (size.height - _ah * s) / 2;

    canvas.save();
    canvas.translate(ox + g._shX * s, oy + g._shY * s);
    canvas.scale(s);
    if (g._stage == 1) {
      _volcano(canvas);
    } else {
      _city(canvas, g._accent);
    }

    // you are always drawn on top
    final order = <int>[
      for (var i = 0; i < g._vf.length; i++)
        if (i != g.me) i,
      if (g.me < g._vf.length) g.me,
    ];
    for (final i in order) {
      final v = g._vf[i];
      String tag;
      if (i == g.me) {
        tag = 'YOU';
      } else if (!g.solo) {
        tag = 'OPPONENT';
      } else if (v.team == 0) {
        tag = 'ALLY';
      } else if (v.bee) {
        tag = 'BOT-BEE';
      } else if (v.giant) {
        tag = v.scale >= 1.7 ? 'BOSS' : 'GIANT';
      } else {
        tag = 'CPU';
      }
      if (v.bee) {
        _bee(canvas, v, g._colorOf(i), tag);
      } else {
        _fighter(canvas, v, g._colorOf(i), tag, i == g.me);
      }
    }

    for (final b in g._bv) {
      final x = b[0].toDouble(), y = _gy - b[1].toDouble();
      final dir = b[2].toDouble();
      final col = b[3].toInt() == g.me ? _eqColor : _oppColor(g._level);
      final big = b.length > 4 && b[4] == 1;
      canvas.drawLine(
        Offset(x - dir * (big ? 46 : 30), y),
        Offset(x, y),
        Paint()
          ..color = col.withValues(alpha: .4)
          ..strokeWidth = big ? 15 : 9
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
      canvas.drawLine(
        Offset(x - dir * (big ? 38 : 24), y),
        Offset(x, y),
        Paint()
          ..color = big ? const Color(0xFFFFE082) : Colors.white
          ..strokeWidth = big ? 6 : 3
          ..strokeCap = StrokeCap.round,
      );
    }
    for (final sp in g._sparks) {
      final a = (sp.life / .5).clamp(0.0, 1.0).toDouble();
      canvas.drawLine(
        Offset(sp.x, sp.y),
        Offset(sp.x - sp.vx * .03, sp.y - sp.vy * .03),
        Paint()
          ..color = sp.col.withValues(alpha: a)
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
    }
    // hit shockwave rings
    for (final r in g._rings) {
      final u = (1 - r.life / _ringLife).clamp(0.0, 1.0).toDouble();
      final rad = (r.big ? 16.0 : 10.0) + u * (r.big ? 62.0 : 40.0);
      final a = (1 - u).clamp(0.0, 1.0).toDouble();
      canvas.drawCircle(
        Offset(r.x, r.y),
        rad,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 + 5 * a
          ..color = r.col.withValues(alpha: .85 * a),
      );
      final lp = Paint()
        ..color = r.col.withValues(alpha: a)
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round;
      for (var k = 0; k < 8; k++) {
        final ang = k * pi / 4 + .4;
        canvas.drawLine(
          Offset(r.x + cos(ang) * rad * .55, r.y + sin(ang) * rad * .55),
          Offset(r.x + cos(ang) * rad * 1.15, r.y + sin(ang) * rad * 1.15),
          lp,
        );
      }
    }
    canvas.restore();

    // soft vignette
    final full = Offset.zero & size;
    canvas.drawRect(
      full,
      Paint()
        ..shader = RadialGradient(
          radius: 1.0,
          colors: [Colors.transparent, Colors.black.withValues(alpha: .5)],
          stops: const [0.62, 1.0],
        ).createShader(full),
    );

    canvas.save();
    canvas.translate(ox, oy);
    canvas.scale(s);
    _hud(canvas);
    canvas.restore();
  }

  // ── stage 1: neon city (night) ──────────────────────────────────────

  void _city(Canvas c, Color accent) {
    final t = g._anim;
    const wall = Rect.fromLTRB(-600, -400, 1400, 300);
    c.drawRect(
      wall,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF04030C), Color(0xFF140C34), Color(0xFF3B1659)],
          stops: [0.0, .62, 1.0],
        ).createShader(wall),
    );
    const hz = Rect.fromLTRB(-600, 140, 1400, 300);
    c.drawRect(
      hz,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [accent.withValues(alpha: 0), accent.withValues(alpha: .22)],
        ).createShader(hz),
    );

    // twinkling stars
    final sp = Paint();
    for (var i = 0; i < _stars.length; i++) {
      final a = (.35 + .45 * sin(t * 2 + i * 1.7)).clamp(.1, 1.0).toDouble();
      sp.color = Colors.white.withValues(alpha: a);
      c.drawCircle(_stars[i], i % 9 == 0 ? 1.8 : 1.0, sp);
    }

    // moon
    c.drawCircle(
        const Offset(610, 112),
        86,
        Paint()
          ..color = accent.withValues(alpha: .14)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 28));
    c.drawCircle(const Offset(610, 112), 50, Paint()..color = const Color(0xFFEDE7FF));
    final crater = Paint()..color = const Color(0xFFCFC6EA);
    c.drawCircle(const Offset(596, 100), 9, crater);
    c.drawCircle(const Offset(626, 124), 12, crater);
    c.drawCircle(const Offset(612, 94), 5, crater);

    // far skyline
    final farP = Paint()..color = const Color(0xFF120E2A);
    for (final b in _farB) {
      c.drawRect(b, farP);
    }

    // near skyline with lit windows + neon signs
    final edge = Paint()
      ..color = accent.withValues(alpha: .45)
      ..strokeWidth = 1.5;
    final nearP = Paint()..color = const Color(0xFF0B0B18);
    final winA = Paint()..color = accent.withValues(alpha: .26);
    final winB = Paint()..color = const Color(0xFFFFD54F).withValues(alpha: .22);
    for (var i = 0; i < _bld.length; i++) {
      final b = _bld[i];
      c.drawRect(b, nearP);
      if (i % 3 == 0) c.drawLine(b.topLeft, b.topRight, edge);
      for (var j = 0; j < 6; j++) {
        if ((i * 5 + j * 3) % 4 == 0) continue;
        if (((t * .6).floor() + i + j * 2) % 9 == 0) continue; // flicker
        final wx = b.left + 6 + (j % 3) * 14.0;
        final wy = b.top + 10 + (j ~/ 3) * 22.0;
        if (wx + 6 > b.right || wy + 8 > b.bottom) continue;
        c.drawRect(Rect.fromLTWH(wx, wy, 6, 8), (i + j) % 3 == 0 ? winB : winA);
      }
      if (i % 6 == 2) {
        final sign = Rect.fromLTWH(b.right - 8, b.top + 8, 3.5, min(54.0, b.height - 16));
        final nc = i % 12 == 2 ? accent : const Color(0xFFFF4081);
        final pulse = .7 + .3 * sin(t * 3 + i);
        c.drawRect(
            sign,
            Paint()
              ..color = nc.withValues(alpha: .6 * pulse)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
        c.drawRect(sign, Paint()..color = nc.withValues(alpha: pulse));
      }
    }

    // low fog
    const fog = Rect.fromLTRB(-600, 230, 1400, 302);
    c.drawRect(
      fog,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [accent.withValues(alpha: 0), accent.withValues(alpha: .14)],
        ).createShader(fog),
    );

    // floor
    const floor = Rect.fromLTRB(-600, 300, 1400, 800);
    c.drawRect(
      floor,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF1C1C3A), Color(0xFF06060A)],
        ).createShader(floor),
    );
    final grid = Paint()
      ..color = accent.withValues(alpha: .20)
      ..strokeWidth = 1.2;
    for (final y in const [300.0, 306.0, 316.0, 332.0, 356.0, 390.0, 440.0, 510.0, 600.0, 720.0]) {
      c.drawLine(Offset(-600, y), Offset(1400, y), grid);
    }
    for (var i = -16; i <= 16; i++) {
      c.drawLine(Offset(400 + i * 48.0, 300), Offset(400 + i * 48.0 * 4.3, 700), grid);
    }
    // moving light sweep on the floor
    final sx = ((t * 120) % 1800) - 500;
    c.drawRect(
        Rect.fromLTWH(sx, 302, 90, 110),
        Paint()
          ..color = accent.withValues(alpha: .07)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 20));
    c.drawLine(
        const Offset(-600, 300),
        const Offset(1400, 300),
        Paint()
          ..color = accent.withValues(alpha: .55)
          ..strokeWidth = 8
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
    c.drawLine(const Offset(-600, 300), const Offset(1400, 300),
        Paint()
          ..color = accent
          ..strokeWidth = 2);
  }

  // ── stage 2: volcano temple (paid) ──────────────────────────────────

  void _volcano(Canvas c) {
    final t = g._anim;
    const orange = Color(0xFFFF6D00);
    const wall = Rect.fromLTRB(-600, -400, 1400, 300);
    c.drawRect(
      wall,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF12050A), Color(0xFF4A0F10), Color(0xFFB4410F)],
          stops: [0.0, .62, 1.0],
        ).createShader(wall),
    );

    // blood sun
    c.drawCircle(
        const Offset(170, 125),
        100,
        Paint()
          ..color = const Color(0xFFFF7043).withValues(alpha: .22)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 30));
    c.drawCircle(const Offset(170, 125), 58,
        Paint()..color = const Color(0xFFFF8A50).withValues(alpha: .75));

    // distant ridge
    final ridge = Path()..moveTo(-320, 300);
    for (final p in _ridge) {
      ridge.lineTo(p.dx, p.dy);
    }
    ridge
      ..lineTo(1120, 300)
      ..close();
    c.drawPath(ridge, Paint()..color = const Color(0xFF2A0D0C));

    // volcano
    final vp = Path()
      ..moveTo(250, 300)
      ..lineTo(430, 150)
      ..lineTo(480, 114)
      ..lineTo(580, 114)
      ..lineTo(630, 150)
      ..lineTo(820, 300)
      ..close();
    c.drawPath(vp, Paint()..color = const Color(0xFF1B0B0A));
    // crater glow
    c.drawOval(
        Rect.fromCenter(center: const Offset(530, 114), width: 130, height: 22),
        Paint()
          ..color = orange
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9));
    c.drawOval(Rect.fromCenter(center: const Offset(530, 113), width: 96, height: 11),
        Paint()..color = const Color(0xFFFFD180));
    // lava streams
    final streams = <List<Offset>>[
      const [Offset(510, 118), Offset(480, 170), Offset(500, 232), Offset(468, 300)],
      const [Offset(545, 118), Offset(560, 182), Offset(540, 250), Offset(572, 300)],
      const [Offset(575, 118), Offset(612, 172), Offset(640, 240), Offset(662, 300)],
    ];
    for (final st in streams) {
      final path = Path()..moveTo(st[0].dx, st[0].dy);
      for (var i = 1; i < st.length; i++) {
        path.lineTo(st[i].dx, st[i].dy);
      }
      c.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 7
            ..color = orange.withValues(alpha: .55)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
      c.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 2.6
            ..color = const Color(0xFFFFB74D));
    }
    // smoke rising from the crater
    for (var k = 0; k < 5; k++) {
      final u = ((t * 14 + k * 30) % 130) / 130;
      final y = 108 - u * 120;
      final x = 530 + sin(t * .6 + k) * 22 + k * 7;
      c.drawCircle(
          Offset(x, y),
          16 + u * 26,
          Paint()
            ..color = const Color(0xFF3A1A18).withValues(alpha: .35 * (1 - u))
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10));
    }

    // temple pillars with torches
    for (var i = 0; i < _pillarX.length; i++) {
      final x = _pillarX[i];
      c.drawRect(Rect.fromLTWH(x, 70, 36, 230), Paint()..color = const Color(0xFF1C0F0E));
      c.drawLine(
          Offset(x + 2, 70),
          Offset(x + 2, 300),
          Paint()
            ..color = orange.withValues(alpha: .25)
            ..strokeWidth = 2);
      c.drawRect(Rect.fromLTWH(x - 6, 60, 48, 12), Paint()..color = const Color(0xFF2A1513));
      c.drawRect(Rect.fromLTWH(x - 6, 288, 48, 12), Paint()..color = const Color(0xFF2A1513));
      final fl = 7 + sin(t * 10 + i * 2) * 2;
      c.drawCircle(
          Offset(x + 18, 50),
          fl * 2.4,
          Paint()
            ..color = orange.withValues(alpha: .35)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8));
      c.drawCircle(Offset(x + 18, 52), fl, Paint()..color = const Color(0xFFFFB300));
      c.drawCircle(Offset(x + 18, 54), fl * .5, Paint()..color = const Color(0xFFFFF59D));
    }

    // floor: cracked basalt with glowing lava
    const floor = Rect.fromLTRB(-600, 300, 1400, 800);
    c.drawRect(
      floor,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF2E1411), Color(0xFF080404)],
        ).createShader(floor),
    );
    final grid = Paint()
      ..color = orange.withValues(alpha: .10)
      ..strokeWidth = 1.2;
    for (final y in const [300.0, 308.0, 320.0, 340.0, 368.0, 410.0, 470.0, 560.0, 680.0]) {
      c.drawLine(Offset(-600, y), Offset(1400, y), grid);
    }
    for (var i = 0; i < _cracks.length; i++) {
      final pts = _cracks[i];
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var k = 1; k < pts.length; k++) {
        path.lineTo(pts[k].dx, pts[k].dy);
      }
      final a = .55 + .3 * sin(t * 2 + i);
      c.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 5
            ..color = orange.withValues(alpha: .25 * a)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
      c.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6
            ..strokeCap = StrokeCap.round
            ..color = const Color(0xFFFFB74D).withValues(alpha: a));
    }
    c.drawLine(
        const Offset(-600, 300),
        const Offset(1400, 300),
        Paint()
          ..color = orange.withValues(alpha: .6)
          ..strokeWidth = 8
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
    c.drawLine(const Offset(-600, 300), const Offset(1400, 300),
        Paint()
          ..color = orange
          ..strokeWidth = 2);

    // floating embers
    final ep = Paint();
    for (final e in _embers) {
      final u = ((t * e[1] + e[2] * 40) % 420) / 420;
      final y = 380 - u * 420;
      final x = e[0] + sin(t * .8 + e[2]) * 22;
      ep.color = const Color(0xFFFFAB40).withValues(alpha: (1 - u) * .9);
      c.drawCircle(Offset(x, y), e[3], ep);
    }
  }

  // ── HUD ─────────────────────────────────────────────────────────────

  void _text(Canvas c, String t, Offset o, double size, Color col,
      {TextAlign align = TextAlign.left}) {
    final tp = TextPainter(
      text: TextSpan(
        text: t,
        style: TextStyle(
          color: col,
          fontSize: size,
          fontWeight: FontWeight.w900,
          shadows: const [Shadow(color: Colors.black, blurRadius: 4)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = align == TextAlign.center
        ? -tp.width / 2
        : (align == TextAlign.right ? -tp.width : 0.0);
    tp.paint(c, o + Offset(dx, 0));
  }

  void _hpBar(Canvas c, double x0, double y, double w, double frac, Color col,
      bool left, String name, String hpText) {
    final rr = RRect.fromRectAndRadius(
        Rect.fromLTWH(x0, y, w, 20), const Radius.circular(10));
    c.drawRRect(rr, Paint()..color = Colors.black.withValues(alpha: .72));
    final fw = w * frac.clamp(0.0, 1.0);
    if (fw > 1) {
      final fr = RRect.fromRectAndRadius(
        left ? Rect.fromLTWH(x0, y, fw, 20) : Rect.fromLTWH(x0 + w - fw, y, fw, 20),
        const Radius.circular(10),
      );
      c.drawRRect(
        fr,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.lerp(col, Colors.white, .5)!,
              col,
              Color.lerp(col, Colors.black, .35)!,
            ],
            stops: const [0.0, .45, 1.0],
          ).createShader(fr.outerRect),
      );
    }
    c.drawRRect(
        rr,
        Paint()
          ..color = col.withValues(alpha: .9)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    _text(c, name, Offset(left ? x0 + 4 : x0 + w - 4, y - 15), 12, col,
        align: left ? TextAlign.left : TextAlign.right);
    _text(c, hpText, Offset(x0 + w / 2, y + 3), 11, Colors.white,
        align: TextAlign.center);
  }

  void _hud(Canvas c) {
    final vf = g._vf;
    if (vf.isEmpty) return;
    const bw = 300.0, by = 26.0;
    for (var idx = 0; idx < 2; idx++) {
      final left = idx == 0;
      final x0 = left ? 18.0 : _aw - 18 - bw;
      double hp, mx;
      String name;
      Color col;
      _VF? v;
      if (g.solo) {
        if (left) {
          v = vf[0];
          hp = v.hp;
          mx = v.maxHp;
          name = 'YOU';
          col = g._colorOf(0);
        } else {
          hp = 0;
          mx = 0;
          var alive = 0;
          var gi = false, bees = false;
          for (final e in vf) {
            if (e.team != 1) continue;
            mx += e.maxHp;
            if (e.alive) {
              hp += e.hp;
              alive++;
              if (e.giant) gi = true;
              if (e.bee) bees = true;
            }
          }
          name = alive > 1
              ? 'ENEMIES x$alive'
              : (gi ? 'GIANT' : (bees ? 'BOT-BEE' : (alive == 1 ? 'CPU' : 'ENEMIES')));
          col = g._accent;
        }
      } else {
        if (idx >= vf.length) continue;
        v = vf[idx];
        hp = v.hp;
        mx = v.maxHp;
        name = idx == g.me ? 'YOU' : 'OPPONENT';
        col = g._colorOf(idx);
      }
      _hpBar(c, x0, by, bw, hp / max(1.0, mx), col, left, name, '${hp.ceil()}');
      if (v != null) {
        for (var k = 0; k < 8; k++) {
          final on = v.ammo >= k + 1;
          final rx = left ? x0 + k * 14.0 : x0 + bw - 10 - k * 14.0;
          c.drawRect(Rect.fromLTWH(rx, 52, 10, 6),
              Paint()..color = on ? Colors.amberAccent : Colors.white24);
        }
      }
      if (g.solo && left) {
        var allies = 0;
        for (var i = 1; i < vf.length; i++) {
          if (vf[i].team == 0 && vf[i].alive) allies++;
        }
        if (allies > 0) {
          _text(c, 'ALLIES x$allies', Offset(x0 + 130, 49), 11, _allyGreen);
        }
      }
    }
    // centre badge
    final pill = RRect.fromRectAndRadius(
        const Rect.fromLTWH(_aw / 2 - 70, 4, 140, 26), const Radius.circular(13));
    c.drawRRect(pill, Paint()..color = Colors.black.withValues(alpha: .65));
    c.drawRRect(
        pill,
        Paint()
          ..color = g._accent.withValues(alpha: .9)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    _text(c, g.solo ? 'LEVEL ${g._level}' : 'ROUND ${g._level}',
        const Offset(_aw / 2, 8), 16, Colors.white, align: TextAlign.center);
    if (g.solo) {
      _text(c, 'WAVE ${max(1, g._waveNo)}/${g._waveTotal}   •   ${g._left} left',
          const Offset(_aw / 2, 34), 11, Colors.amberAccent,
          align: TextAlign.center);
    } else {
      _text(c, '${g._wins[0]}  -  ${g._wins[1]}', const Offset(_aw / 2, 34), 14,
          Colors.amberAccent, align: TextAlign.center);
    }
  }

  void _miniBar(Canvas c, Offset center, double w, double frac, Color col) {
    final r = RRect.fromRectAndRadius(
        Rect.fromCenter(center: center, width: w, height: 6),
        const Radius.circular(3));
    c.drawRRect(r, Paint()..color = Colors.black.withValues(alpha: .7));
    final fw = w * frac.clamp(0.0, 1.0);
    if (fw > 1) {
      c.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(center.dx - w / 2, center.dy - 3, fw, 6),
              const Radius.circular(3)),
          Paint()..color = col);
    }
    c.drawRRect(
        r,
        Paint()
          ..color = Colors.white54
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
  }

  // ── robot-bee ───────────────────────────────────────────────────────

  void _bee(Canvas c, _VF f, Color col, String tag) {
    if (f.blink && (g._anim * 14).floor().isEven) return;
    final anim = g._anim;
    final foe = f.team == 1 || !g.solo;
    final metal = f.flash > 0 ? Colors.white : const Color(0xFF37474F);
    final eye = foe ? Colors.redAccent : Colors.cyanAccent;

    final sh = (1 - f.h / 160).clamp(.3, 1.0).toDouble();
    c.drawOval(
      Rect.fromCenter(
          center: Offset(f.x, _gy + 3),
          width: (f.alive ? 38.0 : 60.0) * sh,
          height: 9 * sh),
      Paint()..color = Colors.black.withValues(alpha: .5),
    );

    if (!f.alive) {
      c.save();
      c.translate(f.x, _gy - f.h - 10);
      c.rotate(.5 * f.face);
      c.drawOval(Rect.fromCenter(center: Offset.zero, width: 38, height: 24),
          Paint()..color = const Color(0xFF263238));
      final xp = Paint()
        ..color = Colors.redAccent
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round;
      c.drawLine(const Offset(14, -8), const Offset(22, 0), xp);
      c.drawLine(const Offset(22, -8), const Offset(14, 0), xp);
      c.restore();
      c.drawCircle(
          Offset(f.x - 6, _gy - f.h - 26 - ((anim * 30) % 18)),
          6,
          Paint()
            ..color = Colors.black.withValues(alpha: .35)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
      return;
    }

    final cy = _gy - f.h - 24;
    c.save();
    c.translate(f.x, cy);
    c.scale(f.face.toDouble(), 1.0);

    // thruster glow
    c.drawCircle(
        Offset(-2, 16),
        7 + sin(anim * 30) * 1.5,
        Paint()
          ..color = const Color(0xFFFF9100).withValues(alpha: .55)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));

    // wings (buzzing)
    for (var k = 0; k < 2; k++) {
      c.save();
      c.translate(-4.0 + k * 6, -12);
      c.rotate(-0.45 + sin(anim * 55 + k) * .4);
      c.drawOval(Rect.fromCenter(center: const Offset(-10, -5), width: 30, height: 8),
          Paint()..color = Colors.white.withValues(alpha: .45));
      c.restore();
    }

    // body with colour stripes
    final body = Rect.fromCenter(center: Offset.zero, width: 40, height: 26);
    c.drawOval(body, Paint()..color = metal);
    c.save();
    c.clipPath(Path()..addOval(body));
    for (final sx in const [-10.0, -1.0, 8.0]) {
      c.drawRect(Rect.fromLTWH(sx, -14, 5, 28), Paint()..color = col.withValues(alpha: .9));
    }
    c.restore();
    c.drawOval(
        body,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    // stinger
    c.drawPath(
        Path()
          ..moveTo(-19, -3)
          ..lineTo(-30, 2)
          ..lineTo(-19, 6)
          ..close(),
        Paint()..color = const Color(0xFF546E7A));
    // head + eye
    c.drawCircle(const Offset(21, -2), 10, Paint()..color = metal);
    c.drawCircle(const Offset(21, -2), 10,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
    c.drawCircle(
        const Offset(24, -4),
        5,
        Paint()
          ..color = eye.withValues(alpha: .6)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
    c.drawCircle(const Offset(24, -4), 2.8, Paint()..color = eye);
    c.drawLine(const Offset(19, -11), const Offset(15, -19),
        Paint()
          ..color = Colors.white54
          ..strokeWidth = 1.5);
    // gun
    c.drawLine(const Offset(18, 9), const Offset(40, 9),
        Paint()
          ..color = Colors.black
          ..strokeWidth = 7
          ..strokeCap = StrokeCap.round);
    c.drawLine(const Offset(18, 9), const Offset(40, 9),
        Paint()
          ..color = const Color(0xFF78909C)
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round);
    if (f.atk == 4 && f.ph < .5) {
      c.drawCircle(
          const Offset(46, 9),
          8,
          Paint()
            ..color = Colors.amberAccent.withValues(alpha: .85)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
      c.drawCircle(const Offset(46, 9), 3.5, Paint()..color = Colors.white);
    }
    c.restore();

    _text(c, tag, Offset(f.x, cy - 44), 11, col, align: TextAlign.center);
    _miniBar(c, Offset(f.x, cy - 26), 40, f.hp / max(1.0, f.maxHp), foe ? Colors.redAccent : _allyGreen);
  }

  // ── 3D-style stickman ───────────────────────────────────────────────

  (Offset, Offset) _ik(Offset root, Offset target, double l1, double l2, double s) {
    var d = target - root;
    var dist = d.distance;
    final maxD = l1 + l2 - .5;
    if (dist > maxD) {
      d = d * (maxD / dist);
      dist = maxD;
    }
    if (dist < 1) dist = 1;
    final dir = d / dist;
    final a = (l1 * l1 - l2 * l2 + dist * dist) / (2 * dist);
    final h = sqrt(max(0.0, l1 * l1 - a * a));
    final joint = root + dir * a + Offset(dir.dy, -dir.dx) * (h * s);
    return (joint, root + d);
  }

  /// Thick limb with dark outline + highlight = tube / 3D look.
  void _tube(Canvas c, List<Offset> pts, Color col, double w, Color dark, Color light) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    c.drawPath(path, p..color = dark..strokeWidth = w + 4);
    c.drawPath(path, p..color = col..strokeWidth = w);
    c.drawPath(path.shift(const Offset(-1.2, -1.4)),
        p..color = light.withValues(alpha: .5)..strokeWidth = w * .35);
  }

  /// Sword swipe angle. combo 0 is a big overhead slash (from behind-high,
  /// over the top, down through the target), combo 1 is a rising upper-cut
  /// slash coming back the other way, so every strike alternates.
  double _swipeAng(double p, double hitP, int combo) {
    final start = combo == 0 ? -2.9 : 1.4;
    const mid = -0.2;
    final end = combo == 0 ? 1.0 : -2.6;
    const rest = -0.5;
    const fin = 0.78;
    if (p < hitP) return _lerp(start, mid, _ease(p / hitP));
    if (p < fin) return _lerp(mid, end, _ease((p - hitP) / (fin - hitP)));
    return _lerp(end, rest, ((p - fin) / (1 - fin)).clamp(0.0, 1.0).toDouble());
  }

  /// Body lean over an attack: wind up (lean back), strike (lean far
  /// forward), then recover.
  double _leanCurve(double p, double hitP, double back, double fwd) {
    final wp = hitP * .55;
    if (p < wp) return _lerp(3, back, _ease(p / wp));
    if (p < hitP) return _lerp(back, fwd, _ease((p - wp) / (hitP - wp)));
    return _lerp(
        fwd, 3, _ease(((p - hitP) / (1 - hitP)).clamp(0.0, 1.0).toDouble()));
  }

  /// Impact burst (flash + radiating lines) at the point where a blow lands.
  void _burst(Canvas c, Offset at, double u, Color col, double size) {
    if (u < 0 || u > 1) return;
    final a = (1 - u).clamp(0.0, 1.0).toDouble();
    c.drawCircle(
        at,
        size * (.5 + u),
        Paint()
          ..color = Colors.white.withValues(alpha: .55 * a)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
    final lp = Paint()
      ..color = col.withValues(alpha: a)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    for (var k = 0; k < 8; k++) {
      final ang = k * pi / 4 + .3;
      final r1 = size * (.4 + u * .9), r2 = size * (.9 + u * 1.6);
      c.drawLine(at + Offset(cos(ang) * r1, sin(ang) * r1),
          at + Offset(cos(ang) * r2, sin(ang) * r2), lp);
    }
  }

  void _fighter(Canvas c, _VF f, Color col, String tag, bool mine) {
    if (f.blink && (g._anim * 14).floor().isEven) return;
    final scale = f.scale;
    final base = f.flash > 0 ? Color.lerp(col, Colors.white, .85)! : col;
    final dark = Color.lerp(base, Colors.black, .6)!;
    final backCol = Color.lerp(base, Colors.black, .3)!;
    final light = Color.lerp(base, Colors.white, .6)!;
    final anim = g._anim;
    final ally = g.solo && f.team == 0 && !mine;
    final foe = !g.solo || f.team == 1;
    final band = mine
        ? const Color(0xFFD50000)
        : (ally ? const Color(0xFF00E676) : Colors.white);

    // floor shadow
    final sh = (1 - f.h / 140).clamp(.35, 1.0).toDouble();
    c.drawOval(
      Rect.fromCenter(
          center: Offset(f.x, _gy + 3),
          width: (f.alive ? 62.0 : 100.0) * scale * sh,
          height: 14 * sh),
      Paint()..color = Colors.black.withValues(alpha: .55),
    );

    c.save();
    c.translate(f.x, _gy - f.h);
    c.scale(scale);
    final fc = f.face.toDouble();
    Offset P(double x, double y) => Offset(x * fc, y);

    if (!f.alive) {
      // knocked out
      final hip = P(0, -9);
      final neck = P(-36, -9);
      final head = P(-52, -12);
      _tube(c, [P(0, -9), P(16, -16), P(34, -6)], backCol, 8, dark, light);
      _tube(c, [P(-30, -10), P(-22, -22), P(-10, -14)], backCol, 7, dark, light);
      _tube(c, [hip, neck], base, 11, dark, light);
      _tube(c, [P(0, -9), P(14, -4), P(32, -2)], base, 8, dark, light);
      c.drawCircle(head, 15, Paint()..color = dark);
      c.drawCircle(head, 13, Paint()..color = base);
      c.restore();
      return;
    }

    // neon glow behind the body (stronger for giants)
    c.drawCircle(
        const Offset(0, -55),
        f.giant ? 58 : 44,
        Paint()
          ..color = base.withValues(alpha: f.giant ? .24 : .14)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16));

    final air = f.h > 3;
    final walk = f.mv && !air && f.atk == 0;
    final ph = anim * 13;
    final atk = f.atk;
    final p = f.ph;
    final combo = f.combo;
    final hitP = atk == 0 ? .5 : _hitAt[atk] / _dur[atk];
    double e = 0; // 0 -> 1 at the hit, then back to 0
    double q = 0; // 0 -> 1 only while the strike is travelling
    if (atk != 0) {
      e = p < hitP ? p / hitP : max(0.0, 1 - (p - hitP) / (1 - hitP));
      q = (p / hitP).clamp(0.0, 1.0).toDouble();
    }
    final bob = walk ? sin(ph * 2).abs() * 3 : sin(anim * 3) * 1.2;
    final hipY = (air ? -42.0 : -44.0) + bob;

    var lean = 3.0;
    if (f.stun) {
      lean = -14;
    } else if (atk == 1) {
      lean = _leanCurve(p, hitP, -6, 14);
    } else if (atk == 2) {
      lean = air ? -10 - 10 * e : -6 - 12 * e;
    } else if (atk == 3) {
      lean = _leanCurve(p, hitP, combo == 0 ? -9.0 : -5.0, combo == 0 ? 17.0 : 13.0);
    } else if (atk == 4) {
      lean = 6;
    }

    // body weight shifts into punches / slashes
    final hipX = (atk == 1 || atk == 3) ? lean * .4 : 0.0;
    final hip = P(hipX, hipY);
    final neck = P(lean, hipY - 34);
    final shoulder = P(lean * .9, hipY - 30);
    final head = P(lean * 1.1 + 2, hipY - 49);

    // legs
    var footF = P(14, 0), footB = P(-12, 0);
    if (f.stun) {
      footF = P(6, 0);
      footB = P(-16, 0);
    } else if (air) {
      footF = P(14, -16);
      footB = P(-12, -8);
    } else if (walk) {
      footF = P(sin(ph) * 20, -max(0.0, cos(ph)) * 10);
      footB = P(-sin(ph) * 20, -max(0.0, -cos(ph)) * 10);
    }
    // wide lunge stance for punches and sword slashes
    if ((atk == 1 || atk == 3) && !air && !f.stun) {
      footF = P(_lerp(14, 28, e), 0);
      footB = P(_lerp(-12, -22, e), 0);
    }
    // kick: alternates front leg / back leg, flying kick when in the air.
    // The leg whips out much further than before.
    final kickLift = air ? -62.0 : -46.0;
    Offset kickFootAt(double ee) =>
        P(_lerp(14, air ? 92 : 84, ee), _lerp(air ? -12 : 0, kickLift, ee));
    if (atk == 2) {
      final kf = kickFootAt(e);
      if (f.kc == 0) {
        footF = kf;
        footB = P(-12, air ? -8 : 0);
      } else {
        footB = kf;
        footF = P(6, air ? -10 : 0);
      }
    }
    final (kF, fF) = _ik(hip, footF, 24, 24, fc);
    final (kB, fB) = _ik(hip, footB, 24, 24, fc);

    // arms
    var handF = shoulder + P(22, 8), handB = shoulder + P(12, 14);
    if (f.stun) {
      handF = shoulder + P(-6, 34);
      handB = shoulder + P(-12, 30);
    } else if (walk) {
      handF = shoulder + P(sin(ph + pi) * 12 + 8, 26);
      handB = shoulder + P(sin(ph) * 12, 26);
    } else if (air) {
      handF = shoulder + P(20, -4);
      handB = shoulder + P(-6, 20);
    }

    // Punch = big swinging arc. combo 0: overhand swing from behind-high,
    // combo 1: low-to-high hook coming back the other way.
    Offset fistAt(double ee) {
      final a = combo == 0
          ? _lerp(-2.4, .1, _ease(ee))
          : _lerp(1.6, -.2, _ease(ee));
      final r = _lerp(14, 54, ee);
      return shoulder + P(cos(a) * r, sin(a) * r + 4);
    }

    double ang = 0;
    if (atk == 1) {
      handF = fistAt(e);
      handB = shoulder + P(8, 10); // guard hand up
    } else if (atk == 2) {
      handF = shoulder + P(-8, 20);
      handB = shoulder + P(26, 0);
    } else if (atk == 3) {
      ang = _swipeAng(p, hitP, combo);
      handF = shoulder + P(16 + cos(ang) * 9, 4 + sin(ang) * 9);
      handB = shoulder + P(10, 14);
    } else if (atk == 4) {
      handF = shoulder + P(_lerp(32, 28, e), -3);
      handB = shoulder + P(18, 8);
    }
    final (eB, hB) = _ik(shoulder, handB, 20, 20, -fc);
    final (eF, hF) = _ik(shoulder, handF, 20, 20, -fc);

    // ground dust kicked up by a ground kick
    if (atk == 2 && !air && p > hitP * .3 && p < hitP + .4) {
      final u = ((p - hitP * .3) / .7).clamp(0.0, 1.0).toDouble();
      for (var k = 0; k < 3; k++) {
        c.drawCircle(
            P(-14 - k * 10 - u * 14, -3 - u * 8 * (k + 1)),
            3 + u * 4,
            Paint()..color = Colors.white.withValues(alpha: .25 * (1 - u)));
      }
    }

    // draw back -> front
    _tube(c, [shoulder, eB, hB], backCol, 7, dark, light);
    _tube(c, [hip, kB, fB], backCol, 8, dark, light);
    _tube(c, [hip, neck], base, 11, dark, light);
    _tube(c, [hip, kF, fF], base, 8, dark, light);

    // head: shaded sphere
    c.drawCircle(head, 15, Paint()..color = dark);
    c.drawCircle(
      head,
      13,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-.4, -.45),
          radius: 1.0,
          colors: [light, base, dark],
          stops: const [0, .6, 1],
        ).createShader(Rect.fromCircle(center: head, radius: 13)),
    );
    // headband + flowing tail + angry eye
    c.drawLine(head + P(-12, -5), head + P(12, -5),
        Paint()
          ..color = band
          ..strokeWidth = 4);
    c.drawLine(
        head + P(-12, -5),
        head + P(-27 - sin(anim * 14) * 3, -2 + sin(anim * 12) * 4),
        Paint()
          ..color = band
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round);
    c.drawLine(head + P(3, -2), head + P(10, 0),
        Paint()
          ..color = (f.giant && foe) ? Colors.redAccent : Colors.black87
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round);

    _tube(c, [shoulder, eF, hF], base, 7, dark, light);

    // punch: fading motion trail + impact burst on the fist
    if (atk == 1 && p < hitP + .3) {
      final fadeK =
          (1 - max(0.0, (p - hitP) / .3)).clamp(0.0, 1.0).toDouble();
      for (var k = 0; k < 7; k++) {
        final q1 = (q - k * .09).clamp(0.0, 1.0).toDouble();
        final q2 = (q - (k + 1) * .09).clamp(0.0, 1.0).toDouble();
        final k1 = 1 - k / 7;
        c.drawLine(
            fistAt(q1),
            fistAt(q2),
            Paint()
              ..color = Colors.white.withValues(alpha: .6 * k1 * fadeK)
              ..strokeWidth = 9 * k1 + 1
              ..strokeCap = StrokeCap.round);
      }
      _burst(c, hF, (p - hitP) / .2, Colors.redAccent, 14);
    }

    // kick: fading leg-whip trail (bigger + orange for the flying kick)
    if (atk == 2 && p < hitP + .3) {
      final fadeK =
          (1 - max(0.0, (p - hitP) / .3)).clamp(0.0, 1.0).toDouble();
      for (var k = 0; k < 7; k++) {
        final q1 = (q - k * .09).clamp(0.0, 1.0).toDouble();
        final q2 = (q - (k + 1) * .09).clamp(0.0, 1.0).toDouble();
        final k1 = 1 - k / 7;
        c.drawLine(
            kickFootAt(q1),
            kickFootAt(q2),
            Paint()
              ..color = (air ? Colors.orangeAccent : Colors.white)
                  .withValues(alpha: .6 * k1 * fadeK)
              ..strokeWidth = (air ? 11 : 8) * k1 + 1
              ..strokeCap = StrokeCap.round);
      }
      final tip = f.kc == 0 ? fF : fB;
      _burst(c, tip, (p - hitP) / .2,
          air ? Colors.orangeAccent : Colors.amberAccent, air ? 18 : 14);
    }

    // weapons
    if (atk == 3) {
      final dir = Offset(cos(ang) * fc, sin(ang));
      if (p > .02 && p < .92) {
        // crescent slash trail that fades behind the blade
        for (var k = 0; k < 10; k++) {
          final a1 = _swipeAng(
              (p - k * .028).clamp(0.0, 1.0).toDouble(), hitP, combo);
          final a2 = _swipeAng(
              (p - (k + 1) * .028).clamp(0.0, 1.0).toDouble(), hitP, combo);
          final fk = 1 - k / 10;
          final o1 = Offset(hF.dx + cos(a1) * fc * 76, hF.dy + sin(a1) * 76);
          final o2 = Offset(hF.dx + cos(a2) * fc * 76, hF.dy + sin(a2) * 76);
          final path = Path()
            ..moveTo(hF.dx + cos(a1) * fc * 26, hF.dy + sin(a1) * 26)
            ..lineTo(o1.dx, o1.dy)
            ..lineTo(o2.dx, o2.dy)
            ..lineTo(hF.dx + cos(a2) * fc * 26, hF.dy + sin(a2) * 26)
            ..close();
          c.drawPath(
              path, Paint()..color = Colors.lightBlueAccent.withValues(alpha: .38 * fk));
          c.drawLine(
              o1,
              o2,
              Paint()
                ..color = Colors.white.withValues(alpha: .85 * fk)
                ..strokeWidth = 3 * fk + 1
                ..strokeCap = StrokeCap.round);
        }
      }
      _sword(c, hF, dir);
      // spark flash where the blade lands
      _burst(c, hF + dir * 70, (p - hitP) / .18, Colors.lightBlueAccent, 16);
    } else if (atk == 4) {
      _gun(c, hF, Offset(fc, 0), p < .45, f.gun);
    }
    c.restore();

    final tagY = _gy - f.h - 148 * scale;
    _text(c, tag, Offset(f.x, tagY), 12, col, align: TextAlign.center);
    if (!mine) {
      _miniBar(c, Offset(f.x, tagY + 20), 46 * max(1.0, scale * .9),
          f.hp / max(1.0, f.maxHp), foe ? Colors.redAccent : _allyGreen);
    }
  }

  void _sword(Canvas c, Offset hand, Offset dir) {
    final start = hand + dir * 2;
    final tip = hand + dir * 68;
    c.drawLine(
        start,
        tip,
        Paint()
          ..color = Colors.lightBlueAccent.withValues(alpha: .45)
          ..strokeWidth = 13
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
    c.drawLine(start, tip,
        Paint()
          ..color = const Color(0xFF263238)
          ..strokeWidth = 7
          ..strokeCap = StrokeCap.round);
    c.drawLine(start, tip,
        Paint()
          ..color = const Color(0xFFECEFF1)
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round);
    final perp = Offset(-dir.dy, dir.dx);
    c.drawLine(hand + dir * 9 - perp * 8, hand + dir * 9 + perp * 8,
        Paint()
          ..color = Colors.amber
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round);
  }

  void _gun(Canvas c, Offset hand, Offset dir, bool flash, bool big) {
    final muzzle = hand + dir * (big ? 40 : 24);
    c.drawLine(hand, muzzle,
        Paint()
          ..color = Colors.black
          ..strokeWidth = big ? 16 : 10
          ..strokeCap = StrokeCap.round);
    c.drawLine(hand, muzzle,
        Paint()
          ..color = big ? const Color(0xFFFF6D00) : const Color(0xFF546E7A)
          ..strokeWidth = big ? 10 : 6
          ..strokeCap = StrokeCap.round);
    c.drawLine(hand + dir * 4, hand + dir * 4 + Offset(0, big ? 16 : 11),
        Paint()
          ..color = const Color(0xFF37474F)
          ..strokeWidth = big ? 7 : 5
          ..strokeCap = StrokeCap.round);
    if (flash) {
      c.drawCircle(
          muzzle + dir * 6,
          big ? 15 : 9,
          Paint()
            ..color = Colors.amberAccent.withValues(alpha: .8)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
      c.drawCircle(muzzle + dir * 6, big ? 6 : 4, Paint()..color = Colors.white);
    }
  }
}