import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'portal.dart';
import 'storage.dart';

enum DlStatus { queued, downloading, done, failed, cancelled }

class DownloadTask {
  final String id;
  final String title; // e.g. "S1 E3" or movie name
  final String group; // show name, or "Movies"
  final Future<String> Function()? resolveUrl;
  DlStatus status;
  int received = 0;
  int total = 0;
  String filePath;
  String error = '';
  bool _cancel = false;

  DownloadTask({
    required this.id,
    required this.title,
    required this.group,
    this.resolveUrl,
    this.status = DlStatus.queued,
    this.filePath = '',
  });

  double? get progress => total > 0 ? received / total : null;

  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'group': group, 'path': filePath};

  static DownloadTask fromJson(Map<String, dynamic> j) => DownloadTask(
        id: '${j['id']}',
        title: '${j['title']}',
        group: '${j['group']}',
        status: DlStatus.done,
        filePath: '${j['path']}',
      );
}

/// Simple download queue: up to [maxParallel] at once, the rest wait their turn.
class Downloads extends ChangeNotifier {
  Downloads._();
  static final Downloads instance = Downloads._();

  static const maxParallel = 2;
  final List<DownloadTask> tasks = [];
  final http.Client _client = http.Client();
  int _running = 0;

  Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('downloads');
    if (raw == null) return;
    try {
      final list = jsonDecode(raw) as List;
      for (final j in list) {
        final t = DownloadTask.fromJson(Map<String, dynamic>.from(j as Map));
        if (File(t.filePath).existsSync()) tasks.add(t);
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    final done = tasks.where((t) => t.status == DlStatus.done).map((t) => t.toJson()).toList();
    await p.setString('downloads', jsonEncode(done));
  }

  bool has(String id) => tasks.any((t) => t.id == id && t.status != DlStatus.failed && t.status != DlStatus.cancelled);

  /// Adds a download. Returns false if it's already in the list.
  bool add({required String id, required String title, required String group, required Future<String> Function() resolveUrl}) {
    if (has(id)) return false;
    tasks.removeWhere((t) => t.id == id);
    tasks.add(DownloadTask(id: id, title: title, group: group, resolveUrl: resolveUrl));
    notifyListeners();
    _pump();
    return true;
  }

  void cancel(DownloadTask t) {
    if (t.status == DlStatus.queued) {
      t.status = DlStatus.cancelled;
      notifyListeners();
    } else if (t.status == DlStatus.downloading) {
      t._cancel = true;
    }
  }

  Future<void> remove(DownloadTask t) async {
    cancel(t);
    if (t.status == DlStatus.done && t.filePath.isNotEmpty) {
      try {
        await File(t.filePath).delete();
      } catch (_) {}
    }
    tasks.remove(t);
    notifyListeners();
    await _save();
  }

  void retry(DownloadTask t) {
    if (t.status == DlStatus.failed || t.status == DlStatus.cancelled) {
      t.status = DlStatus.queued;
      t.error = '';
      t._cancel = false;
      t.received = 0;
      t.total = 0;
      notifyListeners();
      _pump();
    }
  }

  void _pump() {
    while (_running < maxParallel) {
      final next = tasks.where((t) => t.status == DlStatus.queued).firstOrNull;
      if (next == null) return;
      _running++;
      next.status = DlStatus.downloading;
      notifyListeners();
      _run(next).whenComplete(() {
        _running--;
        notifyListeners();
        _save();
        _pump();
      });
    }
  }

  /// The chosen download folder, or the app's own folder if it can't be used.
  static Future<Directory> folder() async {
    final chosen = Storage.downloadDir;
    if (chosen.isNotEmpty && await canWrite(chosen)) return Directory(chosen);
    return defaultFolder();
  }

  /// True if files can be saved in [path] (it's made if missing).
  static Future<bool> canWrite(String path) async {
    try {
      final d = Directory(path);
      if (!d.existsSync()) d.createSync(recursive: true);
      final f = File('${d.path}${Platform.pathSeparator}.simpletv-test');
      await f.writeAsString('ok');
      await f.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Places downloads can go on this device: (name, folder).
  static Future<List<(String, String)>> places() async {
    final out = <(String, String)>[];
    final sep = Platform.pathSeparator;
    final def = await defaultFolder();
    out.add(('This device (app storage)', def.path));
    if (Platform.isAndroid) {
      out.add(("Phone's Download folder", '/storage/emulated/0/Download/SimpleTV'));
      try {
        // Every storage: the first is the phone itself, the others are SD cards / USB sticks.
        final all = await getExternalStorageDirectories() ?? const <Directory>[];
        for (var i = 1; i < all.length; i++) {
          final parts = all[i].path.split('/');
          final volume = parts.length > 2 ? parts[2] : 'drive $i';
          out.add(('USB stick / SD card ($volume)', '${all[i].path}${sep}SimpleTV'));
        }
      } catch (_) {}
    } else {
      try {
        final docs = await getApplicationDocumentsDirectory();
        out.add(('Documents folder', '${docs.path}${sep}SimpleTV'));
      } catch (_) {}
    }
    return out;
  }

  static Future<Directory> defaultFolder() async {
    Directory? base;
    try {
      if (Platform.isAndroid) {
        base = await getExternalStorageDirectory();
      } else {
        base = await getDownloadsDirectory();
      }
    } catch (_) {}
    base ??= await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}SimpleTV');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  Future<List<int>> _get(String url, {int tries = 4}) async {
    Object? err;
    for (var i = 0; i < tries; i++) {
      try {
        final r = await _client.get(Uri.parse(url), headers: Portal.instance.streamHeaders).timeout(const Duration(seconds: 40));
        if (r.statusCode == 200 || r.statusCode == 206) return r.bodyBytes;
        err = PortalException('Provider refused the download (${r.statusCode}).');
        if (r.statusCode == 401 || r.statusCode == 403 || r.statusCode == 404 || r.statusCode == 410) break;
      } catch (e) {
        err = e;
      }
      await Future.delayed(Duration(seconds: 1 + i * 2));
    }
    throw err ?? PortalException('Download failed.');
  }

  /// Streams that come in pieces (HLS): fetch every piece in order and
  /// join them into one video file (best quality).
  Future<void> _hls(DownloadTask t, String url) async {
    var base = Uri.parse(url);
    var text = utf8.decode(await _get(url), allowMalformed: true);
    if (text.contains('#EXT-X-STREAM-INF')) {
      final lines = const LineSplitter().convert(text);
      String? best;
      var bw = -1;
      for (var i = 0; i < lines.length; i++) {
        if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
        final m = RegExp(r'BANDWIDTH=(\d+)').firstMatch(lines[i]);
        final b = m != null ? int.parse(m.group(1)!) : 0;
        final next = lines.skip(i + 1).map((x) => x.trim()).firstWhere((x) => x.isNotEmpty && !x.startsWith('#'), orElse: () => '');
        if (next.isNotEmpty && b > bw) {
          best = next;
          bw = b;
        }
      }
      if (best == null) throw PortalException('Your provider sent an empty stream list.');
      base = base.resolve(best);
      text = utf8.decode(await _get(base.toString()), allowMalformed: true);
    }
    if (RegExp(r'#EXT-X-KEY:.*METHOD=(?!NONE)').hasMatch(text)) {
      throw PortalException("This one can't be saved: your provider locks (encrypts) it.");
    }
    final initM = RegExp(r'#EXT-X-MAP:.*URI="([^"]+)"').firstMatch(text);
    final segs = const LineSplitter()
        .convert(text)
        .map((x) => x.trim())
        .where((x) => x.isNotEmpty && !x.startsWith('#'))
        .map((x) => base.resolve(x).toString())
        .toList();
    if (segs.isEmpty) throw PortalException('Your provider sent an empty stream.');
    final root = await folder();
    final dir = Directory('${root.path}${Platform.pathSeparator}${_safe(t.group)}');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}${_safe(t.title)}${initM != null ? '.mp4' : '.ts'}');
    final sink = file.openWrite();
    try {
      if (initM != null) sink.add(await _get(base.resolve(initM.group(1)!).toString()));
      // Fetch a few pieces at a time, write them in order.
      final ahead = <Future<List<int>>>[];
      var next = 0;
      while (ahead.length < 4 && next < segs.length) {
        ahead.add(_get(segs[next++]));
      }
      var n = 0;
      var lastNotify = DateTime.now();
      while (ahead.isNotEmpty) {
        if (t._cancel) break;
        final data = await ahead.removeAt(0);
        sink.add(data);
        n++;
        t.received += data.length;
        t.total = (t.received / n * segs.length).round();
        if (next < segs.length) ahead.add(_get(segs[next++]));
        final now = DateTime.now();
        if (now.difference(lastNotify).inMilliseconds > 400) {
          lastNotify = now;
          notifyListeners();
        }
      }
      for (final f in ahead) {
        f.ignore();
      }
      await sink.flush();
      await sink.close();
    } catch (e) {
      await sink.close();
      try {
        await file.delete();
      } catch (_) {}
      rethrow;
    }
    if (t._cancel) {
      t.status = DlStatus.cancelled;
      try {
        await file.delete();
      } catch (_) {}
    } else {
      t.total = t.received;
      t.filePath = file.path;
      t.status = DlStatus.done;
    }
  }

  static String _safe(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();

  Future<void> _run(DownloadTask t) async {
    IOSink? sink;
    File? file;
    try {
      final url = await t.resolveUrl!();
      final lower = url.toLowerCase();
      if (lower.split('?').first.endsWith('.m3u8')) {
        await _hls(t, url);
        return;
      }
      final req = http.Request('GET', Uri.parse(url));
      req.headers.addAll(Portal.instance.streamHeaders);
      final res = await _client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200 && res.statusCode != 206) {
        throw PortalException('Provider refused the download (${res.statusCode}).');
      }
      final ct = (res.headers['content-type'] ?? '').toLowerCase();
      if (ct.contains('mpegurl')) {
        await res.stream.drain<void>();
        await _hls(t, url);
        return;
      }
      t.total = res.contentLength ?? 0;

      var ext = '.mp4';
      final m = RegExp(r'\.(mp4|mkv|avi|mov|ts|m4v|webm)(\?|$)').firstMatch(lower);
      if (m != null) ext = '.${m.group(1)}';

      final root = await folder();
      final dir = Directory('${root.path}${Platform.pathSeparator}${_safe(t.group)}');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      file = File('${dir.path}${Platform.pathSeparator}${_safe(t.title)}$ext');
      sink = file.openWrite();

      var lastNotify = DateTime.now();
      await for (final chunk in res.stream) {
        if (t._cancel) break;
        sink.add(chunk);
        t.received += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastNotify).inMilliseconds > 400) {
          lastNotify = now;
          notifyListeners();
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (t._cancel) {
        t.status = DlStatus.cancelled;
        try {
          await file.delete();
        } catch (_) {}
      } else {
        t.filePath = file.path;
        t.status = DlStatus.done;
      }
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (file != null && file.existsSync()) await file.delete();
      } catch (_) {}
      t.status = DlStatus.failed;
      t.error = e is PortalException ? e.message : 'Download failed. Check your connection and try again.';
    }
  }
}
