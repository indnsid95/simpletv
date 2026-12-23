import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'engine.dart';

/// Every video player that's open, so they can all be stopped when the app
/// closes. (A player left running in the background keeps your provider's
/// connection busy, and then nothing loads when you open the app again.)
class Players {
  static final _all = <Player>{};

  static final _engines = <PlayerEngine>{};

  static void add(Player p) => _all.add(p);
  static void remove(Player p) => _all.remove(p);
  static void addEngine(PlayerEngine e) => _engines.add(e);
  static void removeEngine(PlayerEngine e) => _engines.remove(e);

  /// Live TV: keep ~20 seconds of picture in hand and reconnect quietly when
  /// the connection blips, instead of jumping ahead (the "skips").
  static Future<void> tuneForLive(Player p) async {
    final native = p.platform as dynamic;
    const props = {
      'cache': 'yes',
      'cache-pause': 'yes',
      'cache-pause-wait': '2',
      'demuxer-readahead-secs': '20',
      'cache-secs': '30',
      'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5',
    };
    for (final e in props.entries) {
      try {
        await native.setProperty(e.key, e.value);
      } catch (_) {}
    }
  }

  /// TV boxes have small graphics chips: use the light picture scaling
  /// (like mpv's "fast" profile) so frames are never late. Late frames are
  /// what made the sound and the picture drift apart.
  static Future<void> tuneForSpeed(Player p) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final native = p.platform as dynamic;
    const props = {
      'scale': 'bilinear',
      'dscale': 'bilinear',
      'cscale': 'bilinear',
      'dither': 'no',
      'correct-downscaling': 'no',
      'linear-downscaling': 'no',
      'sigmoid-upscaling': 'no',
      'deband': 'no',
      'hdr-compute-peak': 'no',
      'video-sync': 'audio',
      'framedrop': 'vo',
      'vd-lavc-threads': '4',
    };
    for (final e in props.entries) {
      try {
        await native.setProperty(e.key, e.value);
      } catch (_) {}
    }
  }

  static Future<void> pauseAll() async {
    for (final e in _engines.toList()) {
      try {
        await e.pause();
      } catch (_) {}
    }
    for (final p in _all.toList()) {
      try {
        await p.pause();
      } catch (_) {}
    }
  }

  static Future<void> stopAll() async {
    for (final e in _engines.toList()) {
      try {
        await e.stop();
        await e.dispose();
      } catch (_) {}
    }
    _engines.clear();
    for (final p in _all.toList()) {
      try {
        await p.stop();
        await p.dispose();
      } catch (_) {}
    }
    _all.clear();
  }
}
