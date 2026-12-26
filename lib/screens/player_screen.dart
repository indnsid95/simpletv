import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../cast.dart';
import '../config.dart';
import 'catchup.dart';
import '../engine.dart';
import '../main.dart' show TvCanvas;
import '../models.dart';
import '../players.dart';
import '../portal.dart';
import '../storage.dart';
import '../subtitles.dart';
import '../theme.dart';

/// One movie or episode to play, and (for shows) how to get the next one.

/// Opens the player straight away, with no slide/zoom animation, so the
/// screen behind it never flashes up in a strange size.
/// Android: draw the video straight from the TV's video chip (much smoother
/// for 4K). Settings → Watching → Smooth 4K can switch it off.
VideoControllerConfiguration videoConfig({bool live = false}) => const VideoControllerConfiguration();

/// Android: play with Android's own player (ExoPlayer), the one TV boxes are
/// built and tested for. SimpleTV's other player is the backup.
bool get useAndroidPlayer => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

Route<T> playerRoute<T>(WidgetBuilder builder) => PageRouteBuilder<T>(
      opaque: true,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (context, _, __) => builder(context),
    );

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
  final PlayerEngine? engine;
  final VideoController? controller;

  /// Live TV: up / down (or the on-screen buttons) change channel.
  /// Closing returns the channel index that was last watched.
  const PlayerScreen.live({super.key, required List<Channel> this.channels, required this.index, this.engine, this.controller})
      : title = '',
        resolve = null,
        resumeKey = '',
        entry = null;

  /// A movie, an episode, or a downloaded file. [resumeKey]: picks up where you stopped.
  const PlayerScreen.vod({super.key, required this.title, required Future<String> Function() this.resolve, this.resumeKey = ''})
      : channels = null,
        index = 0,
        engine = null,
        controller = null,
        entry = null;

  /// An episode that knows the next one (plays it after a countdown).
  PlayerScreen.next({super.key, required VodNext this.entry})
      : title = entry.title,
        resolve = entry.resolve,
        resumeKey = entry.resumeKey,
        channels = null,
        index = 0,
        engine = null,
        controller = null;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final bool _ownsPlayer = widget.engine == null;
  /// Android movies & shows play in Android's own player (smooth 4K);
  /// everything else in the mpv player.
  // If Android's player can't play a video on this device, SimpleTV
  // switches to its other player by itself (see _switchToMk).
  // Android (any TV box, Google TV, phone): Android's own player, for live
  // TV and movies alike, like other IPTV apps. Computers: the mpv player.
  late bool _useExo = widget.engine != null ? widget.engine is ExoEngine : useAndroidPlayer;
  late Player? _mk = widget.engine?.mk ?? (_useExo ? null : Player(configuration: PlayerConfiguration(bufferSize: 64 * 1024 * 1024)));
  late VideoController? _video = _useExo ? null : (widget.controller ?? VideoController(_mk!, configuration: videoConfig()));
  late PlayerEngine _eng = widget.engine ?? (_useExo ? ExoEngine() : MkEngine(_mk!));
  final FocusNode _focus = FocusNode();
  final List<StreamSubscription<dynamic>> _subs = [];

  late int _idx = widget.index;
  bool _loading = true;
  String _error = '';
  String _details = '';
  String _lastUrl = '';
  CastSession? _cast; // playing on a Chromecast
  Timer? _castTick;
  bool _overlay = true;
  final FocusNode _playBtn = FocusNode(debugLabel: 'play');
  final FocusNode _seekNode = FocusNode(debugLabel: 'seek');
  final GlobalKey<_SeekBarState> _seekKey = GlobalKey();
  double _dtX = 0;
  String _flash = '';
  Timer? _flashTimer;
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

  /// Listens to the player (again after switching players).
  void _wire() {
    _subs.add(_eng.errorStream.listen((e) {
      if (!mounted || e.isEmpty) return;
      if (_useExo && _ownsPlayer) {
        if (_everPlayed && _exoRetries < 2) {
          // It was playing (e.g. a jump far ahead timed out): open the
          // video again at the same spot with a fresh link.
          _exoRetries++;
          _resumeAt = _eng.position.inSeconds > 0 ? _eng.position.inSeconds : _lastPosSec;
          _open();
          return;
        }
        // Never started on this device: try the other player.
        if (!_everPlayed) {
          _fallBack();
          return;
        }
      }
      _details = e;
      setState(() {
        _error = _live ? "This channel isn't playing right now. Try again or pick another." : "This video isn't playing.";
        _loading = false;
      });
    }));
    _subs.add(_eng.bufferingStream.listen((b) {
      if (mounted && !b && _loading && _eng.playing) _playingNow();
    }));
    _subs.add(_eng.playingStream.listen((p) {
      if (mounted && p && _loading) _playingNow();
    }));
    _subs.add(_eng.positionStream.listen((d) {
      if (d.inSeconds > 0) _lastPosSec = d.inSeconds;
      if (mounted && _loading && d > Duration.zero) _playingNow();
      if (!_live && widget.resumeKey.isNotEmpty && DateTime.now().difference(_lastSave).inSeconds >= 5) {
        _lastSave = DateTime.now();
        final dur = _eng.duration;
        Storage.savePosition(widget.resumeKey, d, dur);
        widget.entry?.onProgress?.call(d, dur);
      }
    }));
    final mk = _mk;
    if (mk != null) {
      _subs.add(mk.stream.width.listen((w) {
        if (mounted) setState(() => _w = w ?? 0);
      }));
      _subs.add(mk.stream.height.listen((h) {
        if (mounted) setState(() => _h = h ?? 0);
      }));
      _subs.add(mk.stream.tracks.listen((t) {
        final q = t.video.where((v) => v.id != 'auto' && v.id != 'no').toList();
        if (mounted) setState(() => _qualities = q);
      }));
    }
    _subs.add(_eng.completedStream.listen((done) {
      if (!done || _live || !mounted) return;
      if (widget.resumeKey.isNotEmpty) Storage.savePosition(widget.resumeKey, Duration.zero, Duration.zero);
      final dur = _eng.duration;
      widget.entry?.onProgress?.call(dur, dur);
      _startNext();
    }));
  }

  bool _fellBack = false;
  bool _everPlayed = false;
  int _exoRetries = 0;
  int _resumeAt = 0; // seconds, after a retry
  int _lastPosSec = 0;
  Future<void> _fallBack() async {
    if (_fellBack || !_useExo) return;
    _fellBack = true;
    await _switchToMk();
    if (mounted) _open();
  }

  Future<void> _switchToMk() async {
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    final old = _eng;
    Players.removeEngine(old);
    final mk = Player(configuration: PlayerConfiguration(bufferSize: 64 * 1024 * 1024));
    _useExo = false;
    _mk = mk;
    _video = VideoController(mk, configuration: videoConfig());
    _eng = MkEngine(mk);
    Players.addEngine(_eng);
    _wire();
    if (mounted) setState(() {});
    try {
      await old.dispose();
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    if (_ownsPlayer) Players.addEngine(_eng);
    if (_ownsPlayer && _live && _mk != null) Players.tuneForLive(_mk!);
    TvCanvas.playerOpened();
    if (_touch) {
      // Full screen; turn the phone or tablet whichever way you like.
      _rotated = true;
      SystemChrome.setPreferredOrientations(const []);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    _wire();
    if (widget.engine != null && _live) {
      // Already playing in the preview box: just carry on.
      _loading = !_eng.playing;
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
    _everPlayed = true;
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
      await _eng.open(url, isFile ? const {} : Portal.instance.streamHeaders);
      // No subtitles in SimpleTV.
      try {
        await _mk?.setSubtitleTrack(SubtitleTrack.no());
      } catch (_) {}
      if (_audioDelay != 0) _setAudioDelay(_audioDelay);
      // Pick up where you stopped.
      var at = !_live && widget.resumeKey.isNotEmpty ? Storage.position(widget.resumeKey) : 0;
      if (_resumeAt > 0 && !_live) {
        at = _resumeAt;
        _resumeAt = 0;
      }
      if (at > 0) {
        var tries = 0;
        while (mounted && seq == _openSeq && _eng.duration == Duration.zero && tries++ < 60) {
          await Future.delayed(const Duration(milliseconds: 250));
        }
        if (mounted && seq == _openSeq) {
          final dur = _eng.duration.inSeconds;
          if (dur == 0 || at < dur - 45) {
            await _eng.seek(Duration(seconds: at));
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
      if (_useExo && _ownsPlayer && e is! PortalException) {
        _fallBack();
        return;
      }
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

  bool _released = false;
  void _close() {
    // Put the TV-size layout back right away (no flash of the old screen).
    if (!_released) {
      _released = true;
      final v = TvCanvas.players.value;
      TvCanvas.players.value = v > 0 ? v - 1 : 0;
    }
    Navigator.of(context).maybePop(_live ? _idx : null);
  }

  Widget _barLabel(IconData icon, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, color: Colors.white, size: 22),
        const SizedBox(width: 6),
        Text(text, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
        const SizedBox(width: 10),
      ]);

  static String _rateLabel(double r) => r == r.roundToDouble() ? '${r.round()}x' : '${r}x';

  Future<void> _pickSpeed() async {
    final cur = _eng.rate;
    final id = await showFolderPicker(context, title: 'PLAYBACK SPEED', selected: '$cur', folders: [
      for (final r in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]) ('$r', r == 1.0 ? '1x (normal)' : _rateLabel(r)),
    ]);
    if (id == null || !mounted) return;
    await _eng.setRate(double.parse(id));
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

  /// Sound offset in seconds (+ = sound later). Kept for the whole session:
  /// a soundbar or TV usually needs the same fix for every video.
  static double _audioDelay = 0;

  Future<void> _setAudioDelay(double v) async {
    _audioDelay = double.parse(v.toStringAsFixed(1));
    try {
      final mk = _mk;
      if (mk != null) await (mk.platform as dynamic).setProperty('audio-delay', _audioDelay.toString());
    } catch (_) {}
  }

  /// Audio: language (when there's more than one) and sound sync.
  Future<void> _audioAndSubtitles() async {
    final mk = _mk;
    if (mk == null) return;
    final audio = mk.state.tracks.audio.where((a) => a.id != 'auto' && a.id != 'no').toList();
    final curA = mk.state.track.audio.id;
    String name(String? title, String? lang, int i) {
      final parts = [if ((lang ?? '').isNotEmpty) lang!.toUpperCase(), if ((title ?? '').isNotEmpty) title!];
      return parts.isEmpty ? 'Track ${i + 1}' : parts.join(' · ');
    }

    String d(double v) => v == 0 ? 'in step' : (v > 0 ? '+${v.toStringAsFixed(1)} s' : '${v.toStringAsFixed(1)} s');
    final id = await showFolderPicker(context, title: 'AUDIO', selected: 'sync', folders: [
      ('sync', 'Sound sync: ${d(_audioDelay)}'),
      ('later', '   Sound comes too early → make it 0.1 s later'),
      ('earlier', '   Sound comes too late → make it 0.1 s earlier'),
      if (_audioDelay != 0) ('reset', '   Back to normal'),
      if (audio.length > 1)
        for (var i = 0; i < audio.length; i++) ('a:${audio[i].id}', '${audio[i].id == curA ? '✓ ' : ''}Language: ${name(audio[i].title, audio[i].language, i)}'),
    ]);
    if (id == null || !mounted) return;
    if (id == 'later' || id == 'earlier' || id == 'reset') {
      await _setAudioDelay(id == 'reset' ? 0 : _audioDelay + (id == 'later' ? 0.1 : -0.1));
      if (mounted) {
        _say2('Sound sync: ${d(_audioDelay)}');
        _audioAndSubtitles(); // stay in the menu to fine-tune
      }
      return;
    }
    if (id.startsWith('a:')) {
      await mk.setAudioTrack(audio.firstWhere((a) => a.id == id.substring(2)));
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
      await _mk?.setSubtitleTrack(SubtitleTrack.data(text, title: r.name, language: r.language));
      if (mounted) toast(context, 'Subtitles on. If they\'re early or late, try another one from the list.');
    } catch (e) {
      if (mounted) toast(context, '$e'.replaceFirst('Exception: ', ''));
    }
  }

  void _skip(int seconds) {
    final d = _eng.duration;
    var to = _eng.position + Duration(seconds: seconds);
    if (to < Duration.zero) to = Duration.zero;
    if (d > Duration.zero && to > d) to = d;
    _eng.seek(to);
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
    Navigator.of(context).pushReplacement(playerRoute((_) => PlayerScreen.next(entry: n)));
  }

  void _cancelNext() {
    _nextTimer?.cancel();
    setState(() => _upNext = null);
  }

  /// What the Quality button says: Auto, or the quality you picked.
  String get _qualityLabel {
    final mk = _mk;
    if (mk == null) return 'Auto';
    final t = mk.state.track.video;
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
    final mk = _mk;
    if (mk == null) return;
    final cur = mk.state.track.video.id;
    final id = await showFolderPicker(context, title: 'VIDEO QUALITY', selected: _qualities.length < 2 || cur == 'auto' ? 'auto' : cur, folders: [
      ('auto', 'Auto${now.isNotEmpty ? ' (now $now)' : ''}'),
      if (_qualities.length > 1)
        for (var i = 0; i < _qualities.length; i++) (_qualities[i].id, _trackName(_qualities[i], i))
      else if (now.isNotEmpty)
        ('__only', '$now · the only quality your provider sends for this'),
    ]);
    if (mounted) _showOverlay();
    if (id == null || id == '__only' || !mounted) return;
    await mk.setVideoTrack(id == 'auto' ? VideoTrack.auto() : _qualities.firstWhere((q) => q.id == id));
    if (mounted) setState(() {});
  }

  void _showOverlay() {
    _hide?.cancel();
    final wasHidden = !_overlay;
    if (!_overlay) setState(() => _overlay = true);
    // TV remote: the bar opens with Play/Pause picked, so OK pauses and
    // left / right go through the other buttons.
    if (wasHidden && !_live && _touch && FocusManager.instance.highlightMode == FocusHighlightMode.traditional) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _overlay) _playBtn.requestFocus();
      });
    }
    _hide = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      // Movies stay with the bar showing while paused.
      if (!_live && _touch && !_eng.playing && _error.isEmpty) {
        _showOverlay();
        return;
      }
      _hideBar();
    });
  }

  /// TV remote on movies & shows.
  KeyEventResult _vodKey(LogicalKeyboardKey k) {
    final ok = k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.space;
    final left = k == LogicalKeyboardKey.arrowLeft, right = k == LogicalKeyboardKey.arrowRight;
    final upDown = k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown;
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.backspace || k == LogicalKeyboardKey.browserBack) {
      // Back: first hides the bar, then leaves the video.
      if (_overlay && _error.isEmpty && _upNext == null) {
        _hideBar();
      } else {
        _close();
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPlayPause || k == LogicalKeyboardKey.mediaPlay || k == LogicalKeyboardKey.mediaPause) {
      _eng.playOrPause();
      _showOverlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaRewind || k == LogicalKeyboardKey.mediaFastForward) {
      final back = k == LogicalKeyboardKey.mediaRewind;
      _skip(back ? -10 : 10);
      _say2(back ? '−10 s' : '+10 s');
      _showOverlay();
      return KeyEventResult.handled;
    }
    // Bar hidden (or nothing in it picked yet): OK = play / pause,
    // left / right = jump 10 s. Then the bar opens on Play/Pause.
    final onVideo = !_overlay || _focus.hasPrimaryFocus;
    if (onVideo && (left || right)) {
      // Left / right: open the bar on the seek bar and move the marker;
      // it jumps there once you stop pressing.
      _showOverlay();
      _hide?.cancel();
      _hide = Timer(const Duration(seconds: 8), _hideBar);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _seekNode.requestFocus();
        _seekKey.currentState?.nudge(left ? -1 : 1);
      });
      return KeyEventResult.handled;
    }
    if (onVideo && (ok || upDown)) {
      if (ok) _eng.playOrPause();
      if (_overlay) {
        _showOverlay();
        _playBtn.requestFocus();
      } else {
        _showOverlay();
      }
      return KeyEventResult.handled;
    }
    // Bar open: arrows move between its buttons, OK presses the one picked.
    _showOverlay();
    return KeyEventResult.ignored;
  }

  void _hideBar() {
    _hide?.cancel();
    if (_overlay) setState(() => _overlay = false);
    if (!_focus.hasPrimaryFocus) _focus.requestFocus();
  }

  void _say2(String text) {
    _flashTimer?.cancel();
    setState(() => _flash = text);
    _flashTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _flash = '');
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
    final k = e.logicalKey;
    // Swallow the Back release too (Android would go back a second screen).
    if (e is! KeyDownEvent && (isBackKey(k) || k == LogicalKeyboardKey.backspace)) return KeyEventResult.handled;
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (!_live && _touch) return _vodKey(k);
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.backspace || k == LogicalKeyboardKey.browserBack) {
      _close();
      return KeyEventResult.handled;
    }
    if (!_live) {
      _showOverlay();
      return KeyEventResult.ignored;
    }
    // Live channel with recordings: Left = go back in time (catch up list).
    if (k == LogicalKeyboardKey.arrowLeft && _focus.hasPrimaryFocus && (_ch?.archiveDays ?? 0) > 0) {
      openCatchup(context, _ch!, stopLive: () => _eng.stop(), resumeLive: () {
        if (mounted) _open();
      });
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.channelUp || k == LogicalKeyboardKey.pageUp) {
      _zap(-1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.pageDown) {
      _zap(1);
      return KeyEventResult.handled;
    }
    // OK while watching full screen: back to the channel list
    // (the channel keeps playing in the small box there).
    if (_focus.hasPrimaryFocus && (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter)) {
      _close();
      return KeyEventResult.handled;
    }
    _showOverlay();
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    if (!_released) TvCanvas.playerClosed();
    _castTick?.cancel();
    final cast = _cast;
    if (cast != null) {
      // Leaving the player keeps the TV playing; remember where it was.
      if (!_live && widget.resumeKey.isNotEmpty && cast.state.value.duration > 0) {
        final d = Duration(seconds: cast.state.value.duration.round());
        Storage.savePosition(widget.resumeKey, Duration(seconds: cast.position.round()), d);
        widget.entry?.onProgress?.call(Duration(seconds: cast.position.round()), d);
      }
      cast.state.removeListener(_castChanged);
      cast.close(stopTv: false);
    }
    _hide?.cancel();
    _watchdog?.cancel();
    _nextTimer?.cancel();
    // Back to normal, unless the next episode's player takes over (it rotates again).
    if (_rotated && _upNext == null) {
      SystemChrome.setPreferredOrientations(const []);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    if (cast == null && !_live && widget.resumeKey.isNotEmpty && _eng.position > Duration.zero && _upNext == null) {
      Storage.savePosition(widget.resumeKey, _eng.position, _eng.duration);
      widget.entry?.onProgress?.call(_eng.position, _eng.duration);
    }
    for (final s in _subs) {
      s.cancel();
    }
    _focus.dispose();
    _playBtn.dispose();
    _seekNode.dispose();
    _flashTimer?.cancel();
    if (_ownsPlayer) {
      Players.removeEngine(_eng);
      _eng.dispose();
    }
    super.dispose();
  }

  // ---------- Chromecast ----------

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 4)));
  }

  Future<void> _startCast() async {
    final d = await pickCastDevice(context);
    if (d == null || !mounted) return;
    final at = _eng.position.inMilliseconds / 1000.0;
    _say('Connecting to ${d.name}…');
    CastSession? s;
    try {
      s = await CastSession.connect(d);
      // A fresh link (some providers only allow each link once).
      var url = _lastUrl;
      try {
        url = _live ? await Portal.instance.liveUrl(_ch!) : await widget.resolve!();
      } catch (_) {}
      if (!url.startsWith('http')) {
        s.close();
        _say("Downloaded videos can't be cast. Play it from the provider instead.");
        return;
      }
      if (!mounted) {
        s.close();
        return;
      }
      final title = _live ? '${_ch!.number} · ${_ch!.name}' : widget.title;
      await _eng.pause();
      s.load(url, title: title, live: _live, startAt: at);
      s.state.addListener(_castChanged);
      _castTick?.cancel();
      _castTick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
      setState(() => _cast = s);
    } catch (e) {
      s?.close(stopTv: false);
      _say(e is Exception ? e.toString().replaceFirst('Exception: ', '') : "Couldn't connect to ${d.name}.");
    }
  }

  void _castChanged() {
    final s = _cast;
    if (s == null || !mounted) return;
    if (s.state.value.player == 'STOPPED') {
      final msg = s.state.value.error;
      _stopCast(stopTv: false);
      if (msg.isNotEmpty) _say(msg);
      return;
    }
    setState(() {});
  }

  /// Back to playing on this device, from where the TV was.
  Future<void> _stopCast({bool stopTv = true}) async {
    final s = _cast;
    if (s == null) return;
    final pos = s.position;
    s.state.removeListener(_castChanged);
    s.close(stopTv: stopTv);
    _castTick?.cancel();
    setState(() => _cast = null);
    if (_live) {
      _open();
    } else {
      if (pos > 1) await _eng.seek(Duration(milliseconds: (pos * 1000).round()));
      await _eng.play();
    }
  }

  String _hms(double secs) {
    final t = secs.round();
    final h = t ~/ 3600, m = (t % 3600) ~/ 60, s = t % 60;
    final mm = m.toString().padLeft(2, '0'), ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }

  Widget _castPanel(String title) {
    final s = _cast!;
    final st = s.state.value;
    final pos = s.position;
    final status = st.error.isNotEmpty
        ? st.error
        : switch (st.player) {
            'LOADING' || 'BUFFERING' => 'Loading on the TV…',
            'PAUSED' => 'Paused',
            'FINISHED' => 'Finished',
            'IDLE' => 'Waiting for the TV…',
            _ => 'Playing on the TV',
          };
    final btn = TextStyle(color: Colors.white, fontSize: 15);
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(children: [
          Row(children: [
            IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: _close),
            Expanded(
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: Colors.white)),
            ),
            const SizedBox(width: 48),
          ]),
          const Spacer(),
          const Icon(Icons.cast_connected, color: AppColors.gold, size: 72),
          const SizedBox(height: 12),
          Text('Casting to ${s.device.name}', style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(status, textAlign: TextAlign.center, style: TextStyle(color: st.error.isNotEmpty ? Colors.orangeAccent : AppColors.muted)),
          ),
          const SizedBox(height: 24),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (!_live)
              IconButton(iconSize: 44, color: Colors.white, icon: const Icon(Icons.replay_10), onPressed: () => s.seek(pos - 10)),
            const SizedBox(width: 24),
            IconButton(
              autofocus: true,
              iconSize: 72,
              color: Colors.white,
              icon: Icon(st.player == 'PLAYING' ? Icons.pause_circle_filled : Icons.play_circle_fill),
              onPressed: () => st.player == 'PLAYING' ? s.pause() : s.play(),
            ),
            const SizedBox(width: 24),
            if (!_live)
              IconButton(iconSize: 44, color: Colors.white, icon: const Icon(Icons.forward_10), onPressed: () => s.seek(pos + 10)),
          ]),
          const Spacer(),
          if (!_live && st.duration > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                Text(_hms(pos), style: btn),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: AppColors.gold,
                      inactiveTrackColor: Colors.white30,
                      thumbColor: AppColors.gold,
                    ),
                    child: Slider(
                      value: pos.clamp(0.0, st.duration).toDouble(),
                      max: st.duration,
                      onChanged: (_) {},
                      onChangeEnd: (v) => s.seek(v),
                    ),
                  ),
                ),
                Text(_hms(st.duration), style: btn),
              ]),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: OutlinedButton.icon(
              onPressed: _stopCast,
              icon: const Icon(Icons.cast, color: Colors.white),
              label: Text('Stop casting — watch here', style: btn),
              style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white54), padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14)),
            ),
          ),
        ]),
      ),
    );
  }

  /// True when a TV remote / keyboard is being used (not a touch screen).
  bool get _usingRemote => !_touch || FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  // ---------- movies & shows: one bar along the bottom ----------

  List<Widget> _vodControls() {
    final width = MediaQuery.sizeOf(context).width;
    return [
      // Touch: tap = show / hide the bar, double-tap left / right = 10 s,
      // swipe up / down on the right = volume.
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => _overlay ? _hideBar() : _showOverlay(),
          onDoubleTapDown: (d) => _dtX = d.localPosition.dx,
          onDoubleTap: () {
            if (_dtX < width / 3) {
              _skip(-10);
              _say2('−10 s');
            } else if (_dtX > width * 2 / 3) {
              _skip(10);
              _say2('+10 s');
            } else {
              _eng.playOrPause();
            }
          },
          onVerticalDragUpdate: (d) {
            if (d.localPosition.dx < width / 2) return;
            final v = (_eng.volume - d.delta.dy * 0.4).clamp(0.0, 100.0).toDouble();
            _eng.setVolume(v);
            _say2('Volume ${v.round()}%');
          },
        ),
      ),
      if (_flash.isNotEmpty)
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(12)),
            child: Text(_flash, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700)),
          ),
        ),
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: AnimatedOpacity(
          opacity: _overlay ? 1 : 0,
          duration: const Duration(milliseconds: 250),
          child: IgnorePointer(
            ignoring: !_overlay,
            child: ExcludeFocus(
              excluding: !_overlay,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xF2000000), Color(0xD9000000), Color(0x00000000)],
                    stops: [0, 0.75, 1],
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(16, 36, 16, 10),
                child: SafeArea(
                  top: false,
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    // Title and time
                    Row(children: [
                      _CtlButton(icon: Icons.arrow_back, tooltip: 'Back', onTap: _close),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
                      ),
                      StreamBuilder<Duration>(
                        stream: _eng.positionStream,
                        builder: (context, snap) {
                          final pos = (snap.data ?? _eng.position).inMilliseconds / 1000.0;
                          final dur = _eng.duration.inMilliseconds / 1000.0;
                          return Text(dur > 0 ? '${_hms(pos)} / ${_hms(dur)}' : _hms(pos),
                              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600));
                        },
                      ),
                    ]),
                    // Seek bar: drag it, or with the remote press Up to pick it, then left / right
                    _SeekBar(key: _seekKey, focusNode: _seekNode, player: _eng, onActivity: _showOverlay),
                    // Buttons
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: [
                        StreamBuilder<bool>(
                          stream: _eng.playingStream,
                          initialData: _eng.playing,
                          builder: (context, snap) => _CtlButton(
                            focusNode: _playBtn,
                            big: true,
                            icon: (snap.data ?? false) ? Icons.pause : Icons.play_arrow,
                            tooltip: 'Play / Pause',
                            onTap: () => _eng.playOrPause(),
                          ),
                        ),
                        const SizedBox(width: 18),
                        if (_mk != null) _CtlButton(icon: Icons.volume_up_outlined, label: 'Audio', onTap: _audioAndSubtitles),
                        if (_mk != null) _CtlButton(icon: Icons.high_quality_outlined, label: 'Quality: $_qualityLabel', onTap: _pickQuality),
                        // Casting: phones and tablets only (not TVs / remotes).
                        if (!_usingRemote) _CtlButton(icon: Icons.cast, label: 'Cast', onTap: _startCast),
                        if (widget.entry?.next != null) _CtlButton(icon: Icons.skip_next, label: 'Next Episode', onTap: _nextNow),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  String _fmt(DateTime? t) => t == null ? '' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final title = _live ? '${_ch!.number} · ${_ch!.name}' : widget.title;
    if (_cast != null) return _castPanel(title);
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
            onPointerDown: (_) {
              if (_live || !_touch) _showOverlay();
            },
            child: SizedBox.expand(child: Stack(children: [
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, box) {
                // Give the video the whole window so it fills the screen.
                final ex = _eng;
                final video = ex is ExoEngine ? ex.view() : Video(
                  controller: _video!,
                  width: box.maxWidth,
                  height: box.maxHeight,
                  fit: BoxFit.contain,
                  alignment: Alignment.center,
                  fill: Colors.black,
                  controls: _live || _touch ? NoVideoControls : AdaptiveVideoControls,
                );
                // Movies & shows: our own bottom bar (below), on phones, tablets and TVs.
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
                  if (!_usingRemote)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: TextButton.icon(
                      onPressed: _startCast,
                      icon: const Icon(Icons.cast, color: Colors.white, size: 20),
                      label: const Text('Cast', style: TextStyle(color: Colors.white)),
                      style: TextButton.styleFrom(backgroundColor: const Color(0x66000000), minimumSize: const Size(0, 38)),
                    ),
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
          if (!_live && _touch) ..._vodControls(),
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
                        // Phones / tablets only: on a TV the remote's up / down / OK do this.
                        if (!_usingRemote)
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
  final PlayerEngine player;
  final VoidCallback? onActivity; // keeps the bar on screen while seeking
  final FocusNode? focusNode;
  const _SeekBar({super.key, required this.player, this.onActivity, this.focusNode});
  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  double? _drag; // seconds while the finger (or remote) is moving the bar
  bool _focused = false;
  int _streak = 0; // presses in a row: the jumps get bigger when held
  Timer? _apply;

  @override
  void dispose() {
    _apply?.cancel();
    super.dispose();
  }

  static String _clock(double secs) {
    final t = secs.round();
    final h = t ~/ 3600, m = (t % 3600) ~/ 60, x = t % 60;
    final mm = m.toString().padLeft(2, '0'), ss = x.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }

  Future<void> _seekTo(double v) async {
    _apply?.cancel();
    _streak = 0;
    await widget.player.seek(Duration(milliseconds: (v * 1000).round()));
    // Keep playing after a jump.
    if (!widget.player.playing) await widget.player.play();
    if (mounted) setState(() => _drag = null);
  }

  // Remote: left / right move the marker (10 s, then 30 s, then 1 min steps
  // when held), OK or a short pause jumps there.
  /// One step left (-1) or right (+1), as if the arrow was pressed here.
  void nudge(int dir) => _onKey(FocusNode(), KeyDownEvent(
        physicalKey: dir < 0 ? PhysicalKeyboardKey.arrowLeft : PhysicalKeyboardKey.arrowRight,
        logicalKey: dir < 0 ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight,
        timeStamp: Duration.zero,
      ));

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final total = widget.player.duration.inMilliseconds / 1000.0;
    if (total <= 0) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
      _streak++;
      final step = _streak > 12 ? 60.0 : _streak > 5 ? 30.0 : 10.0;
      final from = _drag ?? widget.player.position.inMilliseconds / 1000.0;
      final to = (from + (k == LogicalKeyboardKey.arrowLeft ? -step : step)).clamp(0.0, total).toDouble();
      setState(() => _drag = to);
      widget.onActivity?.call();
      // Jumps there as soon as you stop pressing (or right away with OK).
      _apply?.cancel();
      _apply = Timer(const Duration(milliseconds: 700), () => _seekTo(to));
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent &&
        (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter)) {
      // OK on the seek bar only ever jumps (never pauses): the jump may
      // already have happened by itself a moment before.
      if (_drag != null) _seekTo(_drag!);
      widget.onActivity?.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: _onKey,
      onFocusChange: (f) {
        setState(() => _focused = f);
        if (!f && _drag != null) _seekTo(_drag!);
      },
      child: StreamBuilder<Duration>(
        stream: widget.player.positionStream,
        initialData: widget.player.position,
        builder: (context, snap) {
          final total = widget.player.duration.inMilliseconds / 1000.0;
          final pos = (snap.data ?? Duration.zero).inMilliseconds / 1000.0;
          final max = total > 0 ? total : 1.0;
          final value = (_drag ?? pos).clamp(0.0, max).toDouble();
          return SizedBox(
            height: 44,
            child: Row(children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: _focused ? AppColors.gold : Colors.transparent, width: 2),
                    color: _focused ? const Color(0x22FFFFFF) : Colors.transparent,
                  ),
                  child: ExcludeFocus(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: _focused ? 6 : 4,
                        activeTrackColor: AppColors.gold,
                        inactiveTrackColor: Colors.white30,
                        thumbColor: _focused ? Colors.white : AppColors.gold,
                        overlayColor: AppColors.gold.withAlpha(50),
                        thumbShape: RoundSliderThumbShape(enabledThumbRadius: _focused ? 11 : 8),
                      ),
                      child: Slider(
                        value: value,
                        min: 0,
                        max: max,
                        onChangeStart: (v) => setState(() => _drag = v),
                        onChanged: (v) => setState(() => _drag = v),
                        onChangeEnd: _seekTo,
                      ),
                    ),
                  ),
                ),
              ),
              if (_drag != null)
                Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Text('Jumping to ${_clock(_drag!)}',
                      style: const TextStyle(color: AppColors.gold, fontSize: 15, fontWeight: FontWeight.w700)),
                ),
            ]),
          );
        },
      ),
    );
  }
}


