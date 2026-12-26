import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'storage.dart';

/// The provider's server didn't answer in time.
class _NoAnswer extends PortalException {
  _NoAnswer(super.message);
}

/// The provider said "too many requests" (429).
class _Busy extends PortalException {
  _Busy(super.message);
}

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

  // Username + password providers ("Xtream Codes", as used by Kodi/TiviMate).
  bool _isXt = false;
  String _xtBase = '';
  String _xtFmt = 'ts';
  static const _xtUa = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36';
  final Map<String, Future<dynamic>> _xtCache = {};

  // An M3U playlist link chosen on the setup screen is always read as a playlist.
  String get _portalUrl => Storage.kind == 'm3u' ? Storage.m3uUrl : Storage.portalUrl;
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
  /// Some providers check the device ID on the video request too.
  Map<String, String> get streamHeaders => _isM3u
      ? const {}
      : _isXt
      ? const {'User-Agent': _xtUa}
      : {
          'User-Agent': _ua,
          'X-User-Agent': 'Model: MAG250; Link: WiFi',
          'Cookie': 'mac=${Uri.encodeComponent(_mac)}; stb_lang=en; timezone=Europe/London',
          'Referer': _portalUrl,
        };

  static bool looksLikeM3u(String url) {
    final u = url.toLowerCase();
    return u.contains('.m3u') || u.contains('get.php') || u.contains('type=m3u');
  }

  // ---------------------------------------------------------------- connect

  Future<void> connect({bool force = false}) async {
    final xt = Storage.kind == 'xtream';
    final key = xt ? 'xt|${Storage.xtUrl}|${Storage.xtUser}' : '$_portalUrl|$_mac';
    if (!force && _connectedFor == key && (_token.isNotEmpty || _isM3u || _isXt)) return;
    _isXt = false;
    _xtCache.clear();
    if (xt) {
      await _xtLogin();
      _isXt = true;
      _isM3u = false;
      _connectedFor = key;
      _catCache.clear();
      _pageCache.clear();
      _listCache.clear();
      return;
    }
    _token = '';
    _endpoint = '';
    _filesOnly = false;
    _catCache.clear();
    _pageCache.clear();
    _listCache.clear();
    _isM3u = Storage.kind == 'm3u' || looksLikeM3u(_portalUrl);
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
    // The address that answered last time goes first.
    final saved = Storage.workingEndpoint;
    if (saved.isNotEmpty && saved.startsWith(origin)) out.insert(0, saved);
    return out.toSet().toList();
  }

  Future<void> _handshakeAny() async {
    Object? firstError;
    for (final ep in _candidateEndpoints()) {
      try {
        _endpoint = ep;
        await _handshake();
        if (_token.isNotEmpty) {
          Storage.setWorkingEndpoint(ep);
          try {
            await _call({'type': 'stb', 'action': 'get_profile', 'hd': '1', 'stb_type': 'MAG250', 'ver': 'ImageDescription: 0.2.18-r23-250; PORTAL version: 5.6.1'}, retry: false);
          } catch (_) {}
          return;
        }
      } catch (e) {
        firstError ??= e;
        // The server doesn't answer, or says "too busy": trying other paths
        // on it won't help (and the other paths just say 404).
        if (e is _NoAnswer || e is _Busy) {
          _endpoint = '';
          throw PortalException((e as PortalException).message);
        }
      }
    }
    _endpoint = '';
    throw PortalException(
        "Couldn't connect to your provider. Check the link, and make sure your provider has added this device ID: $_mac${firstError != null ? '\n\n($firstError)' : ''}");
  }

  Future<void> _handshake() async {
    _token = '';
    final js = await _call({'type': 'stb', 'action': 'handshake', 'token': '', 'prehash': '0'}, retry: false, wait: const Duration(seconds: 12));
    if (js is Map && js['token'] != null) {
      _token = js['token'].toString();
    }
  }

  // Ask gently: a short gap between questions, and wait when the provider
  // says "too many" (429) — providers block devices that ask too fast.
  static DateTime _nextOk = DateTime.fromMillisecondsSinceEpoch(0);
  static DateTime _slowUntil = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _pace() async {
    final now = DateTime.now();
    final gap = Duration(milliseconds: now.isBefore(_slowUntil) ? 500 : 150);
    final start = _nextOk.isAfter(now) ? _nextOk : now;
    _nextOk = start.add(gap);
    final wait = start.difference(now);
    if (wait > Duration.zero) await Future.delayed(wait);
  }

  Future<dynamic> _call(Map<String, String> params, {bool retry = true, Duration wait = const Duration(seconds: 25)}) async {
    if (_endpoint.isEmpty) throw PortalException('Not connected');
    final q = {...params, 'JsHttpRequest': '1-xml'};
    final uri = Uri.parse(_endpoint).replace(queryParameters: q);
    late http.Response res;
    for (var attempt = 0; attempt < 4; attempt++) {
      await _pace();
      try {
        res = await _client.get(uri, headers: _headers).timeout(wait);
      } catch (e) {
        throw _NoAnswer("Your provider's server isn't answering (${uri.host}). It may be down, or its address may have changed. "
            "Try again in a few minutes, or ask your provider if they have a new link.");
      }
      if (res.statusCode != 429 || attempt == 3) break;
      final after = int.tryParse(res.headers['retry-after'] ?? '') ?? (2 << attempt);
      final pause = Duration(seconds: after > 15 ? 15 : after);
      final until = DateTime.now().add(pause);
      if (until.isAfter(_nextOk)) _nextOk = until;
      _slowUntil = DateTime.now().add(const Duration(seconds: 90));
    }
    if (res.statusCode == 429) {
      throw _Busy('Your provider is busy right now (it asks devices to slow down). SimpleTV will try again in a moment.');
    }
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
      // Some portals put a PHP warning or other text before the data.
      final i = body.indexOf('{"js"') >= 0 ? body.indexOf('{"js"') : body.indexOf('{');
      final j = body.lastIndexOf('}');
      if (i >= 0 && j > i) {
        try {
          decoded = jsonDecode(body.substring(i, j + 1));
        } catch (_) {}
      }
      if (decoded == null) throw PortalException('Provider sent an unexpected reply');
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
    if (_isXt) return _xtLiveGenres();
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
        archiveDays: _archiveDays(c['tv_archive'], c['tv_archive_duration'], hours: true),
      );

  /// How many days back the provider keeps a channel (0 = no catch up).
  static int _archiveDays(dynamic flag, dynamic duration, {required bool hours}) {
    final on = '$flag' == '1' || flag == true;
    if (!on) return 0;
    final d = int.tryParse('$duration') ?? 0;
    if (d <= 0) return 1;
    return hours ? ((d + 23) ~/ 24) : d;
  }

  /// Every channel in one go (used for search and favorites).
  /// Some providers don't allow this; then it returns an empty list.
  Future<List<Channel>> liveChannels() async {
    await connect();
    if (_isXt) return _xtChannels();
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
    if (_isM3u || _isXt) {
      Iterable<Channel> list = _isXt ? await _xtChannels() : _m3uLive;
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
    if (_isXt) return _xtEpg(ch);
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

  // --------------------------------------------------------- catch up

  /// Past programmes that can be watched again (newest first).
  Future<List<CatchupItem>> catchup(Channel ch) async {
    await connect();
    if (_isM3u) return const [];
    final now = DateTime.now();
    final out = <CatchupItem>[];
    if (_isXt) {
      final js = await _xt('get_simple_data_table', {'stream_id': ch.id});
      final l = js is Map ? js['epg_listings'] : null;
      if (l is List) {
        for (final e in l) {
          if (e is! Map || '${e['has_archive']}' != '1') continue;
          final st = _ts(e['start_timestamp']), en = _ts(e['stop_timestamp']);
          if (st == null || en == null || en.isAfter(now)) continue;
          var t = '${e['title'] ?? ''}';
          try {
            t = utf8.decode(base64.decode(t));
          } catch (_) {}
          out.add(CatchupItem('${e['id'] ?? ''}', t, st, en, '${e['start'] ?? ''}'));
        }
      }
    } else {
      final days = ch.archiveDays <= 0 ? 2 : (ch.archiveDays > 7 ? 7 : ch.archiveDays);
      for (var d = 0; d <= days; d++) {
        final day = now.subtract(Duration(days: d));
        final date = '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
        for (var page = 1; page <= 12; page++) {
          dynamic js;
          try {
            js = await _call({'type': 'epg', 'action': 'get_simple_data_table', 'ch_id': ch.id, 'date': date, 'p': '$page'});
          } catch (_) {
            break;
          }
          final data = js is Map ? js['data'] : null;
          if (data is! List || data.isEmpty) break;
          for (final e in data) {
            if (e is! Map || '${e['mark_archive']}' != '1') continue;
            final st = _ts(e['start_timestamp']), en = _ts(e['stop_timestamp']);
            if (st == null || en == null || en.isAfter(now)) continue;
            out.add(CatchupItem('${e['id']}', '${e['name'] ?? ''}', st, en));
          }
          final total = int.tryParse('${js['total_items']}') ?? 0;
          final per = int.tryParse('${js['max_page_items']}') ?? data.length;
          if (per <= 0 || page * per >= total) break;
        }
      }
    }
    final seen = <String>{};
    out.removeWhere((c) => !seen.add('${c.start.millisecondsSinceEpoch}'));
    out.sort((a, b) => b.start.compareTo(a.start));
    return out;
  }

  /// The link to watch a past programme.
  Future<String> catchupUrl(Channel ch, CatchupItem item) async {
    await connect();
    if (_isXt) {
      final minutes = item.end.difference(item.start).inMinutes.clamp(1, 600);
      // Xtream wants the start as "YYYY-MM-DD:HH-MM" in the server's own clock.
      var start = item.startText.trim();
      if (start.length >= 16) {
        start = '${start.substring(0, 10)}:${start.substring(11, 13)}-${start.substring(14, 16)}';
      } else {
        final t = item.start;
        String two(int v) => v.toString().padLeft(2, '0');
        start = '${t.year}-${two(t.month)}-${two(t.day)}:${two(t.hour)}-${two(t.minute)}';
      }
      return '$_xtBase/timeshift/$_xtAuth/$minutes/$start/${ch.id}.ts';
    }
    final js = await _call({
      'type': 'tv_archive',
      'action': 'create_link',
      'cmd': 'auto /media/${item.id}.mpg',
      'series': '',
      'forced_storage': '',
      'disable_ad': '0',
      'download': '0',
    });
    final cmd = js is Map ? '${js['cmd'] ?? ''}' : '';
    final url = _absUrl(_cleanCmd(cmd));
    if (url.isEmpty) throw PortalException("Your provider didn't give a link for this recording.");
    return url;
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

  Future<List<Genre>> _rawCategories(String type) async {
    final key = '$_connectedFor|cats|$type';
    final hit = _catCache[key];
    if (hit != null && hit.isNotEmpty) return hit;
    try {
      final js = await _call({'type': type, 'action': 'get_categories'});
      final out = <Genre>[];
      if (js is List) {
        for (final g in js) {
          if (g is Map) out.add(Genre('${g['id']}', '${g['title'] ?? g['name'] ?? ''}'));
        }
      }
      if (out.isNotEmpty) _catCache[key] = out;
      return out;
    } catch (_) {
      return <Genre>[];
    }
  }

  final Map<String, List<Genre>> _catCache = {};

  // Some providers have a separate "series" section. Others keep TV shows
  // inside the movie section as their own folders. Those folders get a "v:"
  // in front so we know to ask the movie section for them.
  static final _showWords = RegExp(
      r'series|serie|\bshows?\b|tv ?shows?|\btv\b|season|episod|novela|dizi|anime|docuseries|sitcom|k-?drama',
      caseSensitive: false);
  static final _movieWords = RegExp(r'movie|film|cinema', caseSensitive: false);
  static bool _isShowFolder(String title) => _showWords.hasMatch(title) && !_movieWords.hasMatch(title);

  /// Every folder the provider has. Movies: the movie folders. TV Shows: the
  /// show section's folders plus show folders kept in the movie section.
  Future<List<Genre>> vodCategories({required bool series}) async {
    await connect();
    if (_isM3u) return const [Genre('*', 'All')];
    if (_isXt) {
      final c = await _xtOnce(series ? 'scats' : 'vcats', () => _xt(series ? 'get_series_categories' : 'get_vod_categories'));
      return [const Genre('*', 'All'), ..._xtCats(c)];
    }
    final vod = await _rawCategories('vod');
    if (!series) {
      final movies = vod.where((g) => g.id == '*' || !_isShowFolder(g.title)).toList();
      return movies.isEmpty ? vod : movies;
    }
    final shows = (await _rawCategories('series')).where((g) => g.id != '*').toList();
    final seen = shows.map((g) => g.title.trim().toLowerCase()).toSet();
    for (final g in vod) {
      if (g.id != '*' && _isShowFolder(g.title) && !seen.contains(g.title.trim().toLowerCase())) {
        shows.add(Genre('v:${g.id}', g.title));
      }
    }
    if (shows.isNotEmpty) return shows;
    return vod.where((g) => g.id != '*').map((g) => Genre('v:${g.id}', g.title)).toList();
  }

  /// [byName]: A–Z instead of newest first.
  Future<VodPage> vodItems({required bool series, required String categoryId, int page = 1, String search = '', bool byName = false}) async {
    await connect();
    if (_isM3u || _isXt) {
      var list = _isXt ? await _xtItems(series, categoryId) : (series ? _m3uSeries : _m3uMovies);
      if (byName) {
        list = [...list]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      } else if (_isXt && !series) {
        list = [...list]..sort((a, b) => b.added.compareTo(a.added));
      }
      if (search.isNotEmpty) {
        list = list.where((v) => nameMatches(search, v.name)).toList();
        list = _rank(list, search);
      }
      const per = 60;
      final pages = (list.length / per).ceil();
      final start = (page - 1) * per;
      final end = start + per > list.length ? list.length : start + per;
      final items = start >= list.length ? <VodItem>[] : list.sublist(start, end);
      return VodPage(items, pages == 0 ? 1 : pages);
    }
    var type = series ? 'series' : 'vod';
    var cat = categoryId;
    if (cat.startsWith('v:')) {
      type = 'vod';
      cat = cat.substring(2);
    }
    final key = '$_connectedFor|vod|$type|$cat|$page|$search|$byName';
    final hit = _pageCache[key];
    if (hit != null && search.isEmpty) return hit;
    final r = await _vodPage(type: type, categoryId: cat, page: page, search: search, forceSeries: series, byName: byName);
    if (r.items.isNotEmpty && search.isEmpty) _pageCache[key] = r;
    return r;
  }

  final Map<String, VodPage> _pageCache = {};

  Future<VodPage> _vodPage({required String type, required String categoryId, required int page, required String search, required bool forceSeries, bool byName = false}) async {
    final series = forceSeries;
    // The same details a real MAG box sends; some providers stall without them.
    final js = await _call({
      'type': type,
      'action': 'get_ordered_list',
      'category': categoryId,
      'genre': '*',
      'movie_id': '0',
      'season_id': '0',
      'episode_id': '0',
      'row': '0',
      'fav': '0',
      'hd': '0',
      'not_ended': '0',
      'abc': '*',
      'p': '$page',
      'sortby': byName ? 'name' : 'added',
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
    if (search.isNotEmpty) {
      // Providers often search descriptions too: keep titles whose name has what was typed.
      return VodPage(_rank(out.where((v) => nameMatches(search, v.name)).toList(), search), pages < 1 ? 1 : pages);
    }
    return VodPage(out, pages < 1 ? 1 : pages);
  }

  static String _norm(String t) {
    const from = 'àáâãäåèéêëìíîïòóôõöùúûüñçýÿ';
    const to = 'aaaaaaeeeeiiiiooooouuuuncyy';
    final b = StringBuffer();
    for (final ch in t.toLowerCase().split('')) {
      final i = from.indexOf(ch);
      b.write(i >= 0 ? to[i] : ch);
    }
    return b.toString().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
  }

  /// Every word typed appears in the name (any order, any case, accents ignored).
  static bool nameMatches(String q, String name) {
    final n = ' ${_norm(name)} ';
    final words = _norm(q).split(' ').where((w) => w.isNotEmpty);
    return words.every((w) => n.contains(w));
  }

  /// Best matches first: the exact title, then titles that start with it.
  static List<VodItem> _rank(List<VodItem> list, String search) {
    final q = _norm(search);
    int rank(VodItem v) {
      final n = _norm(v.name.replaceAll(RegExp(r'\s*\(.*?\)\s*$'), ''));
      if (n == q) return 0;
      if (n.startsWith(q)) return 1;
      if (RegExp('\\b${RegExp.escape(q)}\\b').hasMatch(n)) return 2;
      return 3;
    }
    final ranked = [for (var i = 0; i < list.length; i++) MapEntry(i, list[i])];
    ranked.sort((a, b) {
      final c = rank(a.value).compareTo(rank(b.value));
      return c != 0 ? c : a.key.compareTo(b.key);
    });
    return [for (final e in ranked) e.value];
  }

  /// One page inside a title: its files (movie), seasons, or episodes.
  Future<List<Map>> _list(String movieId, {String seasonId = '0', String episodeId = '0'}) async {
    for (final type in ['vod', 'series']) {
      try {
        final js = await _call({
          'type': type, 'action': 'get_ordered_list', 'movie_id': movieId, 'season_id': seasonId,
          'episode_id': episodeId, 'row': '0', 'p': '1', 'sortby': 'added', 'fav': '0', 'hd': '0',
          'not_ended': '0', 'abc': '*', 'genre': '*', 'category': '*',
        });
        final data = js is Map ? js['data'] : null;
        if (data is List && data.isNotEmpty) return data.whereType<Map>().toList();
      } catch (_) {}
    }
    return const [];
  }

  /// Every season / episode of a show, across all pages (remembered).
  Future<List<Map>> _listAll(String movieId, {String seasonId = '0'}) {
    final key = '$_connectedFor|list|$movieId|$seasonId';
    final hit = _listCache[key];
    if (hit != null) return hit;
    final f = () async {
      for (final type in ['vod', 'series']) {
        final out = <Map>[];
        var page = 1, pages = 1;
        while (page <= pages && page <= 40) {
          dynamic js;
          try {
            js = await _call({
              'type': type, 'action': 'get_ordered_list', 'movie_id': movieId, 'season_id': seasonId,
              'episode_id': '0', 'row': '0', 'p': '$page', 'sortby': 'added', 'fav': '0', 'hd': '0',
              'not_ended': '0', 'abc': '*', 'genre': '*', 'category': '*',
            });
          } catch (_) {
            break;
          }
          final data = js is Map ? js['data'] : null;
          if (data is! List || data.isEmpty) break;
          out.addAll(data.whereType<Map>());
          final total = int.tryParse('${js['total_items']}') ?? 0;
          final per = int.tryParse('${js['max_page_items']}') ?? 0;
          pages = per > 0 ? (total / per).ceil() : 1;
          page++;
        }
        if (out.isNotEmpty) return out;
      }
      return <Map>[];
    }();
    _listCache[key] = f;
    f.then((v) {
      if (v.isEmpty) _listCache.remove(key);
    }, onError: (_) => _listCache.remove(key));
    return f;
  }

  final Map<String, Future<List<Map>>> _listCache = {};

  static int _epNumber(Map item, int index) {
    for (final k in ['series_number', 'episode_number', 'number']) {
      final n = int.tryParse('${item[k] ?? ''}');
      if (n != null && n > 0) return n;
    }
    final name = '${item['name'] ?? ''}';
    final m = RegExp(r'(?:\bE|episode\s*|ep\.?\s*)(\d+)', caseSensitive: false).firstMatch(name) ?? RegExp(r'(\d+)').firstMatch(name);
    return m != null ? int.parse(m.group(1)!) : index + 1;
  }

  /// Episode numbers for a season's list; plain 1, 2, 3… when the names
  /// don't give one clear number per episode.
  static List<int> _epNumbers(List<Map> list) {
    final nums = [for (var i = 0; i < list.length; i++) _epNumber(list[i], i)];
    return nums.toSet().length == nums.length ? nums : [for (var i = 0; i < list.length; i++) i + 1];
  }

  /// A show's seasons. Opens fast: seasons whose episodes aren't known yet
  /// have `episodes == null`; get them with [loadEpisodes].
  Future<List<Season>> seasons(VodItem show) async {
    await connect();
    if (_isXt) return _xtSeasons(show);
    if (_isM3u || show.direct) return [Season(show.id, 'Episode', show.cmd, const [1])];
    final data = await _listAll(show.id);
    final out = <Season>[];
    for (final s in data) {
      final eps = <int>[];
      final raw = s['series'];
      if (raw is List) {
        for (final e in raw) {
          final n = int.tryParse('$e');
          if (n != null) eps.add(n);
        }
      }
      out.add(Season('${s['id']}', '${s['name'] ?? 'Season'}', '${s['cmd'] ?? ''}', eps.isEmpty ? null : eps));
    }
    // The first season right away, the rest quietly one by one.
    final need = out.where((s) => s.episodes == null).toList();
    if (need.isNotEmpty) {
      await loadEpisodes(show, need.first);
      () async {
        for (final s in need.skip(1)) {
          try {
            await loadEpisodes(show, s);
          } catch (_) {}
        }
      }();
    }
    return out;
  }

  /// Fills in a season's episodes (newer portals list them per season).
  Future<Season> loadEpisodes(VodItem show, Season s) async {
    if (s.episodes != null || _isXt) {
      s.episodes ??= const [1];
      return s;
    }
    final list = await _listAll(show.id, seasonId: s.id);
    final nums = _epNumbers(list);
    final pairs = [for (var i = 0; i < list.length; i++) MapEntry(nums[i], list[i])]..sort((a, b) => a.key.compareTo(b.key));
    s.titles = {for (final p in pairs) '${p.key}': '${p.value['name'] ?? ''}'};
    s.episodes = pairs.isEmpty ? const [1] : [for (final p in pairs) p.key];
    return s;
  }

  bool _filesOnly = false; // this provider only answers the "file" way

  /// Asks the provider for a playable link. Returns null and the reason if none.
  Future<(String?, String)> _create(String cmd, int? episode, bool download) async {
    var err = '';
    for (final storage in ['undefined', '']) {
      try {
        final js = await _call({
          'type': 'vod', 'action': 'create_link', 'cmd': cmd, 'series': episode?.toString() ?? '',
          'forced_storage': storage, 'disable_ad': '0', 'download': download ? '1' : '0',
        });
        if (js is Map) {
          final c = _cleanCmd('${js['cmd'] ?? ''}');
          if (c.isNotEmpty && c != 'null') return (c, '');
          err = '${js['error'] ?? ''}';
          if (err == 'nothing_to_play') break;
        }
      } catch (e) {
        err = '$e';
      }
    }
    return (null, err);
  }

  /// A title's video files: ask for each the way MAG boxes do,
  /// /media/file_<file id>.mpg, then by the file's own address.
  Future<(String?, String)> _playFiles(List<Map> files, bool download) async {
    var err = '';
    for (final f in files.where((f) => f['series'] is! List).take(4)) {
      final id = '${f['id'] ?? ''}';
      final tries = [if (id.isNotEmpty) '/media/file_$id.mpg', if ('${f['cmd'] ?? ''}'.isNotEmpty) '${f['cmd']}'];
      for (final c in tries) {
        final (link, e) = await _create(c, null, download);
        if (link != null) return (link, '');
        if (e.isNotEmpty) err = e;
      }
    }
    return (null, err);
  }

  /// Url for a movie, or for an episode when [episode] is given.
  /// [movieId] / [seasonId] let newer portals find the right file.
  Future<String> vodUrl(String cmd, {int? episode, bool direct = false, bool forDownload = false, String movieId = '', String seasonId = ''}) async {
    if (direct) return cmd;
    await connect();
    if (_isXt) {
      if (episode != null && movieId.isNotEmpty) return _xtEpisodeUrl(movieId, seasonId, episode);
      if (cmd.isNotEmpty) return cmd;
      throw PortalException("This video isn't available right now.");
    }
    var err = '';
    // 1. The classic way: the title's own command.
    if (cmd.isNotEmpty && cmd != 'null' && !(movieId.isNotEmpty && _filesOnly)) {
      final (link, e) = await _create(cmd, episode, forDownload);
      if (link != null) return link;
      err = e;
    }
    // 2. The newer way: look inside the title for its files, or the season for its episodes.
    if (movieId.isNotEmpty) {
      if (episode != null && seasonId.isNotEmpty) {
        final eps = await _listAll(movieId, seasonId: seasonId);
        final nums = _epNumbers(eps);
        Map? match;
        for (var i = 0; i < eps.length; i++) {
          if (nums[i] == episode) {
            match = eps[i];
            break;
          }
        }
        if (match == null && episode > 0 && episode <= eps.length) match = eps[episode - 1];
        if (match != null) {
          final mc = '${match['cmd'] ?? ''}';
          if (mc.isNotEmpty && mc != 'null') {
            final (link, e) = await _create(mc, null, forDownload);
            if (link != null) return link;
            if (e.isNotEmpty) err = e;
          }
          final (link, e) = await _playFiles(await _list(movieId, seasonId: seasonId, episodeId: '${match['id']}'), forDownload);
          if (link != null) {
            if (err == 'nothing_to_play') _filesOnly = true;
            return link;
          }
          // some providers name the episode itself as the file
          final (link2, e2) = await _create('/media/file_${match['id']}.mpg', null, forDownload);
          if (link2 != null) return link2;
          err = e.isNotEmpty ? e : (e2.isNotEmpty ? e2 : err);
        }
      } else {
        final (link, e) = await _playFiles(await _list(movieId), forDownload);
        if (link != null) {
          if (err == 'nothing_to_play') _filesOnly = true;
          return link;
        }
        if (e.isNotEmpty) err = e;
      }
    }
    // 3. Some titles already carry a direct address.
    final c = _cleanCmd(cmd);
    if (c.contains('://') && !c.contains('/media/')) return c;
    if (err == 'nothing_to_play') {
      throw PortalException("This video isn't available right now (the provider has no file for this title).");
    }
    throw PortalException("This video isn't available right now.${err.isNotEmpty ? ' ($err)' : ''}");
  }

  // ---------------------------------------------------------------- Xtream

  Future<dynamic> _xt(String? action, [Map<String, String> extra = const {}]) async {
    final q = {'username': Storage.xtUser, 'password': Storage.xtPass, if (action != null) 'action': action, ...extra};
    final uri = Uri.parse('$_xtBase/player_api.php').replace(queryParameters: q);
    http.Response? res;
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        res = await _client.get(uri, headers: const {'User-Agent': _xtUa}).timeout(const Duration(seconds: 40));
      } catch (_) {
        throw PortalException("Your provider didn't answer. Try again in a moment.");
      }
      if (res!.statusCode != 429 || attempt == 3) break;
      await Future.delayed(Duration(seconds: 2 << attempt));
    }
    final r = res!;
    if (r.statusCode == 401 || r.statusCode == 403) throw PortalException("Your provider didn't accept that username and password.");
    if (r.statusCode == 429) throw PortalException('Your provider is busy. Wait a few seconds and try again.');
    if (r.statusCode != 200) throw PortalException('Provider error (${r.statusCode})');
    try {
      return jsonDecode(r.body);
    } catch (_) {
      final b = r.body;
      final i = [b.indexOf('{'), b.indexOf('[')].where((x) => x >= 0).fold<int>(-1, (a, x) => a < 0 || x < a ? x : a);
      final j = b.lastIndexOf(RegExp(r'[}\]]'));
      if (i >= 0 && j > i) {
        try {
          return jsonDecode(b.substring(i, j + 1));
        } catch (_) {}
      }
      throw PortalException('Provider sent an unexpected reply');
    }
  }

  Future<dynamic> _xtOnce(String key, Future<dynamic> Function() f) {
    final hit = _xtCache[key];
    if (hit != null) return hit;
    final fut = f();
    _xtCache[key] = fut;
    fut.catchError((_) {
      _xtCache.remove(key);
      return null;
    });
    return fut;
  }

  DateTime? _xtExp;

  /// When the subscription ends (null = the provider doesn't say).
  Future<DateTime?> expiry() async {
    await connect();
    if (_isM3u) return null;
    if (_isXt) return _xtExp;
    for (final q in [
      {'type': 'account_info', 'action': 'get_main_info'},
      {'type': 'stb', 'action': 'get_profile', 'hd': '1', 'stb_type': 'MAG250', 'ver': 'ImageDescription: 0.2.18-r23-250; PORTAL version: 5.6.1'},
    ]) {
      try {
        final js = await _call(q, retry: false);
        if (q['action'] == 'get_main_info' && js is Map) {
          accountInfoText = js.entries.where((e) => e.value is! Map && e.value is! List && '${e.value}'.isNotEmpty).map((e) => '${e.key}: ${e.value}').join('  ·  ');
        }
        final d = _parseExpiry(js);
        if (d != null) return d;
      } catch (_) {}
    }
    return null;
  }

  /// What the provider said about the account (shown in Settings to help
  /// when the end date can't be read).
  String accountInfoText = '';

  static const _months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];

  static DateTime? _dateFrom(String v) {
    v = v.trim();
    if (v.isEmpty || v.startsWith('0000') || v == '0') return null;
    final n = int.tryParse(v);
    if (n != null) return n > 1000000000 ? DateTime.fromMillisecondsSinceEpoch((n > 100000000000 ? n : n * 1000)) : null;
    final iso = DateTime.tryParse(v.replaceFirst(' ', 'T'));
    if (iso != null && iso.year > 2000) return iso;
    // 2026-12-28 13:53 somewhere in the text
    var m = RegExp(r'(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2}))?').firstMatch(v);
    if (m != null) {
      return DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!),
          int.tryParse(m.group(4) ?? '') ?? 23, int.tryParse(m.group(5) ?? '') ?? 59);
    }
    // 28.12.2026 or 28/12/2026 (day first)
    m = RegExp(r'(\d{1,2})[./](\d{1,2})[./](\d{4})').firstMatch(v);
    if (m != null) return DateTime(int.parse(m.group(3)!), int.parse(m.group(2)!), int.parse(m.group(1)!), 23, 59);
    // December 28, 2026[, 1:53 pm]
    m = RegExp(r'([A-Za-z]+)\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})(?:,?\s+(\d{1,2}):(\d{2})\s*([AaPp][Mm])?)?').firstMatch(v);
    if (m != null) {
      final mi = _months.indexWhere((x) => x.startsWith(m!.group(1)!.toLowerCase().padRight(3).substring(0, 3)));
      if (mi >= 0) {
        var h = int.tryParse(m.group(4) ?? '') ?? 23;
        final mn = int.tryParse(m.group(5) ?? '') ?? 59;
        final ap = (m.group(6) ?? '').toLowerCase();
        if (ap == 'pm' && h < 12) h += 12;
        if (ap == 'am' && h == 12) h = 0;
        return DateTime(int.parse(m.group(3)!), mi + 1, int.parse(m.group(2)!), h, mn);
      }
    }
    // 28 December 2026
    m = RegExp(r'(\d{1,2})\s+([A-Za-z]+)\.?,?\s+(\d{4})').firstMatch(v);
    if (m != null) {
      final mi = _months.indexWhere((x) => x.startsWith(m!.group(2)!.toLowerCase().padRight(3).substring(0, 3)));
      if (mi >= 0) return DateTime(int.parse(m.group(3)!), mi + 1, int.parse(m.group(1)!), 23, 59);
    }
    return null;
  }

  static DateTime? _parseExpiry(dynamic js) {
    if (js is! Map) return null;
    // Likely names first, then any field whose name hints at an end date.
    const keys = ['end_date', 'expire_billing_date', 'exp_date', 'expire_date', 'expires', 'expiry', 'expire', 'tariff_expired_date', 'phone'];
    for (final k in keys) {
      final raw = '${js[k] ?? ''}'.trim();
      // "phone" sometimes holds the end date as text, sometimes a real phone number.
      if (k == 'phone' && RegExp(r'^[+\d\s()-]+$').hasMatch(raw)) continue;
      final d = _dateFrom(raw);
      if (d != null) return d;
    }
    for (final e in js.entries) {
      final k = '${e.key}'.toLowerCase();
      if (!(k.contains('exp') || k.contains('end') || k.contains('till') || k.contains('valid') || k.contains('billing'))) continue;
      final d = e.value is Map ? _parseExpiry(e.value) : _dateFrom('${e.value ?? ''}');
      if (d != null) return d;
    }
    return null;
  }

  Future<void> _xtLogin() async {
    var u = Storage.xtUrl.trim();
    if (!u.startsWith('http')) u = 'http://$u';
    final p = Uri.parse(u);
    _xtBase = '${p.scheme}://${p.host}${p.hasPort ? ':${p.port}' : ''}';
    final js = await _xt(null);
    final ui = js is Map ? js['user_info'] : null;
    if (ui is! Map || '${ui['auth'] ?? 1}' == '0') throw PortalException("Your provider didn't accept that username and password.");
    final st = '${ui['status'] ?? 'Active'}';
    if (st.toLowerCase() != 'active' && st.isNotEmpty) throw PortalException('Your provider says this account is ${st.toLowerCase()}.');
    final ex = int.tryParse('${ui['exp_date'] ?? ''}');
    _xtExp = ex != null && ex > 0 ? DateTime.fromMillisecondsSinceEpoch(ex * 1000) : null;
    final f = ui['allowed_output_formats'];
    final fmts = f is List ? f.map((e) => '$e').toList() : <String>[];
    _xtFmt = fmts.isEmpty || fmts.contains('ts') ? 'ts' : fmts.first;
  }

  String get _xtAuth => '${Uri.encodeComponent(Storage.xtUser)}/${Uri.encodeComponent(Storage.xtPass)}';

  List<Genre> _xtCats(dynamic js) => [
        if (js is List)
          for (final c in js)
            if (c is Map) Genre('${c['category_id']}', '${c['category_name'] ?? ''}')
      ];

  Future<List<Genre>> _xtLiveGenres() async => _xtCats(await _xtOnce('lcats', () => _xt('get_live_categories')));

  Future<List<Channel>> _xtChannels() async {
    final js = await _xtOnce('live', () => _xt('get_live_streams'));
    final out = <Channel>[];
    if (js is List) {
      var i = 0;
      for (final c in js) {
        i++;
        if (c is! Map) continue;
        final id = '${c['stream_id']}';
        out.add(Channel(
          id: id,
          name: '${c['name'] ?? ''}',
          number: int.tryParse('${c['num']}') ?? i,
          cmd: '$_xtBase/live/$_xtAuth/$id.$_xtFmt',
          genreId: '${c['category_id'] ?? ''}',
          logo: '${c['stream_icon'] ?? ''}',
          direct: true,
          archiveDays: _archiveDays(c['tv_archive'], c['tv_archive_duration'], hours: false),
        ));
      }
    }
    return out;
  }

  Future<List<EpgItem>> _xtEpg(Channel ch) async {
    try {
      final js = await _xt('get_short_epg', {'stream_id': ch.id, 'limit': '4'});
      final l = js is Map ? js['epg_listings'] : null;
      final out = <EpgItem>[];
      if (l is List) {
        for (final e in l) {
          if (e is! Map) continue;
          var t = '${e['title'] ?? ''}';
          try {
            t = utf8.decode(base64.decode(t));
          } catch (_) {}
          out.add(EpgItem(t, _ts(e['start_timestamp']), _ts(e['stop_timestamp'])));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<VodItem>> _xtItems(bool series, String cat) async {
    final key = '${series ? 's' : 'v'}|$cat';
    final js = await _xtOnce(key, () => _xt(series ? 'get_series' : 'get_vod_streams', cat == '*' || cat.isEmpty ? const {} : {'category_id': cat}));
    final out = <VodItem>[];
    if (js is List) {
      for (final m in js) {
        if (m is! Map) continue;
        if (series) {
          final y = '${m['releaseDate'] ?? m['year'] ?? ''}';
          out.add(VodItem(id: '${m['series_id']}', name: '${m['name'] ?? ''}', cmd: '', poster: '${m['cover'] ?? ''}', year: y.length >= 4 ? y.substring(0, 4) : y, description: '${m['plot'] ?? ''}', isSeries: true));
        } else {
          final id = '${m['stream_id']}';
          final ext = '${m['container_extension'] ?? 'mp4'}';
          out.add(VodItem(id: id, name: '${m['name'] ?? ''}', cmd: '$_xtBase/movie/$_xtAuth/$id.$ext', poster: '${m['stream_icon'] ?? ''}', year: '${m['year'] ?? ''}', direct: true, added: int.tryParse('${m['added']}') ?? 0));
        }
      }
    }
    return out;
  }

  Future<Map<String, List<Map>>> _xtShow(String id) async {
    final js = await _xtOnce('show|$id', () => _xt('get_series_info', {'series_id': id}));
    var eps = js is Map ? js['episodes'] : null;
    final out = <String, List<Map>>{};
    if (eps is List) {
      for (var i = 0; i < eps.length; i++) {
        final l = eps[i];
        if (l is List) out['${i + 1}'] = l.whereType<Map>().toList();
      }
    } else if (eps is Map) {
      eps.forEach((k, v) {
        if (v is List) out['$k'] = v.whereType<Map>().toList();
      });
    }
    return out;
  }

  static List<int> _xtNums(List<Map> l) {
    final nums = <int>[];
    for (var i = 0; i < l.length; i++) {
      var n = int.tryParse('${l[i]['episode_num']}') ?? i + 1;
      if (nums.contains(n)) n = nums.reduce((a, b) => a > b ? a : b) + 1;
      nums.add(n);
    }
    return nums;
  }

  Future<List<Season>> _xtSeasons(VodItem show) async {
    final m = await _xtShow(show.id);
    final keys = m.keys.toList()..sort((a, b) => (int.tryParse(a) ?? 999).compareTo(int.tryParse(b) ?? 999));
    return [for (final k in keys) _xtSeason(k, m[k]!)];
  }

  static Season _xtSeason(String k, List<Map> l) {
    final nums = _xtNums(l);
    final pairs = [for (var i = 0; i < l.length; i++) MapEntry(nums[i], l[i])]..sort((a, b) => a.key.compareTo(b.key));
    return Season(k, 'Season $k', '', pairs.isEmpty ? const [1] : [for (final p in pairs) p.key],
        titles: {for (final p in pairs) '${p.key}': '${p.value['title'] ?? ''}'});
  }

  Future<String> _xtEpisodeUrl(String showId, String season, int ep) async {
    final m = await _xtShow(showId);
    final l = m[season] ?? const <Map>[];
    final nums = _xtNums(l);
    Map? pick;
    for (var i = 0; i < l.length; i++) {
      if (nums[i] == ep) {
        pick = l[i];
        break;
      }
    }
    if (pick == null && ep > 0 && ep <= l.length) pick = l[ep - 1];
    if (pick == null) throw PortalException("Couldn't find that episode.");
    return '$_xtBase/series/$_xtAuth/${pick['id']}.${pick['container_extension'] ?? 'mp4'}';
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
