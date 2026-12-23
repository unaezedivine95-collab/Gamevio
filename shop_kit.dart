import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'adventure_run_game.dart' show GameWallet;
import 'paystack_checkout.dart';

// Shared shop used by Ludo and Whot (same Paystack service as Stick Fight).
// Prices: naira is the base, dollars = naira / 1500
// (₦1,500 = $1, ₦7,500 = $5, ₦15,000 = $10).

const int kNairaPerDollar = 1500;

class PayItem {
  const PayItem(this.id, this.name, this.emoji, this.naira, this.desc,
      {this.max = 1, this.section = 'ITEMS'});
  final String id, name, emoji, desc, section;
  final int naira, max;
  int get usd => naira ~/ kNairaPerDollar;

  /// Items whose id starts with bg_ are board backgrounds.
  bool get isBg => id.startsWith('bg_');
}

String nairaText(int n) =>
    '₦${n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ',')}';
String dollarText(int n) => '\$$n';
String priceText(PayItem p, bool usd) =>
    usd ? dollarText(p.usd) : nairaText(p.naira);

/// Saved shop data for one game (inventory, level, currency, background).
class ShopStore {
  ShopStore(this.key);
  final String key;
  SharedPreferences? _p;
  bool loaded = false;
  final Map<String, int> inv = {};
  final Set<String> refs = {};
  int level = 1;
  bool usd = false;
  String bg = ''; // '' = automatic (changes every level)

  int n(String id) => inv[id] ?? 0;

  Future<void> load() async {
    if (loaded) return;
    try {
      final p = _p = await SharedPreferences.getInstance();
      final raw = p.getString(key);
      if (raw != null) {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        inv
          ..clear()
          ..addAll((m['inv'] as Map? ?? {})
              .map((k, v) => MapEntry(k.toString(), (v as num).toInt())));
        refs
          ..clear()
          ..addAll(List<String>.from(m['refs'] as List? ?? const []));
        level = max(1, (m['lvl'] as num?)?.toInt() ?? 1);
        usd = m['usd'] == true;
        bg = (m['bg'] as String?) ?? '';
      }
    } catch (_) {}
    loaded = true;
  }

  void save() {
    try {
      _p?.setString(
        key,
        jsonEncode({
          'inv': inv,
          'refs': refs.toList(),
          'lvl': level,
          'usd': usd,
          'bg': bg,
        }),
      );
    } catch (_) {}
  }
}

/// Opens the Paystack popup and delivers the item once per reference.
/// Returns (success, message).
Future<(bool, String)> payForItem(
  BuildContext context,
  ShopStore st,
  PayItem it, {
  bool? usd,
}) async {
  if (st.n(it.id) >= it.max) return (false, '${it.name}: maximum reached');
  final useUsd = usd ?? st.usd;
  final ref = await payWithPaystack(
    context,
    amountNaira: it.naira,
    title: it.name,
    itemKey: it.id,
    currency: useUsd ? 'USD' : 'NGN',
    amountUsd: it.usd,
  );
  if (ref == null) return (false, 'Payment not completed.');
  if (st.refs.contains(ref)) {
    return (false, 'That payment was already delivered.');
  }
  st.refs.add(ref);
  st.inv[it.id] = st.n(it.id) + 1;
  if (it.isBg) st.bg = it.id;
  st.save();
  return (true, '✅ Payment successful: ${it.name}!');
}

// ── backgrounds ─────────────────────────────────────────────────────────

const List<List<Color>> _levelBgs = [
  [Color(0xFF0F2027), Color(0xFF2C5364)],
  [Color(0xFF3A1C71), Color(0xFFD76D77)],
  [Color(0xFF134E5E), Color(0xFF71B280)],
  [Color(0xFF42275A), Color(0xFF734B6D)],
  [Color(0xFF232526), Color(0xFF414345)],
  [Color(0xFF8E2DE2), Color(0xFF4A00E0)],
];

List<Color> bgColors(String id, int level) {
  switch (id) {
    case 'bg_ocean':
      return const [Color(0xFF001F3F), Color(0xFF0074D9), Color(0xFF39CCCC)];
    case 'bg_sunset':
      return const [Color(0xFF2B0B3A), Color(0xFFFF512F), Color(0xFFF09819)];
    case 'bg_galaxy':
      return const [Color(0xFF000000), Color(0xFF1B0B3A), Color(0xFF3B1659)];
    default:
      return _levelBgs[(max(1, level) - 1) % _levelBgs.length];
  }
}

BoxDecoration gameBg(String id, int level) => BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: bgColors(id, level),
      ),
    );

// ── shop panel ──────────────────────────────────────────────────────────

