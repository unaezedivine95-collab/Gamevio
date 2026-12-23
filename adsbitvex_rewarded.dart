import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

// ───────────────────── AdsBitvex rewarded ads ─────────────────────
// AdsBitvex has no native Flutter/Kotlin SDK. It is a JavaScript SDK made for
// WebView apps, so we load it inside a full-screen WebView overlay:
//
//   1. a local HTML string includes the SDK script (appid=000655)
//   2. when the page finishes loading, Flutter runs window.showadsbitvex()
//   3. the JS Promise reports back through a JavaScriptChannel:
//        resolve -> "reward_earned"   reject -> "ad_failed"
//   4. the overlay closes itself and returns an [AdResult]
//
// Usage:
//   final result = await AdsBitvexRewardedService.show(context);
//   if (result == AdResult.rewarded) { /* grant coins / revive */ }

enum AdResult { rewarded, failed, cancelled }

class AdsBitvexRewardedService {
  AdsBitvexRewardedService._();

  static const String appId = '000655';
  static const String sdkUrl =
      'https://sdk.adsbitvex.com/functions/v1/ad-script?appid=$appId';

  static bool _showing = false;

  /// Opens the full-screen rewarded ad. Returns:
  ///  - [AdResult.rewarded]  the user watched the whole ad
  ///  - [AdResult.failed]    no ad available / SDK or network error
  ///  - [AdResult.cancelled] the user closed it early
  static Future<AdResult> show(BuildContext context) async {
    if (_showing) return AdResult.cancelled; // never stack two ads
    _showing = true;
    try {
      final r = await Navigator.of(context, rootNavigator: true).push<AdResult>(
        PageRouteBuilder<AdResult>(
          opaque: true,
          fullscreenDialog: true,
          transitionDuration: const Duration(milliseconds: 150),
          reverseTransitionDuration: const Duration(milliseconds: 100),
          pageBuilder: (_, _, _) => const _AdsBitvexOverlay(),
          transitionsBuilder: (_, a, _, child) =>
              FadeTransition(opacity: a, child: child),
        ),
      );
      return r ?? AdResult.cancelled;
    } finally {
      _showing = false;
    }
  }
}

class _AdsBitvexOverlay extends StatefulWidget {
  const _AdsBitvexOverlay();

  @override
  State<_AdsBitvexOverlay> createState() => _AdsBitvexOverlayState();
}

class _AdsBitvexOverlayState extends State<_AdsBitvexOverlay> {
  static const String _html = '''
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
  html, body { margin:0; padding:0; background:#000; height:100%; }
</style>
<script src="${AdsBitvexRewardedService.sdkUrl}"></script>
<script>
  var started = false;
  function send(msg) {
    try { AdsBridge.postMessage(msg); } catch (e) {}
  }
  function runAd() {
    if (started) return;
    started = true;
    try {
      if (typeof window.showadsbitvex !== 'function') {
        send('ad_failed');
        return;
      }
      window.showadsbitvex()
        .then(function () { send('reward_earned'); })
        .catch(function () { send('ad_failed'); });
    } catch (e) {
      send('ad_failed');
    }
  }
</script>
</head>
<body></body>
</html>
''';

  late final WebViewController _web;
  Timer? _timeout;
  Timer? _closeTimer;
  bool _done = false;
  bool _canClose = false;

  @override
  void initState() {
    super.initState();

    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..addJavaScriptChannel('AdsBridge', onMessageReceived: (m) {
        final msg = m.message.trim();
        if (msg == 'reward_earned') {
          _finish(AdResult.rewarded);
        } else if (msg == 'ad_failed') {
          _finish(AdResult.failed);
        }
      })
      ..setNavigationDelegate(NavigationDelegate(
        // Auto-start the ad as soon as the page (and the SDK script) loaded.
        onPageFinished: (_) {
          if (_done) return;
          _web.runJavaScript('runAd();');
        },
        onWebResourceError: (e) {
          // Only the main page matters; failed sub-resources are ignored.
          if (e.isForMainFrame ?? true) _finish(AdResult.failed);
        },
      ));

    // Android: DOM storage on, and let the ad video autoplay without a tap.
    final platform = _web.platform;
    if (platform is AndroidWebViewController) {
      platform.setMediaPlaybackRequiresUserGesture(false);
    }

    _web.loadHtmlString(_html, baseUrl: 'https://sdk.adsbitvex.com');

    // Safety nets so the player is never stuck on a black screen.
    _timeout = Timer(const Duration(seconds: 75), () => _finish(AdResult.failed));
    _closeTimer = Timer(const Duration(seconds: 30), () {
      if (mounted && !_done) setState(() => _canClose = true);
    });
  }

  void _finish(AdResult r) {
    if (_done || !mounted) return;
    _done = true;
    _timeout?.cancel();
    _closeTimer?.cancel();
    Navigator.of(context).pop(r);
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _closeTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false, // the back button must not skip a rewarded ad
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _canClose) _finish(AdResult.cancelled);
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(children: [
          Positioned.fill(child: WebViewWidget(controller: _web)),
          if (_canClose)
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: IconButton(
                  tooltip: 'Close',
                  onPressed: () => _finish(AdResult.cancelled),
                  icon: const Icon(Icons.close, color: Colors.white70),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}