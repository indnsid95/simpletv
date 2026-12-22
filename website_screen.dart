import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../config.dart';
import '../theme.dart';

/// Opens one of your websites. TV boxes and phones: inside SimpleTV, with a
/// pointer you move with the remote. Computers: full screen in the browser.
Future<void> openWebsite(BuildContext context, String name, String url) async {
  var u = url.trim();
  if (!u.startsWith('http')) u = 'https://$u';
  final inApp = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  if (inApp) {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => WebsiteScreen(name: name, url: u)));
    return;
  }
  if (Platform.isLinux) {
    for (final cmd in [
      ['chromium', '--start-fullscreen', u],
      ['chromium-browser', '--start-fullscreen', u],
      ['google-chrome', '--start-fullscreen', u],
      ['firefox', '--kiosk', u],
    ]) {
      try {
        await Process.start(cmd.first, cmd.sublist(1), mode: ProcessStartMode.detached);
        return;
      } catch (_) {}
    }
  }
  final ok = await launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) toast(context, "Couldn't open $u");
}

class WebsiteScreen extends StatefulWidget {
  final String name;
  final String url;
  const WebsiteScreen({super.key, required this.name, required this.url});

  @override
  State<WebsiteScreen> createState() => _WebsiteScreenState();
}

class _WebsiteScreenState extends State<WebsiteScreen> {
  late final WebViewController _web;
  final _focus = FocusNode();
  Offset _cursor = const Offset(200, 200);
  Size _size = Size.zero;
  bool _loading = true;
  bool _showCursor = false; // shows once the remote is used

  @override
  void initState() {
    super.initState();
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (mounted) setState(() => _loading = true);
        },
        onPageFinished: (_) {
          if (mounted) setState(() => _loading = false);
        },
      ))
      ..loadRequest(Uri.parse(widget.url));
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _back() async {
    if (await _web.canGoBack()) {
      await _web.goBack();
    } else if (mounted) {
      Navigator.of(context).maybePop();
    }
  }

  // OK on the remote: click whatever is under the pointer.
  Future<void> _click() async {
    final x = _cursor.dx.round(), y = _cursor.dy.round();
    await _web.runJavaScript('''
      (function(){
        var el = document.elementFromPoint($x, $y);
        if (!el) return;
        el.focus && el.focus();
        ['pointerdown','mousedown','pointerup','mouseup'].forEach(function(t){
          el.dispatchEvent(new MouseEvent(t, {bubbles:true, cancelable:true, clientX:$x, clientY:$y, view:window}));
        });
        el.click && el.click();
      })();
    ''');
  }

  void _move(double dx, double dy) {
    const step = 40.0;
    var nx = _cursor.dx + dx * step, ny = _cursor.dy + dy * step;
    // At the top or bottom edge, scroll the page instead.
    if (ny < 10) {
      _web.runJavaScript('window.scrollBy(0, -${(_size.height * 0.6).round()});');
      ny = 10;
    } else if (_size.height > 0 && ny > _size.height - 10) {
      _web.runJavaScript('window.scrollBy(0, ${(_size.height * 0.6).round()});');
      ny = _size.height - 10;
    }
    if (nx < 0) nx = 0;
    if (_size.width > 0 && nx > _size.width - 4) nx = _size.width - 4;
    setState(() {
      _cursor = Offset(nx, ny);
      _showCursor = true;
    });
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowUp) {
      _move(0, -1);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _move(0, 1);
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _move(-1, 0);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _move(1, 0);
    } else if (e is KeyDownEvent && (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter)) {
      _click();
    } else if (e is KeyDownEvent && (k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.browserBack)) {
      _back();
    } else if (k == LogicalKeyboardKey.channelUp || k == LogicalKeyboardKey.pageUp) {
      _web.runJavaScript('window.scrollBy(0, -${(_size.height * 0.9).round()});');
    } else if (k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.pageDown) {
      _web.runJavaScript('window.scrollBy(0, ${(_size.height * 0.9).round()});');
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(children: [
            Container(
              color: AppColors.bgDeep,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(children: [
                IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close, color: Colors.white), tooltip: 'Close'),
                IconButton(onPressed: _back, icon: const Icon(Icons.arrow_back, color: Colors.white), tooltip: 'Back'),
                IconButton(onPressed: () => _web.reload(), icon: const Icon(Icons.refresh, color: Colors.white), tooltip: 'Reload'),
                const SizedBox(width: 8),
                Expanded(child: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                if (_loading) const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                const SizedBox(width: 8),
                const Text('Remote: arrows move · OK clicks · Back goes back', style: TextStyle(color: AppColors.muted, fontSize: 12)),
              ]),
            ),
            Expanded(
              child: Focus(
                focusNode: _focus,
                autofocus: true,
                onKeyEvent: _onKey,
                child: LayoutBuilder(builder: (context, box) {
                  _size = Size(box.maxWidth, box.maxHeight);
                  return Stack(children: [
                    Positioned.fill(child: WebViewWidget(controller: _web)),
                    if (_showCursor)
                      Positioned(
                        left: _cursor.dx - 4,
                        top: _cursor.dy - 2,
                        child: const IgnorePointer(
                          child: Icon(Icons.navigation, size: 34, color: AppColors.gold, shadows: [Shadow(color: Colors.black, blurRadius: 6)]),
                        ),
                      ),
                  ]);
                }),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
