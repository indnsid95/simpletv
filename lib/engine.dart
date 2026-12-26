// The thing that actually plays a video. Two kinds:
//  * MkEngine   – the mpv-based player (computers, phones' live TV, previews)
//  * ExoEngine  – Android's own player (ExoPlayer). Used for movies & shows
//                 on Android: it hands the video straight to the box's video
//                 chip, like other IPTV apps, so 4K plays smoothly with the
//                 sound in step.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_player/video_player.dart';

abstract class PlayerEngine {
  Duration get position;
  Duration get duration;
  bool get playing;
  double get rate;
  double get volume; // 0..100

  Stream<Duration> get positionStream;
  Stream<bool> get playingStream;
  Stream<bool> get completedStream;
  Stream<String> get errorStream;
  Stream<bool> get bufferingStream;

  Future<void> open(String url, Map<String, String> headers);
  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause() => playing ? pause() : play();
  Future<void> seek(Duration d);
  Future<void> setRate(double r);
  Future<void> setVolume(double v);
  Future<void> stop();
  Future<void> dispose();

  /// The mpv player, when this is one (audio languages, quality, sound sync).
  Player? get mk => null;
}

class MkEngine extends PlayerEngine {
  final Player p;
  MkEngine(this.p);

  @override
  Player? get mk => p;
  @override
  Duration get position => p.state.position;
  @override
  Duration get duration => p.state.duration;
  @override
  bool get playing => p.state.playing;
  @override
  double get rate => p.state.rate;
  @override
  double get volume => p.state.volume;
  @override
  Stream<Duration> get positionStream => p.stream.position;
  @override
  Stream<bool> get playingStream => p.stream.playing;
  @override
  Stream<bool> get completedStream => p.stream.completed;
  @override
  Stream<String> get errorStream => p.stream.error;
  @override
  Stream<bool> get bufferingStream => p.stream.buffering;
  @override
  Future<void> open(String url, Map<String, String> headers) => p.open(Media(url, httpHeaders: headers));
  @override
  Future<void> play() => p.play();
  @override
  Future<void> pause() => p.pause();
  @override
  Future<void> playOrPause() => p.playOrPause();
  @override
  Future<void> seek(Duration d) => p.seek(d);
  @override
  Future<void> setRate(double r) => p.setRate(r);
  @override
  Future<void> setVolume(double v) => p.setVolume(v);
  @override
  Future<void> stop() => p.stop();
  @override
  Future<void> dispose() => p.dispose();
}

class ExoEngine extends PlayerEngine {
  /// The current Android player (changes when a new video opens).
  final ValueNotifier<VideoPlayerController?> controller = ValueNotifier(null);

  final _pos = StreamController<Duration>.broadcast();
  final _play = StreamController<bool>.broadcast();
  final _done = StreamController<bool>.broadcast();
  final _err = StreamController<String>.broadcast();
  final _buf = StreamController<bool>.broadcast();
  bool _wasPlaying = false, _wasDone = false, _wasBuf = false;
  String _lastErr = '';
  double _volume = 100;

  VideoPlayerValue? get _v => controller.value?.value;

  @override
  Duration get position => _v?.position ?? Duration.zero;
  @override
  Duration get duration => _v?.duration ?? Duration.zero;
  @override
  bool get playing => _v?.isPlaying ?? false;
  @override
  double get rate => _v?.playbackSpeed ?? 1.0;
  @override
  double get volume => _volume;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<bool> get playingStream => _play.stream;
  @override
  Stream<bool> get completedStream => _done.stream;
  @override
  Stream<String> get errorStream => _err.stream;
  @override
  Stream<bool> get bufferingStream => _buf.stream;

  void _tick() {
    final v = _v;
    if (v == null) return;
    _pos.add(v.position);
    if (v.isPlaying != _wasPlaying) {
      _wasPlaying = v.isPlaying;
      _play.add(v.isPlaying);
    }
    if (v.isBuffering != _wasBuf) {
      _wasBuf = v.isBuffering;
      _buf.add(v.isBuffering);
    }
    final done = v.isInitialized && v.duration > Duration.zero && !v.isPlaying && v.position >= v.duration - const Duration(milliseconds: 400);
    if (done != _wasDone) {
      _wasDone = done;
      _done.add(done);
    }
    if (v.hasError && (v.errorDescription ?? 'error') != _lastErr) {
      _lastErr = v.errorDescription ?? 'error';
      _err.add(_lastErr);
    }
  }

  static VideoFormat? _hint(String url) {
    final u = url.toLowerCase();
    if (u.contains('.m3u8') || u.contains('m3u8')) return VideoFormat.hls;
    if (u.contains('.mpd')) return VideoFormat.dash;
    return null;
  }

  @override
  Future<void> open(String url, Map<String, String> headers) async {
    final old = controller.value;
    controller.value = null;
    if (old != null) {
      old.removeListener(_tick);
      await old.dispose();
    }
    _wasPlaying = false;
    _wasDone = false;
    _lastErr = '';
    final isNet = url.startsWith('http://') || url.startsWith('https://');
    final c = isNet
        // platformView: Android draws the video on its own video surface.
        // The older "texture" way left green lines along the edge of some
        // channels and movies (the picture's hidden border rows showed).
        ? VideoPlayerController.networkUrl(Uri.parse(url),
            httpHeaders: headers, formatHint: _hint(url), viewType: VideoViewType.platformView)
        : VideoPlayerController.file(File(url), viewType: VideoViewType.platformView);
    c.addListener(_tick);
    try {
      // Don't wait forever on a link that never answers.
      await c.initialize().timeout(const Duration(seconds: 25));
    } catch (e) {
      c.removeListener(_tick);
      c.dispose();
      _err.add('$e');
      rethrow;
    }
    await c.setVolume(_volume / 100);
    controller.value = c;
    await c.play();
  }

  @override
  Future<void> play() async {
    await controller.value?.play();
  }
  @override
  Future<void> pause() async {
    await controller.value?.pause();
  }
  @override
  Future<void> seek(Duration d) async {
    await controller.value?.seekTo(d);
  }
  @override
  Future<void> setRate(double r) async {
    await controller.value?.setPlaybackSpeed(r);
  }
  @override
  Future<void> setVolume(double v) async {
    _volume = v.clamp(0, 100).toDouble();
    await controller.value?.setVolume(_volume / 100);
  }

  @override
  Future<void> stop() async {
    await controller.value?.pause();
  }

  @override
  Future<void> dispose() async {
    final c = controller.value;
    controller.value = null;
    if (c != null) {
      c.removeListener(_tick);
      await c.dispose();
    }
    await _pos.close();
    await _play.close();
    await _done.close();
    await _err.close();
    await _buf.close();
  }

  /// The picture, kept to the video's shape and centred on black.
  /// A new [key] makes a fresh picture surface (needed after the same video
  /// was shown full screen).
  Widget view({Key? key}) => ValueListenableBuilder<VideoPlayerController?>(
        key: key,
        valueListenable: controller,
        builder: (context, c, _) {
          if (c == null || !c.value.isInitialized) return const ColoredBox(color: Colors.black, child: SizedBox.expand());
          final ar = c.value.aspectRatio > 0 ? c.value.aspectRatio : 16 / 9;
          return ColoredBox(
            color: Colors.black,
            child: Center(child: AspectRatio(aspectRatio: ar, child: VideoPlayer(c))),
          );
        },
      );
}
