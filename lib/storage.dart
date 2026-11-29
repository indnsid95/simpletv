import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class Storage {
  static late SharedPreferences _p;

  static Future<void> init() async {
    _p = await SharedPreferences.getInstance();
    if ((_p.getString('mac') ?? '').isEmpty) {
      await _p.setString('mac', generateMac());
    }
  }

  /// MAG-style MAC address (00:1A:79 is the prefix most portals expect).
  static String generateMac() {
    final r = Random.secure();
    final parts = List.generate(3, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0').toUpperCase());
    return '00:1A:79:${parts.join(':')}';
  }

  static bool isValidMac(String mac) =>
      RegExp(r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$').hasMatch(mac.trim());

  static String get mac => _p.getString('mac') ?? '';
  static Future<void> setMac(String v) => _p.setString('mac', v.trim().toUpperCase());

  static String get portalUrl => _p.getString('portal') ?? '';
  static Future<void> setPortalUrl(String v) => _p.setString('portal', v.trim());

  static bool get isSetUp => portalUrl.isNotEmpty;

  static Set<String> get favorites => favChannels.map((c) => c.id).toSet();

  /// Favorite channels, saved in full so the Favorites folder works offline.
  static List<Channel> get favChannels {
    final out = <Channel>[];
    for (final s in _p.getStringList('favChannels') ?? const <String>[]) {
      try {
        final j = jsonDecode(s) as Map<String, dynamic>;
        out.add(Channel(
          id: '${j['id']}',
          name: '${j['name']}',
          number: (j['number'] as num?)?.toInt() ?? 0,
          cmd: '${j['cmd']}',
          genreId: '${j['genre']}',
          logo: '${j['logo'] ?? ''}',
          direct: j['direct'] == true,
        ));
      } catch (_) {}
    }
    return out;
  }

  static Future<void> toggleFavorite(Channel c) {
    final list = favChannels;
    final had = list.any((x) => x.id == c.id);
    list.removeWhere((x) => x.id == c.id);
    if (!had) list.add(c);
    return _p.setStringList(
      'favChannels',
      list
          .map((x) => jsonEncode({'id': x.id, 'name': x.name, 'number': x.number, 'cmd': x.cmd, 'genre': x.genreId, 'logo': x.logo, 'direct': x.direct}))
          .toList(),
    );
  }

  static String get lastChannel => _p.getString('last') ?? '';
  static Future<void> setLastChannel(String id) => _p.setString('last', id);

  static Future<void> clearSetup() => _p.remove('portal');

  /// Optional: address of the home computer that shares updates (e.g. 192.168.1.20).
  static String get homeServer => _p.getString('homeServer') ?? '';
  static Future<void> setHomeServer(String v) => _p.setString('homeServer', v.trim());
}
