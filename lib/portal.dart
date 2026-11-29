import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'storage.dart';

class PortalException implements Exception {
  final String message;
  PortalException(this.message);
  @override
  String toString() => message;
}

/// Talks to the provider. Supports MAC-based portals (Ministra / Stalker style,
/// the kind used by MAG boxes) and, as a fallback, plain M3U playlist links.
class Portal {
  Portal._();
  static final Portal instance = Portal._();

  static const _ua =
      'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/533.3';

  final http.Client _client = http.Client();
  String _endpoint = '';
  String _token = '';
  String _connectedFor = '';
  bool _isM3u = false;

  // M3U cache
  List<Channel> _m3uLive = [];
  List<VodItem> _m3uMovies = [];
  List<VodItem> _m3uSeries = [];
  List<Genre> _m3uGenres = [];

  bool get isM3u => _isM3u;

  String get _portalUrl => Storage.portalUrl;
  String get _mac => Storage.mac;

  Map<String, String> get _headers => {
        'User-Agent': _ua,
        'X-User-Agent': 'Model: MAG250; Link: WiFi',
        'Referer': _portalUrl,
        'Accept': '*/*',
        'Cookie': 'mac=${Uri.encodeComponent(_mac)}; stb_lang=en; timezone=Europe/London',
        if (_token.isNotEmpty) 'Authorization': 'Bearer $_token',
      };

  /// Headers to send with the video stream itself.
  Map<String, String> get streamHeaders => _isM3u ? const {} : {'User-Agent': _ua};

  static bool looksLikeM3u(String url) {
    final u = url.toLowerCase();
    return u.contains('.m3u') || u.contains('get.php') || u.contains('type=m3u');
  }

  // ---------------------------------------------------------------- connect

  Future<void> connect({bool force = false}) async {
    final key = '$_portalUrl|$_mac';
    if (!force && _connectedFor == key && (_token.isNotEmpty || _isM3u)) return;
    _token = '';
    _endpoint = '';
    _isM3u = looksLikeM3u(_portalUrl);
    if (_isM3u) {
      await _loadM3u();
    } else {
      await _handshakeAny();
    }
    _connectedFor = key;
  }

