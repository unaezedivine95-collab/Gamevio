import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ads/rewarded_ad.dart';
import '../net/lan.dart';
import '../widgets/mode_select.dart';
// Adjust the path/name to wherever GameWallet lives in your project.
import 'adventure_run_game.dart' show GameWallet;
import 'game_shop.dart';

const int _reviveCost = 100;
const int _maxRevives = 2;
const int _winCoins = 10; // + level number
const String _levelPrefKey = 'whot_level';

/// Whot. Play vs the computer (LEVELS, easy -> hard), or 2 players over
/// Wi-Fi / hotspot. Match the shape or number.
/// 1 = hold on (play again) · 2 = opponent picks 2 · 5 = opponent picks 3
/// 8 = suspension (play again) · 14 = general market (opponent picks 1)
/// 20 = WHOT (wild: choose a shape). First to empty their hand wins.
///
/// Solo levels: the computer gets smarter every level (fewer mistakes) and,
/// from level 6, starts with fewer cards. Every level has a new table.
/// Revive costs 100 coins. "Retry level" is free.
///
/// Shop (solo only, Naira or Dollars via Paystack):
///  - Super Card  (N7,500  / $5):   play ANY card as a wild. 5 uses
///  - Peek        (N1,500  / $1):   see the computer's cards for 8 s. 5 uses
///  - Shield      (N1,500  / $1):   blocks the computer's next pick-2/3 /
///                                  general market. 3 uses
///  - Swap Hands  (N15,000 / $10):  swap hands with the computer. 2 uses
///  - Head Start  (N7,500  / $5):   start every level with 1 card fewer, forever
///  - Coin Doubler(N7,500  / $5):   2x coins in all games, forever
class WhotGame extends StatelessWidget {
  const WhotGame({super.key});

  @override
  Widget build(BuildContext context) => ModeSelect(
        title: 'Whot',
        emoji: '🃏',
        maxPeers: 1,
        builder: (c, s) => _WhotPlay(session: s),
      );
}

const _sym = ['●', '▲', '✚', '■', '★', 'W'];
const _cols = [
  Color(0xFFE53935), Color(0xFF1E88E5), Color(0xFF43A047),
  Color(0xFFFB8C00), Color(0xFF8E24AA), Color(0xFF212121),
];