class ShopPanel extends StatefulWidget {
  const ShopPanel({
    super.key,
    required this.title,
    required this.store,
    required this.items,
    required this.onClose,
    required this.onBought,
    required this.onChanged,
  });
  final String title;
  final ShopStore store;
  final List<PayItem> items;
  final VoidCallback onClose, onChanged;

  /// Called right after a purchase is delivered, so the game can apply it
  /// to the running match immediately.
  final void Function(PayItem item) onBought;

  @override
  State<ShopPanel> createState() => _ShopPanelState();
}

class _ShopPanelState extends State<ShopPanel> {
  bool _busy = false;
  String? _status;
  ShopStore get st => widget.store;

  Future<void> _buy(PayItem it) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = 'Opening secure checkout...';
    });
    final r = await payForItem(context, st, it);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = r.$2;
    });
    if (r.$1) widget.onBought(it);
    widget.onChanged();
  }

  TextStyle _t(Color c, double s) => TextStyle(
      color: c, fontSize: s, fontWeight: FontWeight.w900, letterSpacing: 1.5);

  Widget _chip(String label, bool on, VoidCallback tap) => GestureDetector(
        onTap: tap,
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

  Widget _card(String emoji, String title, String sub, Widget trailing,
          {bool hl = false}) =>
      Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
              colors: [Color(0xFF1B1B38), Color(0xFF111124)]),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: hl ? Colors.greenAccent : Colors.white24),
        ),
        child: Row(children: [
          SizedBox(
              width: 34,
              child: Center(
                  child: Text(emoji, style: const TextStyle(fontSize: 24)))),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold)),
                Text(sub,
                    style:
                        const TextStyle(color: Colors.white54, fontSize: 11)),
              ],
            ),
          ),
          trailing,
        ]),
      );

  Widget _row(PayItem it) {
    final have = st.n(it.id);
    Widget trailing;
    var hl = false;
    if (it.isBg && have > 0) {
      hl = st.bg == it.id;
      trailing = ElevatedButton(
        onPressed: () {
          setState(() {
            st.bg = it.id;
            st.save();
          });
          widget.onChanged();
        },
        child: Text(hl ? 'In use' : 'Use'),
      );
    } else if (have >= it.max) {
      trailing = const Text('MAX',
          style:
              TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.w900));
    } else {
      trailing = ElevatedButton(
        onPressed: _busy ? null : () => _buy(it),
        child: Text(priceText(it, st.usd)),
      );
    }
    final own = (have > 0 && !it.isBg)
        ? (it.max > 1 ? '   •   Owned: $have' : '   •   Owned')
        : '';
    return _card(it.emoji, it.name, '${it.desc}$own', trailing, hl: hl);
  }

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    String? last;
    for (final it in widget.items) {
      if (it.section != last) {
        last = it.section;
        rows.add(Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 2),
          child: Text(it.section, style: _t(Colors.amberAccent, 12)),
        ));
        if (it.isBg) {
          rows.add(_card(
            '🎨',
            'Auto background',
            'Changes every level',
            ElevatedButton(
              onPressed: () {
                setState(() {
                  st.bg = '';
                  st.save();
                });
                widget.onChanged();
              },
              child: Text(st.bg.isEmpty ? 'In use' : 'Use'),
            ),
            hl: st.bg.isEmpty,
          ));
        }
      }
      rows.add(_row(it));
    }
    return Container(
      color: Colors.black.withValues(alpha: .95),
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Column(children: [
                Row(children: [
                  Text(widget.title, style: _t(const Color(0xFFFFE100), 20)),
                  const SizedBox(width: 10),
                  _chip('₦ Naira', !st.usd, () {
                    setState(() {
                      st.usd = false;
                      st.save();
                    });
                  }),
                  const SizedBox(width: 6),
                  _chip('\$ Dollar', st.usd, () {
                    setState(() {
                      st.usd = true;
                      st.save();
                    });
                  }),
                  const Spacer(),
                  ValueListenableBuilder<int>(
                    valueListenable: GameWallet.coins,
                    builder: (_, v, _) => Text('🪙 $v',
                        style: const TextStyle(
                            color: Colors.amberAccent,
                            fontWeight: FontWeight.bold)),
                  ),
                  IconButton(
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close, color: Colors.white70),
                  ),
                ]),
                Expanded(child: ListView(children: rows)),
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 6),
                  child: Text(
                      _status ??
                          'Pay in ₦ or \$ through Paystack  (₦1,500 = \$1).',
                      textAlign: TextAlign.center,
                      style:
                          const TextStyle(color: Colors.white70, fontSize: 11)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}