  List<String> _candidateEndpoints() {
    var raw = _portalUrl.trim();
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) raw = 'http://$raw';
    final uri = Uri.parse(raw);
    final origin = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
    var path = uri.path;
    if (path.endsWith('/')) path = path.substring(0, path.length - 1);
    final out = <String>[];
    if (path.endsWith('.php')) out.add('$origin$path');
    if (path.endsWith('/c')) {
      final base = path.substring(0, path.length - 2);
      out.add('$origin$base/server/load.php');
      out.add('$origin$base/portal.php');
    }
    if (path.contains('stalker_portal')) out.add('$origin/stalker_portal/server/load.php');
    out.add('$origin/portal.php');
    out.add('$origin/server/load.php');
    out.add('$origin/stalker_portal/server/load.php');
    return out.toSet().toList();
  }

  Future<void> _handshakeAny() async {
    Object? lastError;
    for (final ep in _candidateEndpoints()) {
      try {
        _endpoint = ep;
        await _handshake();
        if (_token.isNotEmpty) {
          try {
            await _call({'type': 'stb', 'action': 'get_profile', 'hd': '1', 'stb_type': 'MAG250', 'ver': 'ImageDescription: 0.2.18-r23-250; PORTAL version: 5.6.1'}, retry: false);
          } catch (_) {}
          return;
        }
      } catch (e) {
        lastError = e;
      }
    }
    _endpoint = '';
    throw PortalException(
        "Couldn't connect to your provider. Check the link, and make sure your provider has added this device ID: $_mac${lastError != null ? '\n\n($lastError)' : ''}");
  }

  Future<void> _handshake() async {
    _token = '';
    final js = await _call({'type': 'stb', 'action': 'handshake', 'token': '', 'prehash': '0'}, retry: false);
    if (js is Map && js['token'] != null) {
      _token = js['token'].toString();
    }
  }

  Future<dynamic> _call(Map<String, String> params, {bool retry = true}) async {
    if (_endpoint.isEmpty) throw PortalException('Not connected');
    final q = {...params, 'JsHttpRequest': '1-xml'};
    final uri = Uri.parse(_endpoint).replace(queryParameters: q);
    final res = await _client.get(uri, headers: _headers).timeout(const Duration(seconds: 20));
    final body = res.body;
    final authFailed = res.statusCode == 401 || res.statusCode == 403 || body.contains('Authorization failed');
    if (authFailed && retry) {
      await _handshake();
      return _call(params, retry: false);
    }
    if (res.statusCode != 200) throw PortalException('Provider error (${res.statusCode})');
    dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      throw PortalException('Provider sent an unexpected reply');
    }
    if (decoded is Map && decoded.containsKey('js')) return decoded['js'];
    return decoded;
  }

  static String _cleanCmd(String cmd) {
    var c = cmd.trim();
    final sp = c.indexOf(' ');
    if (sp > 0 && !c.substring(0, sp).contains('://')) c = c.substring(sp + 1).trim();
    return c;
  }

  // ------------------------------------------------------------------- live

  Future<List<Genre>> liveGenres() async {
    await connect();
    if (_isM3u) return _m3uGenres;
    final js = await _call({'type': 'itv', 'action': 'get_genres'});
    final out = <Genre>[];
    if (js is List) {
      for (final g in js) {
        if (g is Map) {
          final id = '${g['id']}';
          if (id == '*') continue;
          out.add(Genre(id, '${g['title'] ?? g['name'] ?? ''}'));
        }
      }
    }
    return out;
  }

  Channel _channel(Map c) => Channel(
        id: '${c['id']}',
        name: '${c['name'] ?? ''}',
        number: int.tryParse('${c['number']}') ?? 0,
        cmd: '${c['cmd'] ?? ''}',
        genreId: '${c['tv_genre_id'] ?? ''}',
        logo: _absUrl('${c['logo'] ?? ''}'),
      );

  /// Every channel in one go (used for search and favorites).
  /// Some providers don't allow this; then it returns an empty list.
  Future<List<Channel>> liveChannels() async {
    await connect();
    if (_isM3u) return _m3uLive;
    final out = <Channel>[];
    try {
      final js = await _call({'type': 'itv', 'action': 'get_all_channels'});
      final data = js is Map ? js['data'] : js;
      if (data is List) {
        for (final c in data) {
          if (c is Map) out.add(_channel(c));
        }
      }
    } catch (_) {}
    out.sort((a, b) => a.number.compareTo(b.number));
    return out;
  }

  /// One page of channels in a folder ('*' = all channels).
  Future<ChannelPage> liveChannelsPage(String genreId, int page, {String search = ''}) async {
    await connect();
    if (_isM3u) {
      Iterable<Channel> list = _m3uLive;
      if (genreId != '*') list = list.where((c) => c.genreId == genreId);
      if (search.isNotEmpty) {
        final s = search.toLowerCase();
        list = list.where((c) => c.name.toLowerCase().contains(s));
      }
      final all = list.toList();
      const per = 200;
      final start = (page - 1) * per;
      final end = start + per > all.length ? all.length : start + per;
      final pages = (all.length / per).ceil();
      return ChannelPage(start >= all.length ? const <Channel>[] : all.sublist(start, end), pages < 1 ? 1 : pages);
    }
    final js = await _call({
      'type': 'itv',
      'action': 'get_ordered_list',
      'genre': genreId,
      'p': '$page',
      'fav': '0',
      'sortby': 'number',
      if (search.isNotEmpty) 'search': search,
    });
    final out = <Channel>[];
    var pages = 1;
    if (js is Map) {
      final total = int.tryParse('${js['total_items']}') ?? 0;
      final per = int.tryParse('${js['max_page_items']}') ?? 14;
      if (per > 0) pages = (total / per).ceil();
      final data = js['data'];
      if (data is List) {
        for (final c in data) {
          if (c is Map) out.add(_channel(c));
        }
      }
    }
    return ChannelPage(out, pages < 1 ? 1 : pages);
  }

  Future<String> liveUrl(Channel ch) async {
    if (ch.direct) return ch.cmd;
    await connect();
    try {
      final js = await _call({'type': 'itv', 'action': 'create_link', 'cmd': ch.cmd, 'series': '', 'forced_storage': 'undefined', 'disable_ad': '0', 'download': '0'});
      if (js is Map && js['cmd'] != null && '${js['cmd']}'.isNotEmpty) return _cleanCmd('${js['cmd']}');
    } catch (_) {}
    return _cleanCmd(ch.cmd);
  }

  Future<List<EpgItem>> shortEpg(Channel ch) async {
    if (_isM3u) return const [];
    try {
      final js = await _call({'type': 'itv', 'action': 'get_short_epg', 'ch_id': ch.id, 'size': '4'});
      final out = <EpgItem>[];
      if (js is List) {
        for (final e in js) {
          if (e is! Map) continue;
          out.add(EpgItem('${e['name'] ?? ''}', _ts(e['start_timestamp']), _ts(e['stop_timestamp'])));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static DateTime? _ts(dynamic v) {
    final n = int.tryParse('$v');
    if (n == null || n <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(n * 1000);
  }

  String _absUrl(String u) {
    if (u.isEmpty || u.startsWith('http')) return u;
    if (_endpoint.isEmpty) return '';
    final e = Uri.parse(_endpoint);
    final origin = '${e.scheme}://${e.host}${e.hasPort ? ':${e.port}' : ''}';
    return u.startsWith('/') ? '$origin$u' : '$origin/$u';
  }

  // ------------------------------------------------------- movies & shows

  Future<List<Genre>> vodCategories({required bool series}) async {
    await connect();
    if (_isM3u) return const [Genre('*', 'All')];
    try {
      final js = await _call({'type': series ? 'series' : 'vod', 'action': 'get_categories'});
      final out = <Genre>[];
      if (js is List) {
        for (final g in js) {
          if (g is Map) out.add(Genre('${g['id']}', '${g['title'] ?? g['name'] ?? ''}'));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<VodPage> vodItems({required bool series, required String categoryId, int page = 1, String search = ''}) async {
    await connect();
    if (_isM3u) {
      var list = series ? _m3uSeries : _m3uMovies;
      if (search.isNotEmpty) {
        final s = search.toLowerCase();
        list = list.where((v) => v.name.toLowerCase().contains(s)).toList();
      }
      const per = 60;
      final pages = (list.length / per).ceil();
      final start = (page - 1) * per;
      final end = start + per > list.length ? list.length : start + per;
      final items = start >= list.length ? <VodItem>[] : list.sublist(start, end);
      return VodPage(items, pages == 0 ? 1 : pages);
    }
    final js = await _call({
      'type': series ? 'series' : 'vod',
      'action': 'get_ordered_list',
      'category': categoryId,
      'genre': categoryId,
      'p': '$page',
      'sortby': 'added',
      if (search.isNotEmpty) 'search': search,
    });
    final out = <VodItem>[];
    var pages = 1;
    if (js is Map) {
      final total = int.tryParse('${js['total_items']}') ?? 0;
      final per = int.tryParse('${js['max_page_items']}') ?? 14;
      if (per > 0) pages = (total / per).ceil();
      final data = js['data'];
      if (data is List) {
        for (final m in data) {
          if (m is! Map) continue;
          out.add(VodItem(
            id: '${m['id']}',
            name: '${m['name'] ?? ''}',
            cmd: '${m['cmd'] ?? ''}',
            poster: _absUrl('${m['screenshot_uri'] ?? m['cover_big'] ?? ''}'),
            year: '${m['year'] ?? ''}',
            description: '${m['description'] ?? ''}',
            isSeries: series || '${m['is_series']}' == '1',
          ));
        }
      }
    }
    return VodPage(out, pages < 1 ? 1 : pages);
  }

  Future<List<Season>> seasons(VodItem show) async {
    await connect();
    if (_isM3u || show.direct) return [Season(show.id, 'Episode', show.cmd, const [1])];
    for (final type in ['series', 'vod']) {
      try {
        final js = await _call({'type': type, 'action': 'get_ordered_list', 'movie_id': show.id, 'season_id': '0', 'episode_id': '0', 'p': '1'});
        final data = js is Map ? js['data'] : null;
        if (data is List && data.isNotEmpty) {
          final out = <Season>[];
          for (final s in data) {
            if (s is! Map) continue;
            final eps = <int>[];
            final raw = s['series'];
            if (raw is List) {
              for (final e in raw) {
                final n = int.tryParse('$e');
                if (n != null) eps.add(n);
              }
            }
            out.add(Season('${s['id']}', '${s['name'] ?? 'Season'}', '${s['cmd'] ?? ''}', eps.isEmpty ? [1] : eps));
          }
          return out;
        }
      } catch (_) {}
    }
    return const [];
  }

  /// Url for a movie, or for an episode when [episode] is given.
  Future<String> vodUrl(String cmd, {int? episode, bool direct = false, bool forDownload = false}) async {
    if (direct) return cmd;
    await connect();
    final js = await _call({
      'type': 'vod',
      'action': 'create_link',
      'cmd': cmd,
      'series': episode?.toString() ?? '',
      'forced_storage': 'undefined',
      'disable_ad': '0',
      'download': forDownload ? '1' : '0',
    });
    if (js is Map && js['cmd'] != null && '${js['cmd']}'.isNotEmpty) return _cleanCmd('${js['cmd']}');
    throw PortalException("This video isn't available right now.");
  }

  // ------------------------------------------------------------------- M3U

  Future<void> _loadM3u() async {
    var url = _portalUrl.trim();
    if (!url.startsWith('http')) url = 'http://$url';
    final res = await _client.get(Uri.parse(url), headers: {'User-Agent': 'SimpleTV'}).timeout(const Duration(seconds: 40));
    if (res.statusCode != 200 || !res.body.contains('#EXT')) {
      throw PortalException("Couldn't load your playlist link (${res.statusCode}).");
    }
    final live = <Channel>[];
    final movies = <VodItem>[];
    final shows = <VodItem>[];
    final groups = <String, String>{};
    String? info;
    var n = 0;
    for (final rawLine in const LineSplitter().convert(res.body)) {
      final line = rawLine.trim();
      if (line.startsWith('#EXTINF')) {
        info = line;
      } else if (line.isNotEmpty && !line.startsWith('#') && info != null) {
        final name = info.contains(',') ? info.substring(info.lastIndexOf(',') + 1).trim() : 'Channel';
        final group = _attr(info, 'group-title') ?? 'Other';
        final logo = _attr(info, 'tvg-logo') ?? '';
        n++;
        final lower = line.toLowerCase();
        if (lower.contains('/movie/')) {
          movies.add(VodItem(id: 'm$n', name: name, cmd: line, poster: logo, direct: true));
        } else if (lower.contains('/series/')) {
          shows.add(VodItem(id: 's$n', name: name, cmd: line, poster: logo, direct: true));
        } else {
          final gid = groups.putIfAbsent(group, () => 'g${groups.length}');
          live.add(Channel(id: 'c$n', name: name, number: live.length + 1, cmd: line, genreId: gid, logo: logo, direct: true));
        }
        info = null;
      }
    }
    _m3uLive = live;
    _m3uMovies = movies;
    _m3uSeries = shows;
    _m3uGenres = groups.entries.map((e) => Genre(e.value, e.key)).toList();
  }

  static String? _attr(String s, String key) {
    final m = RegExp('$key="([^"]*)"').firstMatch(s);
    return m?.group(1);
  }
}
