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

  // Smooth 4K: Android plays video straight on the video chip.
  static bool get fastVideo => false; // direct video-chip mode off: it caused green areas and a crash
  static Future<void> setFastVideo(bool v) => _p.setBool('fastVideo', v);

  // The provider address that worked last time (tried first next time).
  static String get workingEndpoint => _p.getString('workingEndpoint') ?? '';
  static Future<void> setWorkingEndpoint(String v) => _p.setString('workingEndpoint', v);

  // Times in a row Android's own player failed on this device. After 2,
  // SimpleTV stops trying it here and plays everything with its other player.
  static int get exoFails => _p.getInt('exoFails') ?? 0;
  static Future<void> setExoFails(int v) => _p.setInt('exoFails', v);

  // Town for the home screen weather ('' = find it automatically).
  static String get weatherCity => _p.getString('weatherCity') ?? '';
  static Future<void> setWeatherCity(String v) => _p.setString('weatherCity', v.trim());

  // Chromecast typed in by hand (when the search can't find it).
  static String get castIp => _p.getString('castIp') ?? '';
  static Future<void> setCastIp(String v) => _p.setString('castIp', v.trim());

  static String get mac => _p.getString('mac') ?? '';
  static Future<void> setMac(String v) => _p.setString('mac', v.trim().toUpperCase());

  static String get portalUrl => _p.getString('portal') ?? '';
  static Future<void> setPortalUrl(String v) => _p.setString('portal', v.trim());

  // Username + password providers (the "Xtream Codes" login Kodi uses).
  static String get kind => _p.getString('kind') ?? 'mac'; // 'mac' or 'xtream'
  static Future<void> setKind(String v) => _p.setString('kind', v);
  static String get xtUrl => _p.getString('xtUrl') ?? '';
  static String get xtUser => _p.getString('xtUser') ?? '';
  static String get xtPass => _p.getString('xtPass') ?? '';
  static Future<void> setXtream(String url, String user, String pass) async {
    await _p.setString('xtUrl', url.trim());
    await _p.setString('xtUser', user.trim());
    await _p.setString('xtPass', pass.trim());
  }

  // A plain M3U playlist link (like VLC opens).
  static String get m3uUrl => _p.getString('m3uUrl') ?? '';
  static Future<void> setM3uUrl(String v) => _p.setString('m3uUrl', v.trim());

  static bool get isSetUp => kind == 'xtream' ? xtUrl.isNotEmpty : kind == 'm3u' ? m3uUrl.isNotEmpty : portalUrl.isNotEmpty;

  /// Online subtitles (OpenSubtitles.com API key) and the language to look for.
  static String get subsKey => _p.getString('subsKey') ?? '';
  static Future<void> setSubsKey(String v) => _p.setString('subsKey', v.trim());
  static String get subsLang => _p.getString('subsLang') ?? 'en';
  static Future<void> setSubsLang(String v) => _p.setString('subsLang', v.trim().toLowerCase());

  /// Your websites (Settings → My websites): each gets a home tile.
  static List<Map> get sites => [for (final m in (getJson('sites', const []) as List? ?? const [])) if (m is Map) m];
  static Future<void> setSites(List<Map> v) => setJson('sites', v);

  /// Optional home tiles (Settings → Home screen).
  static bool get showKodiTile => _p.getBool('tileKodi') ?? false;
  static Future<void> setShowKodiTile(bool v) => _p.setBool('tileKodi', v);
  static bool get showBrowserTile => _p.getBool('tileBrowser') ?? false;
  static Future<void> setShowBrowserTile(bool v) => _p.setBool('tileBrowser', v);

  /// Where downloads go ('' = the app's own folder).
  static String get downloadDir => _p.getString('downloadDir') ?? '';
  static Future<void> setDownloadDir(String v) => _p.setString('downloadDir', v);

  // Small saved lists and maps (favorites, places in shows, hidden folders…).
  static dynamic getJson(String key, dynamic fallback) {
    final raw = _p.getString('j:$key');
    if (raw == null) return fallback;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return fallback;
    }
  }

  static Future<void> setJson(String key, dynamic value) => _p.setString('j:$key', jsonEncode(value));

  /// Folders hidden in a section ('live', 'movies', 'shows').
  static Set<String> hidden(String section) {
    final m = getJson('hidden', const {});
    final l = m is Map ? m[section] : null;
    return l is List ? l.map((e) => '$e').toSet() : <String>{};
  }

  static Future<void> setHidden(String section, Set<String> ids) {
    final m = Map<String, dynamic>.from(getJson('hidden', const {}) as Map? ?? const {});
    m[section] = ids.toList();
    return setJson('hidden', m);
  }

  /// Where you stopped in a movie or episode, in seconds.
  static int position(String key) {
    final m = getJson('pos', const {});
    return m is Map ? ((m[key] as num?)?.toInt() ?? 0) : 0;
  }

  static Future<void> savePosition(String key, Duration at, Duration total) {
    final m = Map<String, dynamic>.from(getJson('pos', const {}) as Map? ?? const {});
    final t = at.inSeconds, d = total.inSeconds;
    if (d <= 0 || t < 30 || t > d - 45) {
      m.remove(key);
    } else {
      m[key] = t;
    }
    if (m.length > 400) m.remove(m.keys.first);
    return setJson('pos', m);
  }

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
          archiveDays: (j['archive'] as num?)?.toInt() ?? 0,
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
          .map((x) => jsonEncode({'id': x.id, 'name': x.name, 'number': x.number, 'cmd': x.cmd, 'genre': x.genreId, 'logo': x.logo, 'direct': x.direct, 'archive': x.archiveDays}))
          .toList(),
    );
  }

  static String get lastChannel => _p.getString('last') ?? '';
  static Future<void> setLastChannel(String id) => _p.setString('last', id);

  /// Shown on the home screen ("Last watched").
  static String get lastChannelName => _p.getString('lastName') ?? '';
  static Future<void> setLastChannelName(String v) => _p.setString('lastName', v);

  static Future<void> clearSetup() => _p.remove('portal');

  /// Optional: address of the home computer that shares updates (e.g. 192.168.1.20).
  static String get homeServer => _p.getString('homeServer') ?? '';
  static Future<void> setHomeServer(String v) => _p.setString('homeServer', v.trim());
}
