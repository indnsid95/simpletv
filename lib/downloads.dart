import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'portal.dart';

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

  static Future<Directory> folder() async {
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

  static String _safe(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();

  Future<void> _run(DownloadTask t) async {
    IOSink? sink;
    File? file;
    try {
      final url = await t.resolveUrl!();
      final lower = url.toLowerCase();
      if (lower.contains('.m3u8')) {
        throw PortalException("This one can't be saved: your provider streams it in pieces (HLS).");
      }
      final req = http.Request('GET', Uri.parse(url));
      req.headers.addAll(Portal.instance.streamHeaders);
      final res = await _client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200 && res.statusCode != 206) {
        throw PortalException('Provider refused the download (${res.statusCode}).');
      }
      final ct = (res.headers['content-type'] ?? '').toLowerCase();
      if (ct.contains('mpegurl')) {
        throw PortalException("This one can't be saved: your provider streams it in pieces (HLS).");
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
