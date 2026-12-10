import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';
import 'storage.dart';

const int kDiscoveryPort = 8767;

class UpdateInfo {
  final int build;
  final String downloadUrl;
  final String source; // 'home' or 'github'
  final String from; // computer name or 'GitHub'
  const UpdateInfo(this.build, this.downloadUrl, this.source, this.from);
}

class HomeServer {
  final String ip;
  final int port;
  final String name;
  const HomeServer(this.ip, this.port, this.name);
  String get base => 'http://$ip:$port';
}

/// Finds updates in two places:
///  1. Your home: a computer on the same Wi-Fi running SimpleTV with
///     "Share updates with my home" switched on.
///  2. GitHub: the latest Release your repository built.
class Updater {
  static String get platformKey {
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux';
    if (Platform.isIOS) return 'iphone'; // the .ipa: install it again with Sideloadly / AltStore
    return '';
  }

  /// Asks the home network "is a SimpleTV sharing computer here?"
  static Future<List<HomeServer>> discover({Duration wait = const Duration(milliseconds: 1500)}) async {
    final found = <String, HomeServer>{};
    RawDatagramSocket? s;
    try {
      s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      s.broadcastEnabled = true;
      s.send(utf8.encode('SIMPLETV_DISCOVER'), InternetAddress('255.255.255.255'), kDiscoveryPort);
      final done = Completer<void>();
      final timer = Timer(wait, () {
        if (!done.isCompleted) done.complete();
      });
      final sub = s.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final d = s!.receive();
        if (d == null) return;
        try {
          final j = jsonDecode(utf8.decode(d.data)) as Map<String, dynamic>;
          if (j['simpletv'] != null) {
            final port = int.tryParse('${j['port']}') ?? 8766;
            found['${d.address.address}:$port'] = HomeServer(d.address.address, port, '${j['name'] ?? d.address.address}');
          }
        } catch (_) {}
      });
      await done.future;
      timer.cancel();
      await sub.cancel();
    } catch (_) {
    } finally {
      s?.close();
    }
    // A computer you typed in yourself (Settings) is checked too.
    final manual = Storage.homeServer;
    if (manual.isNotEmpty) {
      final parts = manual.split(':');
      final ip = parts.first.trim();
      final port = parts.length > 1 ? int.tryParse(parts[1]) ?? 8766 : 8766;
      found.putIfAbsent('$ip:$port', () => HomeServer(ip, port, ip));
    }
    return found.values.toList();
  }

  static Future<UpdateInfo?> _fromHome() async {
    UpdateInfo? best;
    for (final srv in await discover()) {
      try {
        final res = await http.get(Uri.parse('${srv.base}/manifest.json')).timeout(const Duration(seconds: 5));
        if (res.statusCode != 200) continue;
        final j = jsonDecode(res.body) as Map<String, dynamic>;
        final b = (j['builds'] as Map?)?[platformKey];
        if (b is! Map) continue;
        final build = int.tryParse('${b['build']}') ?? 0;
        if (build > kAppBuild && (best == null || build > best.build)) {
          best = UpdateInfo(build, '${srv.base}/files/$platformKey', 'home', '${j['name'] ?? srv.name}');
        }
      } catch (_) {}
    }
    return best;
  }

  static Future<UpdateInfo?> _fromGithub() async {
    if (kGithubRepo.isEmpty) return null;
    try {
      final res = await http
          .get(Uri.parse('https://api.github.com/repos/$kGithubRepo/releases/latest'),
              headers: {'Accept': 'application/vnd.github+json', 'User-Agent': 'SimpleTV'})
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      final build = int.tryParse('${j['tag_name'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      if (build <= kAppBuild) return null;
      UpdateInfo? found;
      for (final a in (j['assets'] as List?) ?? const []) {
        final name = '${a['name']}'.toLowerCase();
        if (!name.contains(platformKey)) continue;
        final info = UpdateInfo(build, '${a['browser_download_url']}', 'github', 'GitHub');
        // On Linux the one-file AppImage is preferred over the .tar.gz.
        if (name.endsWith('.appimage')) return info;
        found ??= info;
      }
      return found;
    } catch (_) {}
    return null;
  }

  /// Home first (fast, no internet needed), then GitHub. Newest wins.
  static Future<UpdateInfo?> check() async {
    if (platformKey.isEmpty) return null;
    final results = await Future.wait([_fromHome(), _fromGithub()]);
    UpdateInfo? best;
    for (final r in results) {
      if (r != null && (best == null || r.build > best.build || (r.build == best.build && r.source == 'home'))) best = r;
    }
    return best;
  }

  static Future<void> checkAndPrompt(BuildContext context, {bool tellIfNone = false}) async {
    final info = await check();
    if (!context.mounted) return;
    if (info == null) {
      if (tellIfNone) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("You're on the latest version.")));
      }
      return;
    }
    final where = info.source == 'home' ? 'from ${info.from} on your home network' : 'from GitHub';
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Update available (1.0.${info.build})'),
        content: Text(Platform.isAndroid
            ? 'A newer version is ready $where. Tap Update, then open the downloaded file and tap Install.'
            : 'A newer version is ready $where. Tap Update to download it, then replace your old copy.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Later')),
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(c, true), child: const Text('Update')),
        ],
      ),
    );
    if (go == true) {
      await launchUrl(Uri.parse(info.downloadUrl), mode: LaunchMode.externalApplication);
    }
  }
}
