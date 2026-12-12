import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../config.dart';
import '../main.dart' show TvCanvas;
import '../models.dart';
import '../portal.dart';
import '../storage.dart';
import '../subtitles.dart';
import '../theme.dart';

/// One movie or episode to play, and (for shows) how to get the next one.
class VodNext {
  final String title;
  final Future<String> Function() resolve;
  final String resumeKey;
  final VoidCallback? onStart;
  final void Function(Duration pos, Duration dur)? onProgress;
  final Future<VodNext?> Function()? next;
  const VodNext({required this.title, required this.resolve, this.resumeKey = '', this.onStart, this.onProgress, this.next});
}

/// Picture size named like YouTube, by width so wide movies (3840×1608) read as 4K.
String resolutionName(int w, int h) {
  if (w <= 0 && h <= 0) return '';
  if (w >= 3800 || h >= 2100) return '4K';
  if (w >= 2500 || h >= 1400) return '1440p';
  if (w >= 1900 || h >= 1000) return '1080p';
  if (w >= 1260 || h >= 700) return '720p';
  if (w >= 840 || h >= 470) return '480p';
  return '${h > 0 ? h : (w * 9 / 16).round()}p';
}

class PlayerScreen extends StatefulWidget {
  final List<Channel>? channels;
  final int index;
  final String title;
  final Future<String> Function()? resolve;
  final String resumeKey;
  final VodNext? entry;

  /// When given, full screen keeps using this already-playing player
  /// (no second connection to the provider).
  final Player? player;
  final VideoController? controller;

  /// Live TV: up / down (or the on-screen buttons) change channel.
  /// Closing returns the channel index that was last watched.
  const PlayerScreen.live({super.key, required List<Channel> this.channels, required this.index, this.player, this.controller})
      : title = '',
        resolve = null,
        resumeKey = '',
        entry = null;

  /// A movie, an episode, or a downloaded file. [resumeKey]: picks up where you stopped.
  const PlayerScreen.vod({super.key, required this.title, required Future<String> Function() this.resolve, this.resumeKey = ''})
      : channels = null,
        index = 0,
        player = null,
        controller = null,
        entry = null;

  /// An episode that knows the next one (plays it after a countdown).
  PlayerScreen.next({super.key, required VodNext this.entry})
      : title = entry.title,
        resolve = entry.resolve,
        resumeKey = entry.resumeKey,
        channels = null,
        index = 0,
        player = null,
        controller = null;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final bool _ownsPlayer = widget.player == null;
  late final Player _player = widget.player ?? Player(configuration: PlayerConfiguration(bufferSize: 64 * 1024 * 1024));
  late final VideoController _video = widget.controller ?? VideoController(_player);
  final FocusNode _focus = FocusNode();
  final List<StreamSubscription<dynamic>> _subs = [];

  late int _idx = widget.index;
  bool _loading = true;
  String _error = '';
  String _details = '';
  String _lastUrl = '';
  bool _overlay = true;
  Timer? _hide;
  Timer? _watchdog;
  List<EpgItem> _epg = const [];
  int _openSeq = 0;
  DateTime _lastSave = DateTime.fromMillisecondsSinceEpoch(0);
  int _w = 0, _h = 0;
  List<VideoTrack> _qualities = const [];
  VodNext? _upNext;
  int _countdown = 0;
  Timer? _nextTimer;

  bool get _live => widget.channels != null;
  Channel? get _ch => _live ? widget.channels![_idx] : null;

