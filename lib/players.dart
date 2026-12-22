import 'package:media_kit/media_kit.dart';

/// Every video player that's open, so they can all be stopped when the app
/// closes. (A player left running in the background keeps your provider's
/// connection busy, and then nothing loads when you open the app again.)
class Players {
  static final _all = <Player>{};

  static void add(Player p) => _all.add(p);
  static void remove(Player p) => _all.remove(p);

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