/// A button in the movie bar. Picked with the remote = white with dark icon.
class _CtlButton extends StatefulWidget {
  final IconData icon;
  final String? label;
  final String? tooltip;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final bool big;
  const _CtlButton({required this.icon, required this.onTap, this.label, this.tooltip, this.focusNode, this.big = false});
  @override
  State<_CtlButton> createState() => _CtlButtonState();
}

class _CtlButtonState extends State<_CtlButton> {
  bool _focused = false;
  @override
  Widget build(BuildContext context) {
    final fg = _focused ? const Color(0xFF0B2A5B) : Colors.white;
    final child = Container(
      margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
      padding: EdgeInsets.symmetric(horizontal: widget.label == null ? 10 : 14, vertical: widget.big ? 8 : 10),
      decoration: BoxDecoration(
        color: _focused ? Colors.white : const Color(0x1FFFFFFF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _focused ? AppColors.gold : Colors.transparent, width: 2),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(widget.icon, color: fg, size: widget.big ? 34 : 24),
        if (widget.label != null) ...[
          const SizedBox(width: 8),
          Text(widget.label!, style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w600)),
        ],
      ]),
    );
    final btn = InkWell(
      focusNode: widget.focusNode,
      onTap: widget.onTap,
      onFocusChange: (f) => setState(() => _focused = f),
      borderRadius: BorderRadius.circular(10),
      child: child,
    );
    return widget.tooltip == null ? btn : Tooltip(message: widget.tooltip!, child: btn);
  }
}