  bool _rotated = false;
  static bool get _touch => !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void initState() {
    super.initState();
    TvCanvas.playerOpened();
    if (_touch) {
      // Full screen; turn the phone or tablet whichever way you like.
      _rotated = true;
      SystemChrome.setPreferredOrientations(const []);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    _subs.add(_player.stream.error.listen((e) {
      if (!mounted || e.isEmpty) return;
      _details = e;
      setState(() {
        _error = _live ? "This channel isn't playing right now. Try again or pick another." : "This video isn't playing.";
        _loading = false;
      });
    }));
    _subs.add(_player.stream.buffering.listen((b) {
      if (mounted && !b && _loading && _player.state.playing) _playingNow();
    }));
    _subs.add(_player.stream.playing.listen((p) {
      if (mounted && p && _loading) _playingNow();
    }));
    _subs.add(_player.stream.position.listen((d) {
      if (mounted && _loading && d > Duration.zero) _playingNow();
      if (!_live && widget.resumeKey.isNotEmpty && DateTime.now().difference(_lastSave).inSeconds >= 5) {
        _lastSave = DateTime.now();
        final dur = _player.state.duration;
        Storage.savePosition(widget.resumeKey, d, dur);
        widget.entry?.onProgress?.call(d, dur);
      }
    }));
    _subs.add(_player.stream.width.listen((w) {
      if (mounted) setState(() => _w = w ?? 0);
    }));
    _subs.add(_player.stream.height.listen((h) {
      if (mounted) setState(() => _h = h ?? 0);
    }));
    _subs.add(_player.stream.tracks.listen((t) {
      final q = t.video.where((v) => v.id != 'auto' && v.id != 'no').toList();
      if (mounted) setState(() => _qualities = q);
    }));
    _subs.add(_player.stream.completed.listen((done) {
      if (!done || _live || !mounted) return;
      if (widget.resumeKey.isNotEmpty) Storage.savePosition(widget.resumeKey, Duration.zero, Duration.zero);
      final dur = _player.state.duration;
      widget.entry?.onProgress?.call(dur, dur);
      _startNext();
    }));
    if (widget.player != null && _live) {
      // Already playing in the preview box: just carry on.
      _loading = !_player.state.playing;
      if (_loading) _startWatchdog();
      Portal.instance.shortEpg(_ch!).then((e) {
        if (mounted) setState(() => _epg = e);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _showOverlay());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _open());
    }
  }

  void _playingNow() {
    _watchdog?.cancel();
    setState(() {
      _loading = false;
      _error = '';
    });
  }

  void _startWatchdog() {
    _watchdog?.cancel();
    final seq = _openSeq;
    _watchdog = Timer(const Duration(seconds: 20), () {
      if (!mounted || seq != _openSeq || !_loading) return;
      setState(() {
        _loading = false;
        _error = _live
            ? "This channel is taking too long to start. Your provider may allow only one screen at a time, or the channel may be down."
            : "This video is taking too long to start. Your provider may not allow it right now, or it may allow only one screen at a time.";
      });
    });
  }

  Future<void> _open() async {
    final seq = ++_openSeq;
    setState(() {
      _loading = true;
      _error = '';
      _details = '';
      _epg = const [];
    });
    _showOverlay();
    _startWatchdog();
    try {
      final url = _live ? await Portal.instance.liveUrl(_ch!) : await widget.resolve!();
      if (seq != _openSeq || !mounted) return;
      _lastUrl = url;
      final isFile = !url.startsWith('http') && !url.startsWith('rtmp') && !url.startsWith('rtsp');
      widget.entry?.onStart?.call();
      await _player.open(Media(url, httpHeaders: isFile ? const {} : Portal.instance.streamHeaders));
      // Pick up where you stopped.
      final at = !_live && widget.resumeKey.isNotEmpty ? Storage.position(widget.resumeKey) : 0;
      if (at > 0) {
        var tries = 0;
        while (mounted && seq == _openSeq && _player.state.duration == Duration.zero && tries++ < 60) {
          await Future.delayed(const Duration(milliseconds: 250));
        }
        if (mounted && seq == _openSeq) {
          final dur = _player.state.duration.inSeconds;
          if (dur == 0 || at < dur - 45) {
            await _player.seek(Duration(seconds: at));
            if (mounted) toast(context, 'Picking up at ${_mmss(at)}');
          }
        }
      }
      if (_live) {
        Storage.setLastChannel(_ch!.id);
        Storage.setLastChannelName('${_ch!.number > 0 ? '${_ch!.number} · ' : ''}${_ch!.name}');
        Portal.instance.shortEpg(_ch!).then((e) {
          if (mounted && seq == _openSeq) setState(() => _epg = e);
        });
      }
    } catch (e) {
      if (!mounted || seq != _openSeq) return;
      _watchdog?.cancel();
      setState(() {
        _error = e is PortalException ? e.message : "Couldn't start this video.";
        _details = '$e';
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

  void _close() => Navigator.of(context).maybePop(_live ? _idx : null);

  Widget _barLabel(IconData icon, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, color: Colors.white, size: 22),
        const SizedBox(width: 6),
        Text(text, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
        const SizedBox(width: 10),
      ]);

  static String _rateLabel(double r) => r == r.roundToDouble() ? '${r.round()}x' : '${r}x';

  Future<void> _pickSpeed() async {
    final cur = _player.state.rate;
    final id = await showFolderPicker(context, title: 'PLAYBACK SPEED', selected: '$cur', folders: [
      for (final r in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]) ('$r', r == 1.0 ? '1x (normal)' : _rateLabel(r)),
    ]);
    if (id == null || !mounted) return;
    await _player.setRate(double.parse(id));
    if (mounted) setState(() {});
  }

  /// Next episode right away (button), instead of waiting for the end.
  Future<void> _nextNow() async {
    final f = widget.entry?.next;
    if (f == null) return;
    final n = await f();
    if (n == null || !mounted) {
      if (mounted) toast(context, 'This is the last episode.');
      return;
    }
    _upNext = n;
    _playNext();
  }

  /// Audio languages and subtitles in the stream, plus subtitles found online.
  Future<void> _audioAndSubtitles() async {
    final t = _player.state.tracks;
    final audio = t.audio.where((a) => a.id != 'auto' && a.id != 'no').toList();
    final subs = t.subtitle.where((a) => a.id != 'auto' && a.id != 'no').toList();
    final curA = _player.state.track.audio.id, curS = _player.state.track.subtitle.id;
    String name(String? title, String? lang, int i, String kind) {
      final parts = [if ((lang ?? '').isNotEmpty) lang!.toUpperCase(), if ((title ?? '').isNotEmpty) title!];
      return parts.isEmpty ? '$kind ${i + 1}' : parts.join(' · ');
    }

    final id = await showFolderPicker(context, title: 'AUDIO & SUBTITLES', selected: 's:$curS', folders: [
      for (var i = 0; i < audio.length; i++) ('a:${audio[i].id}', '${audio[i].id == curA ? '✓ ' : ''}Audio: ${name(audio[i].title, audio[i].language, i, 'Track')}'),
      ('s:no', '${curS == 'no' || curS == 'auto' ? '✓ ' : ''}Subtitles: Off'),
      for (var i = 0; i < subs.length; i++) ('s:${subs[i].id}', '${subs[i].id == curS ? '✓ ' : ''}Subtitles: ${name(subs[i].title, subs[i].language, i, 'Subtitles')}'),
      ('online', '🔍 Find subtitles online…'),
    ]);
    if (id == null || !mounted) return;
    if (id == 'online') return _findOnline();
    if (id.startsWith('a:')) {
      await _player.setAudioTrack(audio.firstWhere((a) => a.id == id.substring(2)));
    } else if (id == 's:no') {
      await _player.setSubtitleTrack(SubtitleTrack.no());
    } else {
      await _player.setSubtitleTrack(subs.firstWhere((a) => a.id == id.substring(2)));
    }
  }

  Future<void> _findOnline() async {
    if (!OnlineSubtitles.ready) {
      toast(context, 'To find subtitles online, add a free OpenSubtitles API key in Settings → Subtitles.');
      return;
    }
    toast(context, 'Looking for subtitles…');
    List<SubResult> found;
    try {
      found = await OnlineSubtitles.search(widget.title);
    } catch (e) {
      if (mounted) toast(context, '$e'.replaceFirst('Exception: ', ''));
      return;
    }
    if (!mounted) return;
    if (found.isEmpty) {
      toast(context, 'No subtitles found for "${OnlineSubtitles.parse(widget.title).name}".');
      return;
    }
    final id = await showFolderPicker(context, title: 'SUBTITLES ONLINE', folders: [
      for (final r in found.take(30)) (r.fileId, '${r.language.toUpperCase()} · ${r.name}'),
    ]);
    if (id == null || !mounted) return;
    try {
      final text = await OnlineSubtitles.download(id);
      final r = found.firstWhere((x) => x.fileId == id);
      await _player.setSubtitleTrack(SubtitleTrack.data(text, title: r.name, language: r.language));
      if (mounted) toast(context, 'Subtitles on. If they\'re early or late, try another one from the list.');
    } catch (e) {
      if (mounted) toast(context, '$e'.replaceFirst('Exception: ', ''));
    }
  }

  void _skip(int seconds) {
    final d = _player.state.duration;
    var to = _player.state.position + Duration(seconds: seconds);
    if (to < Duration.zero) to = Duration.zero;
    if (d > Duration.zero && to > d) to = d;
    _player.seek(to);
  }

  static String _mmss(int t) {
    final h = t ~/ 3600, m = (t ~/ 60) % 60, x = t % 60;
    return '${h > 0 ? '$h:${m.toString().padLeft(2, '0')}' : '$m'}:${x.toString().padLeft(2, '0')}';
  }

  // Next episode in 10 seconds, unless they say no.
  Future<void> _startNext() async {
    final f = widget.entry?.next;
    if (f == null) return;
    final n = await f();
    if (n == null || !mounted) return;
    setState(() {
      _upNext = n;
      _countdown = 10;
    });
    _nextTimer?.cancel();
    _nextTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_countdown <= 1) {
        t.cancel();
        _playNext();
      } else {
        setState(() => _countdown--);
      }
    });
  }

