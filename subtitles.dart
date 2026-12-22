import 'dart:convert';

import 'package:http/http.dart' as http;

import 'storage.dart';

/// One subtitle found online.
class SubResult {
  final String fileId;
  final String name;
  final String language;
  final int downloads;
  const SubResult(this.fileId, this.name, this.language, this.downloads);
}

/// Subtitles from OpenSubtitles.com (free account + API key in Settings).
class OnlineSubtitles {
  static const _base = 'https://api.opensubtitles.com/api/v1';

  static bool get ready => Storage.subsKey.isNotEmpty;

  static Map<String, String> get _headers => {
        'Api-Key': Storage.subsKey,
        'User-Agent': 'SimpleTV v1.0',
        'Accept': 'application/json',
      };

  /// Turns "Friends · S1 E5" / "Agni 4K" / "Movie (2019) [English]" into a
  /// clean name, year, season and episode.
  static ({String name, int? year, int? season, int? episode}) parse(String title) {
    var t = title;
    int? season, episode, year;
    final se = RegExp(r'S(\d{1,2})\s*E(\d{1,3})', caseSensitive: false).firstMatch(t);
    if (se != null) {
      season = int.parse(se.group(1)!);
      episode = int.parse(se.group(2)!);
      t = t.substring(0, se.start);
    }
    t = t.split(' · ').first;
    final y = RegExp(r'\b(19\d\d|20\d\d)\b').firstMatch(t);
    if (y != null) {
      year = int.parse(y.group(1)!);
      t = t.replaceFirst(y.group(0)!, ' ');
    }
    t = t
        .replaceAll(RegExp(r'[\[\(][^\]\)]*[\]\)]'), ' ')
        .replaceAll(RegExp(r'\b(4k|uhd|hdr|fhd|hd|1080p|720p|2160p|multi|dual audio|hindi|english|dubbed|cam)\b', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'[|_.\-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return (name: t, year: year, season: season, episode: episode);
  }

  static Future<List<SubResult>> search(String title, {String? language}) async {
    final p = parse(title);
    final q = <String, String>{
      'query': p.name,
      'languages': language ?? Storage.subsLang,
      if (p.season != null) 'season_number': '${p.season}',
      if (p.episode != null) 'episode_number': '${p.episode}',
      if (p.year != null && p.season == null) 'year': '${p.year}',
      'type': p.season != null ? 'episode' : 'all',
    };
    final r = await http.get(Uri.parse('$_base/subtitles').replace(queryParameters: q), headers: _headers).timeout(const Duration(seconds: 20));
    if (r.statusCode == 401 || r.statusCode == 403) throw Exception('OpenSubtitles didn\'t accept the API key in Settings.');
    if (r.statusCode != 200) throw Exception('OpenSubtitles is busy (${r.statusCode}). Try again later.');
    final js = jsonDecode(r.body);
    final out = <SubResult>[];
    for (final d in (js is Map ? js['data'] : null) as List? ?? const []) {
      final a = d is Map ? d['attributes'] : null;
      if (a is! Map) continue;
      final files = a['files'];
      if (files is! List || files.isEmpty || files.first is! Map) continue;
      out.add(SubResult(
        '${(files.first as Map)['file_id']}',
        '${a['release'] ?? (files.first as Map)['file_name'] ?? p.name}',
        '${a['language'] ?? ''}',
        (a['download_count'] as num?)?.toInt() ?? 0,
      ));
    }
    out.sort((a, b) => b.downloads.compareTo(a.downloads));
    return out;
  }

  /// The subtitle text (SRT / WebVTT).
  static Future<String> download(String fileId) async {
    final r = await http
        .post(Uri.parse('$_base/download'), headers: {..._headers, 'Content-Type': 'application/json'}, body: jsonEncode({'file_id': int.tryParse(fileId) ?? fileId}))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 406 || r.statusCode == 429) throw Exception("Today's free subtitle downloads are used up. Try again tomorrow.");
    if (r.statusCode != 200) throw Exception("Couldn't get that subtitle (${r.statusCode}).");
    final link = (jsonDecode(r.body) as Map)['link'];
    if (link == null) throw Exception("Couldn't get that subtitle.");
    final f = await http.get(Uri.parse('$link')).timeout(const Duration(seconds: 30));
    return utf8.decode(f.bodyBytes, allowMalformed: true);
  }
}
