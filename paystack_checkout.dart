import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

// Put your NEW (rolled) PUBLIC key here. NEVER put the secret key in the app.
const String kPaystackPublicKey = 'pk_live_0869a203dafc0cf0e4a528cfaee4377c76682f15';

const String _emailPrefKey = 'pay_email';

/// Opens Paystack checkout. Returns the Paystack reference when the popup
/// reports success, or null if cancelled/failed. The reference must then be
/// confirmed on the server (SupabaseService.verifyPayment).
///
/// Currency:
///  - [currency] 'NGN' (default): charges [amountNaira] naira.
///  - [currency] 'USD': charges [amountUsd] dollars. Paystack converts and
///    settles into your Naira account (USD must be enabled on your Paystack
///    account: Settings -> Preferences / contact Paystack support).
Future<String?> payWithPaystack(
  BuildContext context, {
  required int amountNaira,
  required String title,
  required String itemKey,
  String currency = 'NGN',
  int? amountUsd,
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

  final usd = currency == 'USD' && amountUsd != null;
  return Navigator.of(context).push<String>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _PaystackPage(
        email: email!,
        amountNaira: amountNaira,
        currency: usd ? 'USD' : 'NGN',
        amountUsd: amountUsd ?? 0,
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
    required this.amountNaira,
    required this.currency,
    required this.amountUsd,
    required this.title,
    required this.itemKey,
  });
  final String email;
  final int amountNaira;
  final String currency; // 'NGN' or 'USD'
  final int amountUsd;
  final String title;
  final String itemKey;

  bool get isUsd => currency == 'USD';

  /// Amount in the smallest unit (kobo / cents).
  int get minor => (isUsd ? amountUsd : amountNaira) * 100;

  String get label => isUsd ? '\$$amountUsd' : 'N$amountNaira';

  @override
  State<_PaystackPage> createState() => _PaystackPageState();
}

class _PaystackPageState extends State<_PaystackPage> {
  late final WebViewController _ctrl;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    final ref = 'GV${DateTime.now().millisecondsSinceEpoch}';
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
      key: '$kPaystackPublicKey',
      email: '${widget.email}',
      amount: ${widget.minor},
      currency: '${widget.currency}',
      ref: '$ref',
      metadata: {item: '${widget.itemKey}', currency: '${widget.currency}'},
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
        title: Text('Pay ${widget.label} - ${widget.title}'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => _finish(null),
        ),
      ),
      body: WebViewWidget(controller: _ctrl),
    );
  }
}