  void _playNext() {
    final n = _upNext;
    _nextTimer?.cancel();
    if (n == null || !mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => PlayerScreen.next(entry: n)));
  }

  void _cancelNext() {
    _nextTimer?.cancel();
    setState(() => _upNext = null);
  }

  /// What the Quality button says: Auto, or the quality you picked.
  String get _qualityLabel {
    final t = _player.state.track.video;
    if (t.id == 'auto' || t.id == 'no' || _qualities.length < 2) return 'Auto';
    return _trackName(t, _qualities.indexOf(t));
  }

  String _trackName(VideoTrack t, int i) {
    final title = t.title ?? '';
    return title.isNotEmpty ? title : 'Quality ${i + 1}';
  }

  /// Pick the quality: Auto, or any version your provider sends.
  Future<void> _pickQuality() async {
    _hide?.cancel();
    final now = resolutionName(_w, _h);
    final cur = _player.state.track.video.id;
    final id = await showFolderPicker(context, title: 'VIDEO QUALITY', selected: _qualities.length < 2 || cur == 'auto' ? 'auto' : cur, folders: [
      ('auto', 'Auto${now.isNotEmpty ? ' (now $now)' : ''}'),
      if (_qualities.length > 1)
        for (var i = 0; i < _qualities.length; i++) (_qualities[i].id, _trackName(_qualities[i], i))
      else if (now.isNotEmpty)
        ('__only', '$now · the only quality your provider sends for this'),
    ]);
    if (mounted) _showOverlay();
    if (id == null || id == '__only' || !mounted) return;
    await _player.setVideoTrack(id == 'auto' ? VideoTrack.auto() : _qualities.firstWhere((q) => q.id == id));
    if (mounted) setState(() {});
  }

  void _showOverlay() {
    _hide?.cancel();
    if (!_overlay) setState(() => _overlay = true);
    _hide = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _overlay = false);
    });
  }

  String get _detailText {
    var host = '';
    try {
      host = Uri.parse(_lastUrl).host;
    } catch (_) {}
    final parts = <String>[
      if (host.isNotEmpty) 'Server: $host',
      if (_lastUrl.isNotEmpty) 'Type: ${_lastUrl.split('?').first.split('.').last}',
      if (_details.isNotEmpty) _details,
    ];
    return parts.join('\n');
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.backspace || k == LogicalKeyboardKey.browserBack) {
      _close();
      return KeyEventResult.handled;
    }
    if (!_live) {
      _showOverlay();
      return KeyEventResult.ignored;
    }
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
    _showOverlay();
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    TvCanvas.playerClosed();
    _hide?.cancel();
    _watchdog?.cancel();
    _nextTimer?.cancel();
    // Back to normal, unless the next episode's player takes over (it rotates again).
    if (_rotated && _upNext == null) {
      SystemChrome.setPreferredOrientations(const []);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    if (!_live && widget.resumeKey.isNotEmpty && _player.state.position > Duration.zero && _upNext == null) {
      Storage.savePosition(widget.resumeKey, _player.state.position, _player.state.duration);
      widget.entry?.onProgress?.call(_player.state.position, _player.state.duration);
    }
    for (final s in _subs) {
      s.cancel();
    }
    _focus.dispose();
    if (_ownsPlayer) _player.dispose();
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
        child: MouseRegion(
          // Moving the mouse brings the controls (and the back button) back.
          onHover: (_) => _showOverlay(),
          // The layers take the whole screen (otherwise the video only gets
          // the height of the top bar).
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _showOverlay(),
            child: SizedBox.expand(child: Stack(children: [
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
                  controls: _live ? NoVideoControls : (_touch ? MaterialVideoControls : AdaptiveVideoControls),
                );
                if (!_live) {
                  if (!_touch) return video;
                  // Phones and tablets: controls show when the video starts, tap to
                  // show / hide, drag the bar to jump, double-tap a side to skip 10s.
                  // Like the Samsung player: back 10s · big play/pause · forward 10s.
                  final theme = MaterialVideoControlsThemeData(
                    visibleOnMount: true,
                    seekOnDoubleTap: true,
                    // Swipe up/down: left side = brightness, right side = volume.
                    brightnessGesture: true,
                    volumeGesture: true,
                    seekBarThumbColor: AppColors.gold,
                    seekBarPositionColor: AppColors.gold,
                    // Laid out like Netflix: back · title · quality on top,
                    // ⟲10 ▶ 10⟳ in the middle, the bar + Speed / Audio & Subtitles / Next Episode below.
                    // Taller bars so the seek bar fits above the time and buttons.
                    buttonBarHeight: 104,
                    displaySeekBar: false,
                    bottomButtonBarMargin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    topButtonBar: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: SizedBox(
                            height: 56,
                            child: Row(children: [
                              MaterialCustomButton(icon: const Icon(Icons.arrow_back), onPressed: _close),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(widget.title, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
                              ),
                              const SizedBox(width: 8),
                              MaterialCustomButton(icon: _barLabel(Icons.settings, 'Quality: $_qualityLabel'), onPressed: _pickQuality),
                            ]),
                          ),
                        ),
                      ),
                    ],
                    primaryButtonBar: [
                      const Spacer(flex: 2),
                      MaterialCustomButton(iconSize: 44, icon: const Icon(Icons.replay_10), onPressed: () => _skip(-10)),
                      const Spacer(),
                      MaterialPlayOrPauseButton(iconSize: 72),
                      const Spacer(),
                      MaterialCustomButton(iconSize: 44, icon: const Icon(Icons.forward_10), onPressed: () => _skip(10)),
                      const Spacer(flex: 2),
                    ],
                    // Seek bar on its own line, with the time and buttons under it.
                    bottomButtonBar: [
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            _SeekBar(player: _player),
                            SizedBox(
                              height: 48,
                              child: Row(children: [
                                MaterialPositionIndicator(),
                                const Spacer(),
                                MaterialCustomButton(icon: _barLabel(Icons.speed, 'Speed (${_rateLabel(_player.state.rate)})'), onPressed: _pickSpeed),
                                MaterialCustomButton(icon: _barLabel(Icons.subtitles_outlined, 'Audio & Subtitles'), onPressed: _audioAndSubtitles),
                                if (widget.entry?.next != null) MaterialCustomButton(icon: _barLabel(Icons.skip_next, 'Next Episode'), onPressed: _nextNow),
                              ]),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                  return MaterialVideoControlsTheme(normal: theme, fullscreen: theme, child: video);
                }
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
                  if (_detailText.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SelectableText(_detailText, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                  ],
                  const SizedBox(height: 14),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    OutlinedButton(onPressed: _close, child: const Text('Back')),
                    const SizedBox(width: 10),
                    FilledButton(autofocus: true, onPressed: _open, child: const Text('Try again')),
                  ]),
                ]),
              ),
            ),
          if (_upNext != null)
            Center(
              child: Container(
                margin: const EdgeInsets.all(24),
                padding: const EdgeInsets.all(20),
                constraints: const BoxConstraints(maxWidth: 520),
                decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text('UP NEXT', style: TextStyle(color: AppColors.muted, letterSpacing: 1.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Text(_upNext!.title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text('Starting in $_countdown…', style: const TextStyle(color: AppColors.muted)),
                  const SizedBox(height: 14),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    FilledButton(autofocus: true, onPressed: _playNext, child: const Text('Play now')),
                    const SizedBox(width: 10),
                    OutlinedButton(onPressed: _cancelNext, child: const Text('Cancel')),
                  ]),
                ]),
              ),
            ),
          // Top bar: back + title (TV / computer, and live). Phones and tablets
          // get it inside the touch controls instead.
          if (_live || !_touch)
          AnimatedOpacity(
            opacity: _overlay ? 1 : 0,
            duration: const Duration(milliseconds: 250),
            child: IgnorePointer(
              ignoring: !_overlay,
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
                    onPressed: _close,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: Colors.white)),
                  ),
                  if (!_live)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: TextButton.icon(
                        onPressed: _pickQuality,
                        icon: const Icon(Icons.settings, color: Colors.white, size: 20),
                        label: Text('Quality: $_qualityLabel', style: const TextStyle(color: Colors.white)),
                        style: TextButton.styleFrom(backgroundColor: const Color(0x66000000), minimumSize: const Size(0, 38)),
                      ),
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
        ])),
          ),
        ),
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


/// Gold seek bar that sits above the time and buttons (drag or tap to jump).
class _SeekBar extends StatefulWidget {
  final Player player;
  const _SeekBar({required this.player});
  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  double? _drag; // seconds while the finger is on the bar
  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: widget.player.stream.position,
      initialData: widget.player.state.position,
      builder: (context, snap) {
        final total = widget.player.state.duration.inMilliseconds / 1000.0;
        final pos = (snap.data ?? Duration.zero).inMilliseconds / 1000.0;
        final max = total > 0 ? total : 1.0;
        final value = (_drag ?? pos).clamp(0.0, max).toDouble();
        return SizedBox(
          height: 40,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: AppColors.gold,
              inactiveTrackColor: Colors.white30,
              thumbColor: AppColors.gold,
              overlayColor: AppColors.gold.withAlpha(50),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
            ),
            child: Slider(
              value: value,
              min: 0,
              max: max,
              onChangeStart: (v) => setState(() => _drag = v),
              onChanged: (v) => setState(() => _drag = v),
              onChangeEnd: (v) async {
                await widget.player.seek(Duration(milliseconds: (v * 1000).round()));
                if (mounted) setState(() => _drag = null);
              },
            ),
          ),
        );
      },
    );
  }
}
