import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

// Put your NEW (rolled) PUBLIC key here. NEVER put the secret key in the app.
const String kPaystackPublicKey = 'pk_live_0869a203dafc0cf0e4a528cfaee4377c76682f15';

const String _emailPrefKey = 'pay_email';

/// Currencies a player can pay in. Paystack converts USD and settles to your
/// Naira account (confirm settlement details in your Paystack dashboard).
enum PayCurrency {
  ngn('NGN', 'N'),
  usd('USD', r'$');

  const PayCurrency(this.code, this.symbol);
  final String code;
  final String symbol;
}

/// Opens Paystack checkout for [amount] in [currency] (whole units: naira or
/// dollars). Returns the Paystack reference when the popup reports success,
/// or null if cancelled/failed. The reference must then be confirmed on the
/// server (SupabaseService.verifyPayment), which must check amount + currency.
/// [itemKey] is one of: revive, ghost, boot, speed.
Future<String?> payWithPaystack(
  BuildContext context, {
  required int amount,
  required PayCurrency currency,
  required String title,
  required String itemKey,
}) async {
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted) return null;

  var email = prefs.getString(_emailPrefKey);
  if (email == null || !_validEmail(email)) {
    email = await _askEmail(context);
    if (email == null) return null;
    await prefs.setString(_emailPrefKey, email);
  }
  if (!context.mounted) return null;

  return Navigator.of(context).push<String>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _PaystackPage(
        email: email!,
        amount: amount,
        currency: currency,
        title: title,
        itemKey: itemKey,
      ),
    ),
  );
}

bool _validEmail(String e) =>
    RegExp(r'^[\w.+-]+@[\w-]+\.[\w.-]+$').hasMatch(e.trim());

Future<String?> _askEmail(BuildContext context) {
  final ctrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Your email'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Paystack needs an email to send your receipt.'),
          const SizedBox(height: 10),
          TextField(
            controller: ctrl,
            keyboardType: TextInputType.emailAddress,
            autofocus: true,
            decoration: const InputDecoration(hintText: 'you@example.com'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: () {
            final v = ctrl.text.trim();
            if (_validEmail(v)) Navigator.pop(ctx, v);
          },
          child: const Text('Continue'),
        ),
      ],
    ),
  );
}

class _PaystackPage extends StatefulWidget {
  const _PaystackPage({
    required this.email,
    required this.amount,
    required this.currency,
    required this.title,
    required this.itemKey,
  });
  final String email;
  final int amount;
  final PayCurrency currency;
  final String title;
  final String itemKey;

  @override
  State<_PaystackPage> createState() => _PaystackPageState();
}

class _PaystackPageState extends State<_PaystackPage> {
  late final WebViewController _ctrl;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    final ref =
        'GV${DateTime.now().millisecondsSinceEpoch}${Random().nextInt(9999)}';

    // jsonEncode safely quotes values for JavaScript.
    final html = '''
<!DOCTYPE html><html><head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>body{margin:0;background:#0B1030;color:#fff;font-family:sans-serif;
display:flex;align-items:center;justify-content:center;height:100vh}</style>
<script src="https://js.paystack.co/v1/inline.js"></script>
</head><body><div>Opening secure checkout...</div>
<script>
window.onload = function () {
  try {
    var h = PaystackPop.setup({
      key: ${jsonEncode(kPaystackPublicKey)},
      email: ${jsonEncode(widget.email)},
      amount: ${widget.amount * 100},
      currency: ${jsonEncode(widget.currency.code)},
      ref: ${jsonEncode(ref)},
      metadata: {item: ${jsonEncode(widget.itemKey)}, currency: ${jsonEncode(widget.currency.code)}},
      callback: function (r) { Pay.postMessage('success:' + r.reference); },
      onClose: function () { Pay.postMessage('closed'); }
    });
    h.openIframe();
  } catch (e) { Pay.postMessage('error'); }
};
</script></body></html>''';

    _ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF0B1030))
      ..addJavaScriptChannel('Pay', onMessageReceived: (m) {
        if (_done) return;
        final msg = m.message;
        if (msg.startsWith('success:')) {
          _finish(msg.substring(8));
        } else {
          _finish(null);
        }
      })
      ..loadHtmlString(html, baseUrl: 'https://standard.paystack.co');
  }

  void _finish(String? ref) {
    _done = true;
    if (mounted) Navigator.of(context).pop(ref);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Pay ${widget.currency.symbol}${widget.amount} - ${widget.title}'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => _finish(null),
        ),
      ),
      body: WebViewWidget(controller: _ctrl),
    );
  }
}