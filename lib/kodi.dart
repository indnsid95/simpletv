import 'dart:io';

import 'package:android_intent_plus/android_intent.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens Kodi if it's installed. Returns a message to show when it isn't.
Future<String?> openKodi() async {
  try {
    if (Platform.isAndroid) {
      // Kodi's app on Android TV boxes, Fire TV and phones.
      const intent = AndroidIntent(
        action: 'android.intent.action.MAIN',
        category: 'android.intent.category.LAUNCHER',
        package: 'org.xbmc.kodi',
        componentName: 'org.xbmc.kodi.Splash',
      );
      await intent.launch();
      return null;
    }
    if (Platform.isLinux) {
      for (final cmd in const [
        ['kodi'],
        ['flatpak', 'run', 'tv.kodi.Kodi'],
        ['snap', 'run', 'kodi'],
      ]) {
        try {
          await Process.start(cmd.first, cmd.sublist(1), mode: ProcessStartMode.detached);
          return null;
        } catch (_) {}
      }
    } else if (Platform.isWindows) {
      for (final p in [
        '${Platform.environment['ProgramFiles'] ?? r'C:\Program Files'}\\Kodi\\kodi.exe',
        '${Platform.environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)'}\\Kodi\\kodi.exe',
      ]) {
        if (File(p).existsSync()) {
          await Process.start(p, const [], mode: ProcessStartMode.detached);
          return null;
        }
      }
    } else if (Platform.isMacOS) {
      final r = await Process.run('open', const ['-a', 'Kodi']);
      if (r.exitCode == 0) return null;
    }
  } catch (_) {}
  return "Kodi isn't installed here. Get it free at kodi.tv (on Android TV / Fire TV: from the app store or Downloader), then try again.";
}

/// Opens a web browser. On Linux, offers to install Chromium if none is there.
/// Returns a message to show, or null when the browser opened.
Future<String?> openBrowser({bool installIfMissing = false}) async {
  const home = 'https://www.google.com';
  try {
    if (Platform.isLinux) {
      for (final cmd in const [
        ['chromium', '--start-maximized', home],
        ['chromium-browser', '--start-maximized', home],
        ['google-chrome', '--start-maximized', home],
        ['flatpak', 'run', 'org.chromium.Chromium', home],
        ['firefox', home],
      ]) {
        try {
          final p = await Process.start(cmd.first, cmd.sublist(1), mode: ProcessStartMode.detached);
          if (p.pid > 0 && cmd.first != 'flatpak') return null;
          if (cmd.first == 'flatpak') {
            // flatpak starts even when Chromium isn't installed: check it is.
            final r = await Process.run('flatpak', const ['info', 'org.chromium.Chromium']);
            if (r.exitCode == 0) return null;
          }
        } catch (_) {}
      }
      if (!installIfMissing) return 'NO_BROWSER';
      // Install Chromium for this user only (no admin password needed).
      try {
        await Process.run('flatpak', const ['remote-add', '--user', '--if-not-exists', 'flathub', 'https://dl.flathub.org/repo/flathub.flatpakrepo']);
        await Process.start('flatpak', const ['install', '--user', '-y', '--noninteractive', 'flathub', 'org.chromium.Chromium'], mode: ProcessStartMode.detached);
        return 'Installing Chromium… This takes a few minutes. Then press Open web browser again.';
      } catch (_) {
        return "Couldn't install Chromium here. In a terminal, type: sudo apt install chromium";
      }
    }
    if (Platform.isWindows) {
      await Process.start('cmd', const ['/c', 'start', '', home], mode: ProcessStartMode.detached);
      return null;
    }
    if (Platform.isMacOS) {
      await Process.run('open', const [home]);
      return null;
    }
    // Android / iPhone: the device's own browser.
    final ok = await launchUrl(Uri.parse(home), mode: LaunchMode.externalApplication);
    if (ok) return null;
  } catch (_) {}
  return Platform.isAndroid
      ? 'No web browser on this device. Install one from the app store (Fire TV: Silk Browser; Android TV: for example TV Bro), then try again.'
      : "Couldn't open a web browser.";
}
