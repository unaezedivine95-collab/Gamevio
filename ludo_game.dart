import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ads/smartlink_ad.dart';
import '../ads/support_ads.dart';
import '../net/lan.dart';
import '../widgets/mode_select.dart';
import 'adventure_run_game.dart' show GameWallet;
import 'shop_kit.dart';

/// Ludo. Play vs the computer, or 2 players over Wi-Fi / hotspot
/// (host = Red, guest = Yellow). Roll a 6 to leave base. Exact roll needed to
/// reach home. 6, a capture or reaching home gives another turn. Safe cells
/// can't be captured on.
///
/// Solo mode has LEVELS (the computer gets smarter, background changes) and a
/// SHOP (Paystack, ₦ or $): Double Six (6:6), Twin Dice (two dice per turn),
/// Head Start, Seed Shield, Revive and board backgrounds. Paid power-ups work
/// in solo only, so 2-player matches stay fair.
class LudoGame extends StatelessWidget {
  const LudoGame({super.key});

  @override
  Widget build(BuildContext context) => ModeSelect(
        title: 'Ludo',
        emoji: '🎲',
        maxPeers: 1,
        builder: (c, s) => _LudoPlay(session: s),
      );
}

// ── revive settings ──
const int _reviveCost = 100;
const int _maxRevives = 2;
const int _sendBack = 3; // how many of the computer's finished seeds go back to base on revive
const String _helpSeenKey = 'ludo_help_seen';

// ── paid items ──
const List<PayItem> _items = [
  PayItem('double6', 'Double Six  (6 : 6)', '🎲', 1500,
      'Roll two sixes at once: 6 and 6 in a single turn',
      max: 99, section: 'POWER-UPS'),
  PayItem('dice2', 'Twin Dice', '🎰', 7500,
      'Roll TWO dice every turn and use each one on any seed',
      section: 'POWER-UPS'),
  PayItem('start', 'Head Start', '🚀', 1500,
      'One more seed starts out of base every level (up to 3)',
      max: 3, section: 'POWER-UPS'),
  PayItem('shield', 'Seed Shield', '🛡️', 7500,
      'Blocks one capture by the computer in every level (up to 3)',
      max: 3, section: 'POWER-UPS'),
  PayItem('revive', 'Revive', '💖', 1500,
      'Come back from defeat (stackable)',
      max: 99, section: 'REVIVE'),
  PayItem('bg_ocean', 'Ocean board', '🌊', 1500, 'Deep blue ocean background',
      section: 'BACKGROUNDS'),
  PayItem('bg_sunset', 'Sunset board', '🌅', 1500, 'Warm sunset background',
      section: 'BACKGROUNDS'),
  PayItem('bg_galaxy', 'Galaxy board', '🌌', 7500, 'Dark galaxy background',
      section: 'BACKGROUNDS'),
];

PayItem get _revivePay => _items.firstWhere((e) => e.id == 'revive');

const List<List<int>> _path = [
  [1, 6], [2, 6], [3, 6], [4, 6], [5, 6], [6, 5], [6, 4], [6, 3], [6, 2],
  [6, 1], [6, 0], [7, 0], [8, 0], [8, 1], [8, 2], [8, 3], [8, 4], [8, 5],
  [9, 6], [10, 6], [11, 6], [12, 6], [13, 6], [14, 6], [14, 7], [14, 8],
  [13, 8], [12, 8], [11, 8], [10, 8], [9, 8], [8, 9], [8, 10], [8, 11],
  [8, 12], [8, 13], [8, 14], [7, 14], [6, 14], [6, 13], [6, 12], [6, 11],
  [6, 10], [6, 9], [5, 8], [4, 8], [3, 8], [2, 8], [1, 8], [0, 8], [0, 7],
  [0, 6],
];
const List<int> _start = [0, 26];
const Set<int> _safe = {0, 8, 13, 21, 26, 34, 39, 47};
const List<Color> _pc = [Color(0xFFE53935), Color(0xFFFDD835)];