const List<ShopItem> _shopItems = [
  ShopItem(
    key: 'super_card',
    emoji: '🌟',
    name: 'Super Card',
    desc: 'Play ANY card from your hand as a wild - you pick the shape. 5 uses.',
    price: kTier2,
    color: Color(0xFFFFA000),
  ),
  ShopItem(
    key: 'whot_peek',
    emoji: '👁️',
    name: 'Peek',
    desc: "See the computer's cards for 8 seconds. 5 uses.",
    price: kTier1,
    color: Color(0xFF26A69A),
  ),
  ShopItem(
    key: 'whot_shield',
    emoji: '🛡️',
    name: 'Shield',
    desc: "Blocks the computer's next pick-2, pick-3 or general market. 3 uses.",
    price: kTier1,
    color: Color(0xFF1E88E5),
  ),
  ShopItem(
    key: 'whot_swap',
    emoji: '🔄',
    name: 'Swap Hands',
    desc: 'Swap your hand with the computer on your turn. 2 uses.',
    price: kTier3,
    color: Color(0xFF8E24AA),
  ),
  ShopItem(
    key: 'whot_head_start',
    emoji: '🏁',
    name: 'Head Start',
    desc: 'Start every level with one card fewer - forever.',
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
  _Theme('Green Felt', Color(0xFF1B5E20), Color(0xFF0B3D12)),
  _Theme('Royal Blue', Color(0xFF1A237E), Color(0xFF0D47A1)),
  _Theme('Sunset Lounge', Color(0xFFBF360C), Color(0xFF4A148C)),
  _Theme('Midnight', Color(0xFF0D1B3D), Color(0xFF000000)),
  _Theme('Candy Club', Color(0xFFAD1457), Color(0xFF4A148C)),
  _Theme('Ocean Deck', Color(0xFF006064), Color(0xFF01579B)),
  _Theme('Volcano', Color(0xFF3E2723), Color(0xFFB71C1C)),
  _Theme('Galaxy', Color(0xFF000000), Color(0xFF311B92)),
];

List<List<int>> _newDeck() {
  final d = <List<int>>[];
  void add(int s, List<int> ns) {
    for (final n in ns) {
      d.add([s, n]);
    }
  }

  add(0, [1, 2, 3, 4, 5, 7, 8, 10, 11, 12, 13, 14]);
  add(1, [1, 2, 3, 4, 5, 7, 8, 10, 11, 12, 13, 14]);
  add(2, [1, 2, 3, 5, 7, 10, 11, 13, 14]);
  add(3, [1, 2, 3, 5, 7, 10, 11, 13, 14]);
  add(4, [1, 2, 3, 4, 5, 7, 8]);
  for (var i = 0; i < 5; i++) {
    d.add([5, 20]);
  }
  return d..shuffle();
}

class _WhotPlay extends StatefulWidget {
  const _WhotPlay({required this.session});

  /// null = playing against the computer.
  final LanSession? session;

  @override
  State<_WhotPlay> createState() => _WhotPlayState();
}

class _WhotPlayState extends State<_WhotPlay> {
  final Random _rnd = Random();

  // host-only truth (also used for solo play)
  final List<List<List<int>>> _hands = [[], []];
  List<List<int>> _market = [];
  final List<List<int>> _discard = [];

  // what the UI draws
  List<List<int>> myHand = [];
  int oppCount = 0, mkt = 0, req = 0, topNum = 0, turn = 0, win = -1;
  List<int> top = [0, 0];
  String msg = '';

  // solo: levels + items
  int _level = 1;
  int _revivesUsed = 0;
  bool _adBusy = false;
  int _wonCoins = 0;
  bool _superArmed = false;
  bool _shield = false;
  int _peek = 0; // seconds of peek left

  // connection state (2 players)
  bool _gotState = false; // guest: received at least one state
  bool _guestReady = false; // host: guest said hello
  bool _peerGone = false;
  DateTime _lastRx = DateTime.now();
  int _tickN = 0;
  final Set<Object> _attached = {};

  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _ai;
  Timer? _beat;

  LanSession? get s => widget.session;
  bool get solo => s == null;
  bool get _isHost => solo || s!.isHost;
  int get me => _isHost ? 0 : 1;
  String _who(int p) =>
      solo ? (p == 0 ? 'You' : 'Computer') : (p == 0 ? 'Host' : 'Guest');

  // ── difficulty (solo) ──
  double get _mistake => max(0.0, 0.45 - 0.06 * (_level - 1));
  int get _aiCards => _level >= 11 ? 3 : (_level >= 6 ? 4 : 5);
  String get _aiLabel {
    if (_level <= 2) return 'Easy';
    if (_level <= 5) return 'Medium';
    if (_level <= 9) return 'Hard';
    return 'Expert';
  }

  int get _coinMult => GameStock.owns('coin_x2') ? 2 : 1;
  _Theme get _theme => _themes[((solo ? _level : 1) - 1) % _themes.length];

  @override
  void initState() {
    super.initState();
    if (_isHost) {
      _deal();
      if (!solo) _attachPeers();
      _sync();
    } else {
      _subs.add(s!.client!.stream.listen((m) {
        if (!mounted) return;
        _lastRx = DateTime.now();
        if (m['t'] == 'state') {
          setState(() {
            _gotState = true;
            _peerGone = false;
            myHand = (m['hand'] as List).map((e) => List<int>.from(e)).toList();
            oppCount = m['opp'];
            top = List<int>.from(m['top']);
            req = m['req'];
            topNum = m['topNum'];
            turn = m['turn'];
            mkt = m['mkt'];
            msg = m['msg'];
            win = m['win'];
          });
        } else if (m['t'] == '_closed') {
          setState(() => _peerGone = true);
        }
      }));
      s!.client!.send({'t': 'ready'});
    }
    _beat = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    if (solo) _loadSolo();
  }

  Future<void> _loadSolo() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _level = max(1, prefs.getInt(_levelPrefKey) ?? 1);
    } catch (_) {}
    await GameStock.load();
    if (!mounted) return;
    // Re-deal with the saved level + perks, unless a card was already played.
    if (_discard.length <= 1) _restart();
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
    _ai?.cancel();
    _beat?.cancel();
    for (final x in _subs) {
      x.cancel();
    }
    s?.close();
    super.dispose();
  }

  // ── connection helpers (2 players) ──

  /// Listens to every guest that has joined (also guests that join late).
  void _attachPeers() {
    for (final p in s!.host!.peers) {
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
          case 'play':
            _play(1, m['i'] as int, m['shape'] as int);
          case 'draw':
            _drawTurn(1);
          case '_closed':
            if (mounted) setState(() => _peerGone = true);
        }
      }));
    }
  }

  void _tick() {
    if (!mounted) return;
    _tickN++;
    if (solo) {
      if (_peek > 0) setState(() => _peek--);
      return;
    }
    if (_isHost) {
      _attachPeers();
      setState(() {}); // refresh status text
    } else {
      if (!_gotState) {
        s!.client!.send({'t': 'ready'}); // keep knocking until the host answers
      } else if (_tickN % 3 == 0) {
        s!.client!.send({'t': 'ping'});
      }
      setState(() {});
    }
  }

  String? get _status {
    if (solo) return null;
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
  void _deal() {
    _market = _newDeck();
    final mine = solo
        ? max(3, 5 - (GameStock.owns('whot_head_start') ? 1 : 0))
        : 5;
    final theirs = solo ? _aiCards : 5;
    for (var k = 0; k < 5; k++) {
      if (k < mine) _hands[0].add(_market.removeLast());
      if (k < theirs) _hands[1].add(_market.removeLast());
    }
    const special = {1, 2, 5, 8, 14, 20};
    final idx = _market.indexWhere((c) => !special.contains(c[1]));
    _discard.add(_market.removeAt(idx));
    req = _discard.last[0];
    topNum = _discard.last[1];
    turn = 0;
    msg = solo ? 'Level $_level - You start' : 'Host starts';
  }

  void _drawN(int p, int n) {
    for (var k = 0; k < n; k++) {
      if (_market.isEmpty) {
        final t = _discard.removeLast();
        _market = List.of(_discard)..shuffle();
        _discard
          ..clear()
          ..add(t);
      }
      if (_market.isEmpty) return;
      _hands[p].add(_market.removeLast());
    }
  }

  bool _can(List<int> c) => c[0] == 5 || c[0] == req || c[1] == topNum;

  /// Solo only: the Shield blocks the computer's next attack card.
  bool _shieldBlocks(int p, int number) {
    if (!solo || p != 1 || !_shield) return false;
    if (number != 2 && number != 5 && number != 14) return false;
    _shield = false;
    return true;
  }

  void _play(int p, int i, int shape, {bool force = false}) {
    if (win >= 0 || turn != p || i < 0 || i >= _hands[p].length) return;
    final card = _hands[p][i];
    if (!force && !_can(card)) return;
    _hands[p].removeAt(i);
    _discard.add(card);
    topNum = card[1];
    req = (card[0] == 5 || force) ? shape : card[0];
    final o = 1 - p;
    final who = _who(p);
    final blocked = _shieldBlocks(p, card[1]);
    var again = false;
    var note = '$who played';
    switch (card[1]) {
      case 1:
        again = true;
        note = '$who: Hold on! plays again';
      case 8:
        again = true;
        note = '$who: Suspension! plays again';
      case 2:
        if (!blocked) _drawN(o, 2);
        again = true;
        note = '$who: Pick two!';
      case 5:
        if (!blocked) _drawN(o, 3);
        again = true;
        note = '$who: Pick three!';
      case 14:
        if (!blocked) _drawN(o, 1);
        again = true;
        note = '$who: General market!';
      case 20:
        note = '$who: WHOT! needs ${_sym[req]}';
      default:
        if (force) note = '$who: Super card! needs ${_sym[req]}';
    }
    if (blocked) note = '$who attacked - your Shield blocked it! 🛡️';
    if (_hands[p].isEmpty) {
      win = p;
      if (solo && p == 0) {
        _wonCoins = (_winCoins + _level) * _coinMult;
        GameWallet.coins.value += _wonCoins;
        _saveLevel(_level + 1);
        msg = 'Level $_level complete! 🎉';
      } else {
        msg = '$who wins! 🎉';
      }
    } else {
      if (!again) turn = o;
      msg = note;
    }
    _sync();
  }

  void _drawTurn(int p) {
    if (win >= 0 || turn != p) return;
    _drawN(p, 1);
    turn = 1 - p;
    msg = '${_who(p)} drew a card';
    _sync();
  }

  void _broadcast() {
    s?.host?.broadcast({
      't': 'state', 'hand': _hands[1], 'opp': _hands[0].length,
      'top': _discard.last, 'req': req, 'topNum': topNum, 'turn': turn,
      'mkt': _market.length, 'msg': msg, 'win': win,
    });
  }

  void _sync() {
    myHand = _hands[0];
    oppCount = _hands[1].length;
    top = _discard.last;
    mkt = _market.length;
    if (mounted) setState(() {});
    _broadcast();
    _maybeAi();
  }

  // ── computer player ──
  void _maybeAi() {
    _ai?.cancel();
    if (!solo || win >= 0 || turn != 1) return;
    _ai = Timer(const Duration(milliseconds: 900), () {
      if (!mounted || win >= 0 || turn != 1) return;
      _aiTurn();
    });
  }

  void _aiTurn() {
    final h = _hands[1];
    final ok = [
      for (var i = 0; i < h.length; i++)
        if (_can(h[i])) i
    ];
    if (ok.isEmpty) {
      _drawTurn(1);
      return;
    }
    final playerLow = _hands[0].length <= 2;
    int score(int i) {
      final n = h[i][1];
      final attack = n == 2 || n == 5 || n == 14;
      if (h[i][0] == 5) return 0; // save WHOT for later
      if (attack) return playerLow ? 6 : 3;
      if (n == 1 || n == 8) return 2;
      return 1;
    }

    int i;
    if (_rnd.nextDouble() < _mistake) {
      i = ok[_rnd.nextInt(ok.length)]; // easy levels: sloppy play
    } else {
      ok.sort((a, b) => score(b).compareTo(score(a)));
      i = ok.first;
    }
    var shape = h[i][0];
    if (shape == 5) {
      final cnt = List.filled(5, 0);
      for (final c in h) {
        if (c[0] < 5) cnt[c[0]]++;
      }
      shape = cnt.indexOf(cnt.reduce(max));
    }
    _play(1, i, shape);
  }

  // ── restart / revive / next level (solo only) ──
  void _restart() {
    _ai?.cancel();
    _hands[0].clear();
    _hands[1].clear();
    _discard.clear();
    win = -1;
    _revivesUsed = 0;
    _superArmed = false;
    _shield = false;
    _peek = 0;
    _deal();
    _sync();
  }

  void _nextLevel() {
    _level++;
    _restart();
  }

  void _revive() {
    // Computer picks 3 and the player gets the turn back.
    win = -1;
    _drawN(1, 3);
    turn = 0;
    msg = 'Revived! Computer picks three';
    _revivesUsed++;
    _sync();
  }

  void _reviveWithCoins() {
    if (GameWallet.coins.value < _reviveCost || _revivesUsed >= _maxRevives) {
      return;
    }
    GameWallet.coins.value -= _reviveCost;
    _revive();
  }

  Future<void> _playAgain() async {
    if (_adBusy) return;
    _adBusy = true;
    final ok = win == 0 || await adOrNoAd(context);
    _adBusy = false;
    if (ok && mounted) _restart();
  }

  Future<void> _reviveWithAd() async {
    if (_adBusy || _revivesUsed >= _maxRevives) return;
    _adBusy = true;
    final ok = await watchAds(context, 1);
    _adBusy = false;
    if (ok && mounted) _revive();
  }


  // ── items ──
  void _toggleSuper() {
    if (!solo || turn != 0 || win >= 0 || !GameStock.owns('super_card')) return;
    setState(() => _superArmed = !_superArmed);
  }

  void _usePeek() {
    if (!solo || win >= 0 || _peek > 0 || !GameStock.owns('whot_peek')) return;
    GameStock.spend('whot_peek');
    setState(() => _peek = 8);
  }

  void _useShield() {
    if (!solo || win >= 0 || _shield || !GameStock.owns('whot_shield')) return;
    GameStock.spend('whot_shield');
    setState(() => _shield = true);
  }

  void _useSwap() {
    if (!solo || turn != 0 || win >= 0 || !GameStock.owns('whot_swap')) return;
    GameStock.spend('whot_swap');
    final mine = List<List<int>>.of(_hands[0]);
    _hands[0]
      ..clear()
      ..addAll(_hands[1]);
    _hands[1]
      ..clear()
      ..addAll(mine);
    _superArmed = false;
    msg = 'You swapped hands with the Computer! 🔄';
    _sync();
  }

  Future<void> _openShop() async {
    await showItemShop(context, title: 'WHOT SHOP', items: _shopItems, withAds: true);
    if (mounted) setState(() {});
  }

  // ── UI actions ──
  Future<int?> _askShape() => showDialog<int>(
        context: context,
        builder: (c) => SimpleDialog(
          title: const Text('Choose a shape'),
          children: [
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                for (var k = 0; k < 5; k++)
                  IconButton(
                    onPressed: () => Navigator.pop(c, k),
                    icon: Text(_sym[k],
                        style: TextStyle(fontSize: 34, color: _cols[k])),
                  ),
              ],
            ),
          ],
        ),
      );

  Future<void> _tapCard(int i) async {
    if (turn != me || win >= 0) return;
    final card = myHand[i];
    final forced = solo && _superArmed;
    if (!forced && !_can(card)) return;
    var shape = card[0];
    if (card[0] == 5 || forced) {
      final r = await _askShape();
      if (r == null) return;
      shape = r;
    }
    if (_isHost) {
      if (forced) {
        GameStock.spend('super_card');
        _superArmed = false;
        _play(0, i, shape, force: true);
      } else {
        _play(0, i, shape);
      }
    } else {
      s!.client!.send({'t': 'play', 'i': i, 'shape': shape});
    }
  }

  void _tapMarket() {
    if (turn != me || win >= 0) return;
    if (_isHost) {
      _drawTurn(0);
    } else {
      s!.client!.send({'t': 'draw'});
    }
  }

  Widget _card(List<int> c, {bool glow = false, double w = 64, double h = 92}) {
    final col = _cols[c[0]];
    return Container(
      width: w,
      height: h,
      margin: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glow ? Colors.orange : col, width: glow ? 3 : 2),
        boxShadow: glow
            ? [BoxShadow(color: Colors.orange.withValues(alpha: .6), blurRadius: 8)]
            : null,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(_sym[c[0]], style: TextStyle(fontSize: 22, color: col)),
          Text('${c[1]}',
              style: TextStyle(
                  fontSize: 24, fontWeight: FontWeight.w900, color: col)),
        ],
      ),
    );
  }

  /// Small face-up card (used by Peek).
  Widget _mini(List<int> c) {
    final col = _cols[c[0]];
    return Container(
      width: 36,
      height: 48,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: col, width: 1.5),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(_sym[c[0]], style: TextStyle(fontSize: 13, color: col)),
          Text('${c[1]}',
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w900, color: col)),
        ],
      ),
    );
  }

  Widget _back({double w = 64, double h = 92}) => Container(
        width: w,
        height: h,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        decoration: BoxDecoration(
          color: const Color(0xFF8E0000),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white, width: 2),
        ),
        child: const Center(
            child: Text('W',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w900))),
      );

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
          width: 52,
          height: 52,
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
              Text(emoji, style: const TextStyle(fontSize: 19)),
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

  Widget _toolsRow() {
    final myTurn = turn == 0 && win < 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _toolBtn('🌟', 'x${GameStock.count('super_card')}',
              const Color(0xFFFFA000),
              enabled: myTurn && GameStock.owns('super_card'),
              on: _superArmed,
              onTap: _toggleSuper),
          _toolBtn('👁️',
              _peek > 0 ? '${_peek}s' : 'x${GameStock.count('whot_peek')}',
              const Color(0xFF26A69A),
              enabled: win < 0 && _peek == 0 && GameStock.owns('whot_peek'),
              on: _peek > 0,
              onTap: _usePeek),
          _toolBtn('🛡️',
              _shield ? 'ON' : 'x${GameStock.count('whot_shield')}',
              const Color(0xFF1E88E5),
              enabled: win < 0 && !_shield && GameStock.owns('whot_shield'),
              on: _shield,
              onTap: _useShield),
          _toolBtn('🔄', 'x${GameStock.count('whot_swap')}',
              const Color(0xFF8E24AA),
              enabled: myTurn && GameStock.owns('whot_swap'),
              on: false,
              onTap: _useSwap),
        ],
      ),
    );
  }

  Widget _overPanel() {
    final won = win == 0;
    final lost = win == 1;
    final canRevive = lost && _revivesUsed < _maxRevives;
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
                  Text(won ? 'Level $_level complete! 🎉' : 'You lost',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 26,
                          fontWeight: FontWeight.w800)),
                  if (won)
                    Text('+$_wonCoins coins',
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 14)),
                  const SizedBox(height: 10),
                  // Shop + Play again always at the top when the player fails.
                  if (lost) _btn('Shop', _openShop),
                  if (won) _btn('Next level  (${_level + 1})', _nextLevel),
                  _btn(won ? 'Replay level' : 'Watch ad to retry level', _playAgain),
                  if (canRevive) _btn('Watch ad to revive', _reviveWithAd),
                  if (canRevive)
                    ValueListenableBuilder<int>(
                      valueListenable: GameWallet.coins,
                      builder: (_, v, _) => _btn('Revive  ($_reviveCost coins)',
                          v >= _reviveCost ? _reviveWithCoins : null),
                    ),
                  if (won) _btn('Shop', _openShop),
                ],
              ),
            ),
          ),
        ),
      ),
    );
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
              onPressed: () => s!.client!.send({'t': 'ready'}),
              child: const Text('Reconnect',
                  style: TextStyle(color: Colors.white)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final myTurn = turn == me && win < 0;
    final oppName = solo ? 'Computer' : 'Opponent';
    final theme = _theme;
    final status = _status;
    final hint = (solo && _superArmed)
        ? 'Super Card ON - tap ANY card to play it as a wild'
        : msg;
    return Scaffold(
      backgroundColor: theme.bottom,
      appBar: AppBar(
        title: Text(solo ? 'Whot - Level $_level' : 'Whot'),
        backgroundColor: theme.top,
        foregroundColor: Colors.white,
        actions: [
          if (solo)
            IconButton(
              tooltip: 'Shop',
              onPressed: _openShop,
              icon: const Icon(Icons.shopping_bag_rounded),
            ),
          ValueListenableBuilder<int>(
            valueListenable: GameWallet.coins,
            builder: (_, v, _) => Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Center(child: Text('🪙 $v')),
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
                  if (status != null) _statusBar(status),
                  const SizedBox(height: 8),
                  Text(
                      solo
                          ? '$oppName ($_aiLabel): $oppCount cards  •  ${theme.name}'
                          : '$oppName: $oppCount cards',
                      style: const TextStyle(color: Colors.white)),
                  SizedBox(
                    height: 54,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.all(6),
                      children: [
                        if (solo && _peek > 0)
                          for (final c in _hands[1]) _mini(c)
                        else
                          for (var i = 0; i < oppCount; i++) _back(w: 34, h: 46),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            GestureDetector(
                              onTap: _tapMarket,
                              child: Column(children: [
                                _back(),
                                Text('Market ($mkt)',
                                    style: const TextStyle(
                                        fontSize: 12, color: Colors.white70)),
                              ]),
                            ),
                            const SizedBox(width: 30),
                            Column(children: [
                              _card(top),
                              Container(
                                margin: const EdgeInsets.only(top: 2),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 1),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                    'Needs: ${_sym[req]}${top[0] == 5 ? '' : ' / $topNum'}',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: req == 5
                                            ? Colors.black
                                            : _cols[req])),
                              ),
                            ]),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(hint,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 16, color: Colors.white)),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          win >= 0
                              ? (win == me ? 'You win! 🎉' : 'You lost')
                              : (myTurn ? 'YOUR TURN' : "$oppName's turn"),
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: myTurn ? Colors.greenAccent : Colors.grey),
                        ),
                      ],
                    ),
                  ),
                  if (solo) _toolsRow(),
                  SizedBox(
                    height: 112,
                    child: ListView.builder(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: myHand.length,
                      itemBuilder: (_, i) => GestureDetector(
                        onTap: () => _tapCard(i),
                        child: Center(
                            child: _card(myHand[i],
                                glow: myTurn &&
                                    (_can(myHand[i]) || (solo && _superArmed)))),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
              ),
            ),
            // Game-over panel (vs computer only).
            if (solo && win >= 0) _overPanel(),
          ],
        ),
      ),
    );
  }
}