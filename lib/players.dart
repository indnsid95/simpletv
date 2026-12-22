import 'package:media_kit/media_kit.dart';

/// Every video player that's open, so they can all be stopped when the app
/// closes. (A player left running in the background keeps your provider's
/// connection busy, and then nothing loads when you open the app again.)
class Players {
  static final _all = <Player>{};

  static void add(Player p) => _all.add(p);
  static void remove(Player p) => _all.remove(p);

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

  static Future<void> pauseAll() async {
    for (final p in _all.toList()) {
      try {
        await p.pause();
      } catch (_) {}
    }
  }

  static Future<void> stopAll() async {
    for (final p in _all.toList()) {
      try {
        await p.stop();
        await p.dispose();
      } catch (_) {}
    }
    _all.clear();
  }
}