Offset _tokenPos(int p, int pos, int i) {
  if (pos == -1) {
    const bx = [
      [1.5, 1.5], [3.5, 1.5], [1.5, 3.5], [3.5, 3.5],
    ];
    const by = [
      [10.5, 10.5], [12.5, 10.5], [10.5, 12.5], [12.5, 12.5],
    ];
    final s = p == 0 ? bx[i] : by[i];
    return Offset(s[0] + .5, s[1] + .5);
  }
  if (pos <= 50) {
    final c = _path[(_start[p] + pos) % 52];
    return Offset(c[0] + .5, c[1] + .5);
  }
  if (pos <= 55) {
    final k = pos - 50;
    return Offset(p == 0 ? k + .5 : 14 - k + .5, 7.5);
  }
  return Offset(p == 0 ? 6.7 : 8.3, 7.5 + (i - 1.5) * .18);
}

class _LudoPlay extends StatefulWidget {
  const _LudoPlay({required this.session});

  /// null = playing against the computer.
  final LanSession? session;

  @override
  State<_LudoPlay> createState() => _LudoPlayState();
}

class _LudoPlayState extends State<_LudoPlay> {
  List<List<int>> tok = [
    [-1, -1, -1, -1],
    [-1, -1, -1, -1],
  ];
  int turn = 0, dice = 0, shown = 0, win = -1;
  List<int> rest = []; // solo: dice still waiting behind the active one
  List<int> shownDice = []; // solo: what was rolled (for display)
  bool _extra = false, _capNote = false, _shieldMsg = false, _paidOut = false;
  int _shieldLeft = 0, _cleared = 1;
  String msg = 'Red starts';
  final _rnd = Random();
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _ai;

  // shop / levels (solo only)
  final ShopStore _store = ShopStore('ludo_shop');
  bool _shop = false, _busy = false;
  String? _status;
  int _revivesUsed = 0;

