import 'package:flutter/material.dart';
import 'package:gamevio/games/paystack_checkouts.dart';

import '../services/supabase_service.dart';

// Shared shop used by Fruit Cutter and Fruit Crush.
// Put this file in the SAME folder as adventure_run_game.dart and
// paystack_checkout.dart.
//
// Prices follow the same tiers as the rest of the app:
//   Tier 1  N1,500  / $1
//   Tier 2  N7,500  / $5
//   Tier 3  N15,000 / $10
// Players choose Naira or Dollars at checkout (Paystack converts USD and
// settles to your Naira account).

String nairaText(int n) {
  final s = n.toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return 'N$b';
}

class ItemPrice {
  const ItemPrice(this.naira, this.usd);
  final int naira, usd;

  int of(PayCurrency c) => c == PayCurrency.ngn ? naira : usd;

  String show(PayCurrency c) =>
      c == PayCurrency.ngn ? nairaText(naira) : '\$$usd';

  String get label => '${nairaText(naira)} / \$$usd';
}

const ItemPrice kTier1 = ItemPrice(1500, 1);
const ItemPrice kTier2 = ItemPrice(7500, 5);
const ItemPrice kTier3 = ItemPrice(15000, 10);

class ShopItem {
  const ShopItem({
    required this.key,
    required this.emoji,
    required this.name,
    required this.desc,
    required this.price,
    required this.color,
    this.permanent = false,
  });

  /// Also used as the Paystack itemKey and the inventory key on the server.
  final String key;
  final String emoji, name, desc;
  final ItemPrice price;
  final Color color;

  /// true = bought once and kept forever (no uses counted).
  final bool permanent;
}

const List<String> _allKeys = [
  'double_strike',
  'bomb_dodger',
  'slow_mo',
  'extra_heart',
  'coin_x2',
  'super_fruit',
  'fruit_bomb',
  'hammer',
  'move_pack',
  'start_moves',
  // Whot
  'super_card',
  'whot_peek',
  'whot_shield',
  'whot_swap',
  'whot_head_start',
];

/// Local copy of what the player owns. The SERVER (Supabase) is the source of
/// truth; this is only for the UI.
class GameStock {
  static final Map<String, int> _s = {};

  static int count(String k) => _s[k] ?? 0;
  static bool owns(String k) => count(k) > 0;

  /// Uses one charge (consumables only).
  static void spend(String k) {
    final n = count(k);
    if (n <= 0) return;
    _s[k] = n - 1;
    SupabaseService.useItem(k).catchError((_) {
      load();
    });
  }

  static Future<void> load() async {
    try {
      await SupabaseService.retryPending();
      final m = await SupabaseService.fetchInventory();
      if (m == null) return;
      for (final k in _allKeys) {
        final v = m[k];
        _s[k] = v is bool ? (v ? 1 : 0) : (v is num ? v.toInt() : 0);
      }
    } catch (_) {
      // offline: keep whatever we had
    }
  }
}

const TextStyle _shopText = TextStyle(
  color: Colors.white,
  fontSize: 16,
  fontWeight: FontWeight.w800,
  shadows: [Shadow(color: Colors.black54, blurRadius: 4, offset: Offset(0, 1))],
);

void _toast(BuildContext ctx, String m) {
  if (!ctx.mounted) return;
  ScaffoldMessenger.maybeOf(ctx)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
        SnackBar(content: Text(m), duration: const Duration(seconds: 2)));
}

Future<PayCurrency?> _pickCurrency(BuildContext ctx, ItemPrice price) {
  return showDialog<PayCurrency>(
    context: ctx,
    builder: (dCtx) => SimpleDialog(
      backgroundColor: const Color(0xFF1A1250),
      title: const Text('Pay with', style: _shopText),
      children: [
        for (final c in PayCurrency.values)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dCtx, c),
            child: Text(
              c == PayCurrency.ngn
                  ? 'Naira  (${price.show(c)})'
                  : 'Dollars  (${price.show(c)})',
              style: _shopText,
            ),
          ),
      ],
    ),
  );
}

/// Asks Naira/Dollars, opens Paystack, then has the server confirm the
/// payment. Returns true only once the server confirms it.
Future<bool> buyItem(BuildContext ctx, ShopItem item) async {
  final cur = await _pickCurrency(ctx, item.price);
  if (cur == null || !ctx.mounted) return false;

  final ref = await payWithPaystack(
    ctx,
    amount: item.price.of(cur),
    currency: cur,
    title: item.name,
    itemKey: item.key,
  );
  if (ref == null) {
    _toast(ctx, 'Payment not completed');
    return false;
  }

  _toast(ctx, 'Confirming payment...');
  final ok = await SupabaseService.verifyPayment(ref, item.key, cur.code);
  if (ok) {
    _toast(ctx, '${item.name} purchased!');
  } else {
    _toast(ctx,
        'Could not confirm yet. It will retry next time you open the game. Ref: $ref');
  }
  return ok;
}

/// Bottom-sheet shop. Completes when the sheet is closed.
Future<void> showItemShop(
  BuildContext context, {
  required String title,
  required List<ShopItem> items,
}) async {
  await GameStock.load();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        Future<void> buy(ShopItem item) async {
          final ok = await buyItem(ctx, item);
          if (!ok) return;
          await GameStock.load();
          if (ctx.mounted) setSheet(() {});
        }

        return ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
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
                  Text(title,
                      style: _shopText.copyWith(fontSize: 22, letterSpacing: 2)),
                  const SizedBox(height: 8),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final it in items)
                          _ShopTile(
                            item: it,
                            owned: it.permanent
                                ? (GameStock.owns(it.key) ? 'Owned' : 'Not owned')
                                : 'Owned: ${GameStock.count(it.key)}',
                            disabled: it.permanent && GameStock.owns(it.key),
                            onBuy: () => buy(it),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _ShopTile extends StatelessWidget {
  const _ShopTile({
    required this.item,
    required this.owned,
    required this.onBuy,
    this.disabled = false,
  });
  final ShopItem item;
  final String owned;
  final VoidCallback onBuy;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final color = item.color;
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
          Text(item.emoji, style: const TextStyle(fontSize: 34)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.name, style: _shopText),
                const SizedBox(height: 2),
                Text(item.desc,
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
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: disabled ? null : onBuy,
            child: Text(disabled ? 'OWNED' : item.price.label,
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}