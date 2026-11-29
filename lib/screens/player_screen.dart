import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../config.dart';
import '../models.dart';
import '../portal.dart';
import '../storage.dart';

class PlayerScreen extends StatefulWidget {
  final List<Channel>? channels;
  final int index;
  final String title;
  final Future<String> Function()? resolve;

  /// Live TV: up / down (or the on-screen buttons) change channel.
  const PlayerScreen.live({super.key, required List<Channel> this.channels, required this.index})
      : title = '',
        resolve = null;

  /// A movie, an episode, or a downloaded file.
  const PlayerScreen.vod({super.key, required this.title, required Future<String> Function() this.resolve})
      : channels = null,
        index = 0;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player = Player(configuration: PlayerConfiguration(bufferSize: 64 * 1024 * 1024));
  late final VideoController _video = VideoController(_player);
  final FocusNode _focus = FocusNode();
  StreamSubscription<String>? _errSub;

  late int _idx = widget.index;
  bool _loading = true;
  String _error = '';
  bool _overlay = true;
  Timer? _hide;
  List<EpgItem> _epg = const [];
  int _openSeq = 0;

  bool get _live => widget.channels != null;
  Channel? get _ch => _live ? widget.channels![_idx] : null;

  @override
  void initState() {
    super.initState();
    _errSub = _player.stream.error.listen((e) {
      if (!mounted || e.isEmpty) return;
      setState(() {
        _error = "This stream isn't playing right now. Try again or pick another.";
        _loading = false;
      });
    });
    _player.stream.buffering.listen((b) {
      if (mounted && !b && _loading) setState(() => _loading = false);
    });
    _open();
  }

  Future<void> _open() async {
    final seq = ++_openSeq;
    setState(() {
      _loading = true;
      _error = '';
      _epg = const [];
    });
    _showOverlay();
    try {
      final url = _live ? await Portal.instance.liveUrl(_ch!) : await widget.resolve!();
      if (seq != _openSeq || !mounted) return;
      final isFile = !url.startsWith('http') && !url.startsWith('rtmp') && !url.startsWith('rtsp');
      await _player.open(Media(url, httpHeaders: isFile ? const {} : Portal.instance.streamHeaders));
      if (_live) {
        Storage.setLastChannel(_ch!.id);
        Portal.instance.shortEpg(_ch!).then((e) {
          if (mounted && seq == _openSeq) setState(() => _epg = e);
        });
      }
    } catch (e) {
      if (!mounted || seq != _openSeq) return;
      setState(() {
        _error = e is PortalException ? e.message : "Couldn't start this video.";
        _loading = false;
      });
    }
  }

  void _zap(int delta) {
    if (!_live) return;
    final n = widget.channels!.length;
    setState(() => _idx = (_idx + delta + n) % n);
    _open();
  }

  void _showOverlay() {
    _hide?.cancel();
    if (!_overlay) setState(() => _overlay = true);
    _hide = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _overlay = false);
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || !_live) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.channelUp || k == LogicalKeyboardKey.pageUp) {
      _zap(-1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.pageDown) {
      _zap(1);
      return KeyEventResult.handled;
    }
    // OK button while no on-screen button is focused: show the info bar.
    if (_focus.hasPrimaryFocus && (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter)) {
      _showOverlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) _showOverlay();
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _hide?.cancel();
    _errSub?.cancel();
    _focus.dispose();
    _player.dispose();
    super.dispose();
  }

  String _fmt(DateTime? t) => t == null ? '' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final title = _live ? '${_ch!.number} · ${_ch!.name}' : widget.title;
    final now = _epg.isNotEmpty ? _epg.first : null;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(children: [
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, box) {
                // Give the video the whole window so it fills the screen.
                final video = Video(
                  controller: _video,
                  width: box.maxWidth,
                  height: box.maxHeight,
                  fit: BoxFit.contain,
                  alignment: Alignment.center,
                  fill: Colors.black,
                  controls: _live ? NoVideoControls : AdaptiveVideoControls,
                );
                if (!_live) return video;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _showOverlay,
                  onVerticalDragEnd: (d) {
                    final v = d.primaryVelocity ?? 0;
                    if (v < -300) _zap(1);
                    if (v > 300) _zap(-1);
                  },
                  child: SizedBox(width: box.maxWidth, height: box.maxHeight, child: video),
                );
              },
            ),
          ),
          if (_loading && _error.isEmpty) const Center(child: CircularProgressIndicator(color: Colors.white)),
          if (_error.isNotEmpty)
            Center(
              child: Container(
                margin: const EdgeInsets.all(24),
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_error, textAlign: TextAlign.center, style: const TextStyle(height: 1.4)),
                  const SizedBox(height: 14),
                  FilledButton(autofocus: true, onPressed: _open, child: const Text('Try again')),
                ]),
              ),
            ),
          // Top bar: back + title (always for VOD controls area, fades for live)
          AnimatedOpacity(
            opacity: (_overlay || !_live) ? 1 : 0,
            duration: const Duration(milliseconds: 250),
            child: SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(4, 4, 16, 24),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.black87, Colors.transparent]),
                ),
                child: Row(children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: Colors.white)),
                  ),
                  if (_live)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: AppColors.live, borderRadius: BorderRadius.circular(6)),
                      child: const Text('LIVE', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white)),
                    ),
                ]),
              ),
            ),
          ),
          if (_live)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: AnimatedOpacity(
                opacity: _overlay ? 1 : 0,
                duration: const Duration(milliseconds: 250),
                child: IgnorePointer(
                  ignoring: !_overlay,
                  child: SafeArea(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(20, 32, 20, 16),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Colors.black87, Colors.transparent]),
                      ),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        if (now != null) ...[
                          Text('On now ${_fmt(now.start)}${now.end != null ? ' – ${_fmt(now.end)}' : ''}',
                              style: const TextStyle(color: Color(0xFFC9D1DC), fontSize: 13)),
                          const SizedBox(height: 4),
                          Text(now.title, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
                          if (_epg.length > 1)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text('Next ${_fmt(_epg[1].start)} · ${_epg[1].title}', style: const TextStyle(color: Color(0xFFC9D1DC))),
                            ),
                          const SizedBox(height: 14),
                        ],
                        Row(children: [
                          Expanded(child: _BigButton(icon: Icons.skip_previous, label: 'Previous', onTap: () => _zap(-1))),
                          const SizedBox(width: 10),
                          Expanded(child: _BigButton(icon: Icons.refresh, label: 'Reload', onTap: _open)),
                          const SizedBox(width: 10),
                          Expanded(child: _BigButton(icon: Icons.skip_next, label: 'Next', onTap: () => _zap(1))),
                        ]),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

class _BigButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _BigButton({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return FilledButton.tonalIcon(
      onPressed: onTap,
      icon: Icon(icon),
      label: Text(label),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 52),
        backgroundColor: const Color(0x24FFFFFF),
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }
}