  LanSession? get s => widget.session;
  bool get solo => s == null;
  bool get _isHost => solo || s!.isHost;
  int get me => _isHost ? 0 : 1;
  int get level => _store.level;
  String _n(int p) => p == 0 ? 'Red' : (solo ? 'Computer' : 'Yellow');
  int _reward() => 10 + level * 2;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowHelp());
    if (solo) {
      msg = 'You are Red - roll the dice';
      _store.load().then((_) {
        if (!mounted) return;
        setState(_newGame);
      });
    } else if (s!.isHost) {
      for (final p in s!.host!.peers) {
        _subs.add(p.stream.listen((m) {
          switch (m['t']) {
            case 'ready':
              _sync();
            case 'roll':
              _hostRoll(1);
            case 'move':
              _hostMove(1, m['i'] as int);
            case '_closed':
              if (mounted) setState(() => msg = 'Opponent left the game');
          }
        }));
      }
    } else {
      _subs.add(s!.client!.stream.listen((m) {
        if (m['t'] == 'state' && mounted) {
          setState(() {
            tok = (m['tok'] as List).map((e) => List<int>.from(e)).toList();
            turn = m['turn'];
            dice = m['dice'];
            shown = m['shown'];
            win = m['win'];
            msg = m['msg'];
          });
        } else if (m['t'] == '_closed' && mounted) {
          setState(() => msg = 'Host left the game');
        }
      }));
      s!.client!.send({'t': 'ready'});
    }
  }

  @override
  void dispose() {
    _ai?.cancel();
    for (final x in _subs) {
      x.cancel();
    }
    s?.close();
    super.dispose();
  }

  // ── how-to-play popup ──

  Future<void> _maybeShowHelp() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    if (prefs.getBool(_helpSeenKey) == true) return;
    await prefs.setBool(_helpSeenKey, true);
    if (!mounted) return;
    _showHelp();
  }

  Widget _helpRow(String emoji, String title, String body) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 24)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 14)),
                  Text(body,
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 13)),
                ],
              ),
            ),
          ],
        ),
      );

  void _showHelp() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF14141F),
        title: const Text('🎲 How to play Ludo',
            style: TextStyle(color: Colors.white)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _helpRow('🎯', 'Goal',
                  'Move all 4 of your seeds once around the board and into the centre. The first player to get all 4 home wins.'),
              _helpRow(
                  '🎨',
                  'Your colour',
                  solo
                      ? 'You are Red (top-left). The computer is Yellow.'
                      : 'Host is Red (top-left), guest is Yellow (bottom-right). You are ${_n(me)}.'),
              _helpRow('🎲', '1. Roll the dice', 'On your turn tap "Roll dice".'),
              _helpRow('6️⃣', '2. Leave base',
                  'Roll a 6 to bring a seed out of your base onto your coloured start square.'),
              _helpRow('👆', '3. Move a seed',
                  'Seeds that can move glow orange. Tap one to move it. If only one seed can move, it moves by itself.'),
              _helpRow('🏁', '4. Reach home',
                  'You need the exact number to land in the centre.'),
              _helpRow('💥', '5. Capture',
                  'Land on an opponent\'s seed to send it back to base.'),
              _helpRow('🛡️', '6. Safe squares',
                  'Coloured start squares and squares with a dark dot are safe.'),
              _helpRow('🔁', '7. Extra turn',
                  'A 6, a capture or getting a seed home gives you another roll.'),
              if (solo)
                _helpRow(
                    '🏆',
                    'Levels & shop',
                    'Beat the computer to unlock the next level (it gets smarter and the board changes). Tap the 🛒 icon for Double Six, Twin Dice, Head Start, Seed Shield, Revive and backgrounds. If the computer wins you can revive with $_reviveCost coins (up to $_maxRevives times).'),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Got it!'),
          ),
        ],
      ),
    );
  }

  // ── new game / revive / restart (solo) ──

  /// Sets up the board for the current level.
  void _newGame() {
    _ai?.cancel();
    tok = [
      [-1, -1, -1, -1],
      [-1, -1, -1, -1],
    ];
    final k = min(3, _store.n('start')); // Head Start seeds
    for (var i = 0; i < k; i++) {
      tok[0][i] = 0;
    }
    final a = level >= 12 ? 2 : (level >= 6 ? 1 : 0); // computer head start
    for (var i = 0; i < a; i++) {
      tok[1][i] = 0;
    }
    turn = 0;
    dice = 0;
    shown = 0;
    win = -1;
    rest = [];
    shownDice = [];
    _extra = false;
    _capNote = false;
    _shieldMsg = false;
    _paidOut = false;
    _shieldLeft = _store.n('shield');
    _revivesUsed = 0;
    _status = null;
    msg = 'Level $level - you are Red, roll the dice';
  }

  /// Computer wins -> send some of its finished seeds back to base and give
  /// the turn to the player.
  void _revive({bool count = true}) {
    for (var i = 0; i < _sendBack; i++) {
      tok[1][i] = -1;
    }
    win = -1;
    dice = 0;
    rest = [];
    shown = 0;
    turn = 0;
    msg = 'Revived! Your turn - roll the dice';
    if (count) _revivesUsed++;
    _status = null;
  }

  void _reviveWithCoins() {
    if (GameWallet.coins.value < _reviveCost || _revivesUsed >= _maxRevives) {
      return;
    }
    GameWallet.coins.value -= _reviveCost;
    setState(_revive);
  }

  void _reviveWithToken() {
    final have = _store.n('revive');
    if (have <= 0) return;
    _store.inv['revive'] = have - 1;
    _store.save();
    setState(() => _revive(count: false));
    _sync();
  }

  Future<void> _buyRevive(bool usd) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = 'Opening secure checkout...';
    });
    final r = await payForItem(context, _store, _revivePay, usd: usd);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = r.$2;
    });
  }

  /// Play again = retry the level you lost (not level 1).
  void _playAgain() => setState(_newGame);

  void _restartFromOne() {
    _store.level = 1;
    _store.save();
    setState(_newGame);
  }

  /// A just-bought item takes effect in the running game right away.
  void _onBought(PayItem it) {
    if (!solo) return;
    if (it.id == 'start' && win < 0) {
      final want = min(3, _store.n('start'));
      var out = tok[0].where((e) => e != -1).length;
      for (var i = 0; i < 4 && out < want; i++) {
        if (tok[0][i] == -1) {
          tok[0][i] = 0;
          out++;
        }
      }
    } else if (it.id == 'shield') {
      _shieldLeft++;
    }
    if (mounted) setState(() {});
  }

  Widget _btn(String label, VoidCallback? onTap) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: SizedBox(
          width: double.infinity,
          child: ElevatedButton(onPressed: onTap, child: Text(label)),
        ),
      );

  Widget _endPanel() {
    final lost = win == 1;
    final canRevive = lost && _revivesUsed < _maxRevives;
    final tokens = _store.n('revive');
    final rv = _revivePay;
    return Positioned.fill(
      child: Container(
        color: Colors.black87,
        child: Center(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: 300,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(lost ? 'Computer wins' : 'Level $_cleared cleared! 🎉',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: lost ? Colors.redAccent : Colors.greenAccent,
                            fontSize: 26,
                            fontWeight: FontWeight.w900)),
                    const SizedBox(height: 6),
                    if (lost)
                      Text(
                        'Level $level  -  revive to send some of the computer\'s seeds back to base and fight on!',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 13),
                      )
                    else
                      Text('+${10 + _cleared * 2} coins',
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 14)),
                    const SizedBox(height: 10),
                    // Shop + Play again always at the top when the player fails.
                    if (lost) shopNudge(() => setState(() => _shop = true)),
                    if (lost)
                      _btn('Play again  (Level $level)',
                          () => supportThen(context, _playAgain)),
                    if (!lost) _btn('Next level  ($level)', _playAgain),
                    if (lost && tokens > 0)
                      _btn('💖 Revive  ($tokens owned)', _reviveWithToken),
                    if (canRevive)
                      ValueListenableBuilder<int>(
                        valueListenable: GameWallet.coins,
                        builder: (_, v, _) => _btn(
                            'Revive with coins  ($_reviveCost)',
                            v >= _reviveCost ? _reviveWithCoins : null),
                      ),
                    if (lost)
                      Row(children: [
                        Expanded(
                          child: _btn('Revive  ${nairaText(rv.naira)}',
                              _busy ? null : () => _buyRevive(false)),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: _btn('Revive  ${dollarText(rv.usd)}',
                              _busy ? null : () => _buyRevive(true)),
                        ),
                      ]),
                    if (!lost)
                      _btn('Shop', () => setState(() => _shop = true)),
                    if (level > 1)
                      TextButton(
                        onPressed: _restartFromOne,
                        child: const Text('Restart from Level 1',
                            style:
                                TextStyle(color: Colors.white54, fontSize: 11)),
                      ),
                    const SupportUsButton(),
                    if (_status != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(_status!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 11)),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── game logic ──

  List<int> _movable(int p, int d) {
    final r = <int>[];
    for (var i = 0; i < 4; i++) {
      final pos = tok[p][i];
      if (pos == -1) {
        if (d == 6) r.add(i);
      } else if (pos + d <= 56) {
        r.add(i);
      }
    }
    return r;
  }

  void _sync() {
    if (mounted) setState(() {});
    s?.host?.broadcast({
      't': 'state', 'tok': tok, 'turn': turn, 'dice': dice,
      'shown': shown, 'msg': msg, 'win': win,
    });
    _maybeAi();
  }

  // ── computer player ──
  void _maybeAi() {
    _ai?.cancel();
    if (!solo || win >= 0 || turn != 1 || _shop) return;
    _ai = Timer(const Duration(milliseconds: 800), () {
      if (!mounted || win >= 0 || turn != 1) return;
      if (_shop) return;
      if (dice == 0) {
        _hostRoll(1);
      } else {
        _aiPick();
      }
    });
  }

  void _aiPick() {
    final m = _movable(1, dice);
    if (m.isEmpty) return;
    // higher level = smarter computer
    final smart = min(1.0, .35 + .08 * level);
    if (_rnd.nextDouble() > smart) {
      _hostMove(1, m[_rnd.nextInt(m.length)]);
      return;
    }
    var best = m.first;
    var bestScore = -1e9;
    for (final i in m) {
      final pos = tok[1][i];
      final np = pos == -1 ? 0 : pos + dice;
      var sc = 0.0;
      if (np == 56) sc += 100;
      if (np <= 50) {
        final abs = (_start[1] + np) % 52;
        if (_safe.contains(abs)) {
          sc += 15;
        } else {
          for (var k = 0; k < 4; k++) {
            final op = tok[0][k];
            if (op >= 0 && op <= 50 && (_start[0] + op) % 52 == abs) sc += 80;
          }
        }
      }
      if (pos == -1) sc += 40;
      sc += np * .5 + _rnd.nextDouble();
      if (sc > bestScore) {
        bestScore = sc;
        best = i;
      }
    }
    _hostMove(1, best);
  }

  // ── rules (run on host / solo device) ──
  void _hostRoll(int p, {bool double6 = false}) {
    if (win >= 0 || turn != p || dice != 0 || rest.isNotEmpty) return;
    _extra = false;
    _capNote = false;
    msg = '';
    final twin = solo && p == 0 && (double6 || _store.n('dice2') > 0);
    final List<int> r;
    if (double6) {
      r = [6, 6];
    } else if (twin) {
      r = [_rnd.nextInt(6) + 1, _rnd.nextInt(6) + 1];
    } else {
      r = [_rnd.nextInt(6) + 1];
    }
    shownDice = r;
    shown = r.first;
    dice = r.first;
    rest = r.sublist(1);
    _advance(p);
  }

  /// Skips dice that cannot move, auto-plays a single option, otherwise asks
  /// the player to pick a seed.
  void _advance(int p) {
    while (dice != 0 && _movable(p, dice).isEmpty) {
      msg = '${_n(p)} rolled $dice - no move';
      dice = rest.isEmpty ? 0 : rest.removeAt(0);
    }
    if (dice == 0) {
      _endTurn(p);
      return;
    }
    final m = _movable(p, dice);
    if (m.length == 1) {
      _hostMove(p, m.first);
      return;
    }
    msg = rest.isEmpty
        ? '${_n(p)} rolled $dice - pick a token'
        : 'Using $dice (other die: ${rest.first}) - pick a token';
    _sync();
  }

  void _endTurn(int p) {
    dice = 0;
    rest = [];
    if (_extra) {
      _extra = false;
      msg = _capNote
          ? '${_n(p)} captured a token! Roll again'
          : '${_n(p)} rolls again';
    } else {
      turn = 1 - p;
      if (!msg.contains('no move')) msg = '${_n(turn)} to roll';
    }
    _capNote = false;
    if (_shieldMsg) {
      msg = '🛡️ Shield saved your seed! $msg';
      _shieldMsg = false;
    }
    _sync();
  }

  void _hostMove(int p, int i) {
    if (win >= 0 || turn != p || dice == 0 || !_movable(p, dice).contains(i)) {
      return;
    }
    final d = dice;
    msg = '';
    tok[p][i] = tok[p][i] == -1 ? 0 : tok[p][i] + d;
    final np = tok[p][i];
    if (np <= 50) {
      final abs = (_start[p] + np) % 52;
      if (!_safe.contains(abs)) {
        final o = 1 - p;
        for (var k = 0; k < 4; k++) {
          final op = tok[o][k];
          if (op >= 0 && op <= 50 && (_start[o] + op) % 52 == abs) {
            if (solo && p == 1 && _shieldLeft > 0) {
              _shieldLeft--; // Seed Shield blocks this capture
              _shieldMsg = true;
              continue;
            }
            tok[o][k] = -1;
            _capNote = true;
            _extra = true;
          }
        }
      }
    }
    if (d == 6 || np == 56) _extra = true;
    dice = rest.isEmpty ? 0 : rest.removeAt(0);
    if (tok[p].every((e) => e == 56)) {
      win = p;
      dice = 0;
      rest = [];
      msg = '${_n(p)} wins! 🎉';
      if (solo && p == 0 && !_paidOut) {
        _paidOut = true;
        _cleared = level;
        GameWallet.coins.value += _reward();
        _store.level = level + 1; // next level unlocked + saved
        _store.save();
      }
      _sync();
      return;
    }
    _advance(p);
  }

  void _roll() {
    if (_isHost) {
      _hostRoll(0);
    } else {
      s!.client!.send({'t': 'roll'});
    }
  }

  void _rollDouble6() {
    final have = _store.n('double6');
    if (!solo || have <= 0 || turn != 0 || dice != 0 || win >= 0) return;
    _store.inv['double6'] = have - 1;
    _store.save();
    _hostRoll(0, double6: true);
  }

  /// With two dice, tap the dice to use the other one first.
  void _swapDice() {
    if (!solo || rest.isEmpty || dice == 0 || turn != 0) return;
    if (_movable(0, rest.first).isEmpty) return;
    final t = dice;
    dice = rest.first;
    rest[0] = t;
    msg = 'Using $dice (other die: ${rest.first}) - pick a token';
    setState(() {});
    if (_movable(0, dice).length == 1) _hostMove(0, _movable(0, dice).first);
  }

  void _tapBoard(Offset local, double size) {
    if (turn != me || dice == 0 || win >= 0 || _shop) return;
    final cell = size / 15;
    final mv = _movable(me, dice);
    for (final i in mv) {
      final c = _tokenPos(me, tok[me][i], i) * cell;
      if ((c - local).distance < cell * .7) {
        if (_isHost) {
          _hostMove(0, i);
        } else {
          s!.client!.send({'t': 'move', 'i': i});
        }
        return;
      }
    }
  }

  Widget _diceRow() {
    final all = (solo && shownDice.isNotEmpty)
        ? shownDice
        : (shown == 0 ? <int>[] : [shown]);
    if (all.isEmpty) {
      return const Text('🎲',
          style: TextStyle(fontSize: 46, color: Colors.white));
    }
    return GestureDetector(
      onTap: _swapDice,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final v in all)
            Text(String.fromCharCode(0x267F + v),
                style: const TextStyle(fontSize: 46, color: Colors.white)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final myTurn = turn == me && win < 0;
    final hint = (myTurn && dice > 0) ? _movable(me, dice).toSet() : <int>{};
    final d6 = solo ? _store.n('double6') : 0;
    return Container(
      decoration: gameBg(solo ? _store.bg : '', solo ? level : 1),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: Text(solo
              ? 'Ludo - Level $level'
              : 'Ludo - you are ${_n(me)}'),
          backgroundColor: _pc[me].withValues(alpha: .4),
          foregroundColor: Colors.white,
          actions: [
            if (solo)
              ValueListenableBuilder<int>(
                valueListenable: GameWallet.coins,
                builder: (_, v, _) => Center(child: Text('🪙 $v')),
              ),
            if (solo)
              IconButton(
                tooltip: 'Shop',
                icon: const Icon(Icons.storefront, color: Colors.amberAccent),
                onPressed: () => setState(() => _shop = true),
              ),
            IconButton(
              tooltip: 'How to play',
              icon: const Icon(Icons.help_outline),
              onPressed: _showHelp,
            ),
          ],
        ),
        body: Stack(
          children: [
            Positioned.fill(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(msg,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontSize: 16, color: Colors.white)),
                  ),
                  Expanded(
                    child: Center(
                      child: LayoutBuilder(builder: (context, c) {
                        final size = min(c.maxWidth, c.maxHeight);
                        return GestureDetector(
                          onTapUp: (d) => _tapBoard(d.localPosition, size),
                          child: SizedBox(
                            width: size,
                            height: size,
                            child: CustomPaint(
                              painter: _LudoPainter(tok, hint, me, turn),
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _diceRow(),
                        const SizedBox(width: 16),
                        FilledButton(
                          onPressed: (myTurn && dice == 0) ? _roll : null,
                          child: Text(myTurn
                              ? (dice == 0 ? 'Roll dice' : 'Tap a glowing token')
                              : (solo ? "Computer's turn" : "Opponent's turn")),
                        ),
                        if (d6 > 0) ...[
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed:
                                (myTurn && dice == 0) ? _rollDouble6 : null,
                            style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.amberAccent),
                            child: Text('6:6  ×$d6'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            // solo: game-over panel
            if (solo && win >= 0) _endPanel(),
            if (solo && _shop)
              Positioned.fill(
                child: ShopPanel(
                  title: 'LUDO SHOP',
                  store: _store,
                  items: _items,
                  onClose: () {
                    setState(() => _shop = false);
                    _maybeAi();
                  },
                  onBought: _onBought,
                  onChanged: () {
                    if (mounted) setState(() {});
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LudoPainter extends CustomPainter {
  _LudoPainter(this.tok, this.hint, this.me, this.turn);
  final List<List<int>> tok;
  final Set<int> hint;
  final int me, turn;

  static const _col = [
    Color(0xFFE53935), Color(0xFF43A047), Color(0xFFFDD835), Color(0xFF1E88E5),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.width / 15;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    Rect cr(num col, num row, [num w = 1, num h = 1]) =>
        Rect.fromLTWH(col * c, row * c, w * c, h * c);
    // bases
    final bases = [cr(0, 0, 6, 6), cr(9, 0, 6, 6), cr(9, 9, 6, 6), cr(0, 9, 6, 6)];
    for (var i = 0; i < 4; i++) {
      canvas.drawRect(bases[i], Paint()..color = _col[i]);
      canvas.drawRRect(
        RRect.fromRectAndRadius(bases[i].deflate(c * .8), Radius.circular(c)),
        Paint()..color = Colors.white,
      );
    }
    final line = Paint()
      ..color = Colors.black38
      ..style = PaintingStyle.stroke;
    // track
    for (var i = 0; i < 52; i++) {
      final p = _path[i];
      var f = Colors.white;
      if (i == 0) f = _col[0];
      if (i == 13) f = _col[1];
      if (i == 26) f = _col[2];
      if (i == 39) f = _col[3];
      canvas.drawRect(cr(p[0], p[1]), Paint()..color = f);
      canvas.drawRect(cr(p[0], p[1]), line);
      if (_safe.contains(i) && i % 13 != 0) {
        canvas.drawCircle(
            cr(p[0], p[1]).center, c * .22, Paint()..color = Colors.black45);
      }
    }
    // home columns
    for (var k = 1; k <= 5; k++) {
      canvas.drawRect(cr(k, 7), Paint()..color = _col[0]);
      canvas.drawRect(cr(7, k), Paint()..color = _col[1]);
      canvas.drawRect(cr(14 - k, 7), Paint()..color = _col[2]);
      canvas.drawRect(cr(7, 14 - k), Paint()..color = _col[3]);
      for (final r in [cr(k, 7), cr(7, k), cr(14 - k, 7), cr(7, 14 - k)]) {
        canvas.drawRect(r, line);
      }
    }
    // centre
    final m = Offset(7.5 * c, 7.5 * c);
    final tris = [
      [Offset(6 * c, 6 * c), Offset(6 * c, 9 * c), 0],
      [Offset(6 * c, 6 * c), Offset(9 * c, 6 * c), 1],
      [Offset(9 * c, 6 * c), Offset(9 * c, 9 * c), 2],
      [Offset(6 * c, 9 * c), Offset(9 * c, 9 * c), 3],
    ];
    for (final t in tris) {
      canvas.drawPath(
        Path()
          ..moveTo(m.dx, m.dy)
          ..lineTo((t[0] as Offset).dx, (t[0] as Offset).dy)
          ..lineTo((t[1] as Offset).dx, (t[1] as Offset).dy)
          ..close(),
        Paint()..color = _col[t[2] as int],
      );
    }
    // tokens
    for (var p = 0; p < 2; p++) {
      for (var i = 0; i < 4; i++) {
        final o = _tokenPos(p, tok[p][i], i) * c;
        if (p == me && hint.contains(i)) {
          canvas.drawCircle(o, c * .52,
              Paint()..color = Colors.orange.withValues(alpha: .7));
        }
        canvas.drawCircle(o, c * .36, Paint()..color = _pc[p]);
        canvas.drawCircle(
            o,
            c * .36,
            Paint()
              ..color = Colors.black87
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
        canvas.drawCircle(o.translate(-c * .1, -c * .1), c * .09,
            Paint()..color = Colors.white70);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}