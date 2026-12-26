import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../downloads.dart';
import '../kodi.dart';
import '../players.dart';
import '../portal.dart';
import '../storage.dart';
import '../subtitles.dart';
import '../remote_keys.dart';
import '../updater.dart';
import '../weather.dart';
import '../theme.dart';
import 'home_screen.dart';
import 'setup_screen.dart';

class SettingsTab extends StatefulWidget {
  const SettingsTab({super.key});

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  String _folder = '';
  String _home = 'Tap to look for one on your Wi-Fi';

  Future<void> _findHome() async {
    setState(() => _home = 'Looking on your Wi-Fi…');
    final list = await Updater.discover();
    if (!mounted) return;
    setState(() => _home = list.isEmpty
        ? 'None found. Turn on "Share updates with my home" in SimpleTV on a computer.'
        : 'Found: ${list.map((s) => '${s.name} (${s.ip})').join(', ')}');
  }

  Future<void> _editHome() async {
    final c = TextEditingController(text: Storage.homeServer);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Home update computer'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Only needed if it isn\'t found on its own. Type the address shown in SimpleTV on that computer.',
              style: TextStyle(color: AppColors.muted)),
          const SizedBox(height: 12),
          TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: '192.168.1.20:8766')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    await Storage.setHomeServer(v);
    _findHome();
  }

  Future<void> _subtitleSettings() async {
    final key = TextEditingController(text: Storage.subsKey), lang = TextEditingController(text: Storage.subsLang);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Subtitles from the internet'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('1. Make a free account at opensubtitles.com\n2. In your profile, open "API consumers" and create a key\n3. Paste the key here', style: TextStyle(height: 1.5)),
          const SizedBox(height: 12),
          TextField(controller: key, autocorrect: false, decoration: const InputDecoration(labelText: 'OpenSubtitles API key')),
          const SizedBox(height: 10),
          TextField(controller: lang, autocorrect: false, decoration: const InputDecoration(labelText: 'Language code (en, es, fr, hi, ar…)')),
          const SizedBox(height: 8),
          const Text('The free plan allows a few downloads a day.', style: TextStyle(color: AppColors.muted, fontSize: 13)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel', style: TextStyle(color: Colors.white))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    await Storage.setSubsKey(key.text);
    await Storage.setSubsLang(lang.text.isEmpty ? 'en' : lang.text);
    if (mounted) setState(() {});
  }

  Future<void> _addSite() async {
    final name = TextEditingController(), url = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Add a website'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Name (shown on the tile)')),
          const SizedBox(height: 10),
          TextField(controller: url, keyboardType: TextInputType.url, autocorrect: false, decoration: const InputDecoration(labelText: 'Address', hintText: 'https://…')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel', style: TextStyle(color: Colors.white))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Add')),
        ],
      ),
    );
    final n = name.text.trim(), u = url.text.trim();
    if (ok != true || u.isEmpty) return;
    await Storage.setSites([...Storage.sites, {'name': n.isEmpty ? Uri.tryParse(u.startsWith('http') ? u : 'https://$u')?.host ?? u : n, 'url': u}]);
    if (mounted) {
      setState(() {});
      toast(context, 'Added. It has its own tile on the home screen now.');
    }
  }

  // Where downloads go: the app's storage, the Download folder, a USB stick / SD card, or any folder.
  Future<void> _pickDownloadPlace() async {
    final places = await Downloads.places();
    if (!mounted) return;
    final current = _folder;
    final id = await showFolderPicker(context, title: 'DOWNLOAD LOCATION', selected: current, folders: [
      for (final p in places) (p.$2, p.$1),
      ('__type__', 'Type a folder…'),
    ]);
    if (id == null || !mounted) return;
    var path = id;
    if (id == '__type__') {
      final c = TextEditingController(text: current);
      final v = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.surface,
          title: const Text('Download folder'),
          content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: '/storage/XXXX-XXXX/Movies')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Use this folder')),
          ],
        ),
      );
      if (v == null || v.isEmpty || !mounted) return;
      path = v;
    }
    if (!await Downloads.canWrite(path)) {
      if (mounted) toast(context, "SimpleTV can't save files there. Pick another place.");
      return;
    }
    final def = (await Downloads.defaultFolder()).path;
    await Storage.setDownloadDir(path == def ? '' : path);
    if (!mounted) return;
    setState(() => _folder = path);
    toast(context, 'New downloads will be saved in $path');
  }

  @override
  void initState() {
    super.initState();
    Downloads.folder().then((d) {
      if (mounted) setState(() => _folder = d.path);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      // Quick fixes, always at the top.
      Row(children: [
        Expanded(child: _bigAction(Icons.refresh, 'Reload portal', 'Reconnects to your provider', _reloadPortal, first: true)),
        const SizedBox(width: 10),
        Expanded(child: _bigAction(Icons.restart_alt, 'Restart app', 'Starts SimpleTV fresh', _restartApp)),
        const SizedBox(width: 10),
        Expanded(child: _bigAction(Icons.power_settings_new, 'Exit app', 'Stops everything and closes', _exitApp)),
      ]),
      const SizedBox(height: 22),
      _heading('My provider', Icons.account_circle_outlined),
      _section([
        // Subscription end date (and what the provider says, if it can't be read).
        FutureBuilder<DateTime?>(
          future: Portal.instance.expiry().catchError((_) => null),
          builder: (context, snap) {
            final d = snap.data;
            String sub;
            if (snap.connectionState != ConnectionState.done) {
              sub = 'Checking…';
            } else if (d != null) {
              final left = d.difference(DateTime.now());
              final days = left.isNegative ? 0 : (left.inHours / 24).ceil();
              sub = left.isNegative ? 'Expired on ${d.toLocal()}'.split('.').first : 'Ends ${'${d.toLocal()}'.split('.').first}  ·  $days day${days == 1 ? '' : 's'} left';
            } else {
              final info = Portal.instance.accountInfoText;
              sub = info.isEmpty
                  ? "Your provider didn't send an end date."
                  : "Couldn't read an end date. Your provider says: $info";
            }
            return ListTile(
              leading: const Icon(Icons.event_available_outlined),
              title: const Text('Subscription'),
              subtitle: Text(sub, maxLines: 4, overflow: TextOverflow.ellipsis),
            );
          },
        ),
        if (Storage.kind == 'm3u')
          ListTile(
            leading: const Icon(Icons.playlist_play),
            title: const Text('M3U playlist link'),
            subtitle: Text(Storage.m3uUrl, maxLines: 1, overflow: TextOverflow.ellipsis),
          )
        else if (Storage.kind == 'xtream') ...[
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: const Text('Signed in with username + password'),
            subtitle: Text(Storage.xtUser, style: const TextStyle(fontSize: 16, color: AppColors.text)),
          ),
          ListTile(
            leading: const Icon(Icons.link),
            title: const Text('Server link'),
            subtitle: Text(Storage.xtUrl, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ] else ...[
        ListTile(
          leading: const Icon(Icons.memory),
          title: const Text('Device ID'),
          subtitle: Text(Storage.mac, style: const TextStyle(fontSize: 16, color: AppColors.text)),
          trailing: IconButton(
            tooltip: 'Copy',
            icon: const Icon(Icons.copy),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: Storage.mac));
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Device ID copied')));
            },
          ),
        ),
        ListTile(
          leading: const Icon(Icons.link),
          title: const Text('Provider link'),
          subtitle: Text(Storage.portalUrl, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        ],
        ListTile(
          leading: const Icon(Icons.edit),
          title: const Text('Change provider or device ID'),
          onTap: () => Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const SetupScreen()), (_) => false),
        ),
      ]),
      const SizedBox(height: 20),
      _heading('Watching', Icons.live_tv),
      _section([
        const ListTile(
          leading: Icon(Icons.visibility_outlined),
          title: Text('Hide or show folders'),
          subtitle: Text('Pick the folders you want to see. Hidden ones stay hidden everywhere.'),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          child: Wrap(spacing: 10, runSpacing: 10, children: [
            for (final s in const [(Section.live, 'live', 'Live TV'), (Section.movies, 'movies', 'Movies'), (Section.shows, 'shows', 'TV Shows')])
              OutlinedButton(
                onPressed: () async {
                  final changed = await manageFolders(context, s.$2, '${s.$3.toUpperCase()} · HIDE OR SHOW FOLDERS',
                      () async => [for (final g in await FolderCache.all(s.$1)) (g.id, g.title)]);
                  if (changed && mounted) setState(() {});
                },
                child: Text('${s.$3}${Storage.hidden(s.$2).isNotEmpty ? ' · ${Storage.hidden(s.$2).length} hidden' : ''}'),
              ),
          ]),
        ),
      ]),
      const SizedBox(height: 20),
      _heading('Remote control', Icons.settings_remote),
      _section([
        const ListTile(
          leading: Icon(Icons.settings_remote),
          title: Text('Your remote buttons'),
          subtitle: Text('The 4 coloured boxes at the bottom of every screen are shortcuts (like VIEW or FAVORITE). '
              'Pick one below, press OK, then press the button on your remote you want for it — '
              'a quick press or a long hold. Home can\'t be used (Android keeps it).'),
        ),
        for (var i = 0; i < 4; i++)
          ListTile(
            leading: Icon(Icons.circle, color: [AppColors.keyRed, AppColors.keyGreen, AppColors.keyYellow, AppColors.keyBlue][i]),
            title: Text(RemoteKeys.slots[i]),
            subtitle: Text(RemoteKeys.describe(i)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              if (await learnRemoteKey(context, i) && mounted) setState(() {});
            },
          ),
      ]),
      const SizedBox(height: 20),
      _heading('Home screen', Icons.home_outlined),
      _section([
        ListTile(
          leading: const Icon(Icons.wb_sunny_outlined),
          title: const Text('Weather location'),
          subtitle: Text(Storage.weatherCity.isEmpty ? 'Automatic (from your internet connection)' : Storage.weatherCity),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            final v = await typeText(context, title: 'Weather location', hint: 'Town or city — leave empty for automatic', initial: Storage.weatherCity);
            if (v == null) return;
            await Storage.setWeatherCity(v);
            await Weather.get(force: true);
            if (mounted) setState(() {});
          },
        ),
      ]),
      const SizedBox(height: 20),
      _heading('Downloads & updates', Icons.system_update),
      _section([
        ListTile(
          leading: const Icon(Icons.folder_open),
          title: const Text('Download location'),
          subtitle: Text(_folder.isEmpty ? '…' : _folder),
          trailing: const Icon(Icons.chevron_right),
          onTap: _pickDownloadPlace,
        ),
        ListTile(
          leading: const Icon(Icons.system_update),
          title: const Text('Check for updates'),
          subtitle: Text(kAppBuild > 0 ? 'Version 1.0.$kAppBuild' : 'Version 1.0 (test build)'),
          onTap: () => Updater.checkAndPrompt(context, tellIfNone: true),
        ),
        ListTile(
          leading: const Icon(Icons.home_outlined),
          title: const Text('Home update computer'),
          subtitle: Text(_home),
          onTap: _findHome,
          trailing: IconButton(tooltip: 'Type an address', icon: const Icon(Icons.edit), onPressed: _editHome),
        ),
      ]),
    ]);
  }

  Widget _bigAction(IconData icon, String title, String sub, Future<void> Function() onTap, {bool first = false}) => Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          autofocus: first,
          borderRadius: BorderRadius.circular(14),
          focusColor: Colors.white24,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
            child: Column(children: [
              Icon(icon, color: AppColors.gold, size: 30),
              const SizedBox(height: 6),
              Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.white)),
              const SizedBox(height: 2),
              Text(sub, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
            ]),
          ),
        ),
      );

  /// Drops everything loaded from the provider and connects again.
  Future<void> _reloadPortal() async {
    await Players.stopAll();
    FolderCache.clear();
    if (!mounted) return;
    toast(context, 'Reconnecting to your provider…');
    try {
      await Portal.instance.connect(force: true);
      if (mounted) toast(context, 'Portal reloaded. Channels, movies and shows will load fresh.');
    } catch (e) {
      if (mounted) toast(context, "Couldn't reach your provider: ${e is PortalException ? e.message : e}");
    }
  }

  /// Like closing and opening SimpleTV again.
  Future<void> _restartApp() async {
    await Players.stopAll();
    FolderCache.clear();
    try {
      await Portal.instance.connect(force: true);
    } catch (_) {}
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      PageRouteBuilder(pageBuilder: (_, __, ___) => const HomeScreen(), transitionDuration: Duration.zero),
      (_) => false,
    );
  }

  Future<void> _exitApp() async {
    await Players.stopAll();
    await SystemNavigator.pop();
  }

  Widget _heading(String text, IconData icon) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
        child: Row(children: [
          Icon(icon, color: AppColors.gold, size: 20),
          const SizedBox(width: 8),
          Text(text.toUpperCase(), style: const TextStyle(color: AppColors.gold, fontSize: 14, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
        ]),
      );

  Widget _section(List<Widget> children) => Card(
        color: AppColors.surface,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Column(children: children),
      );
}

/// Settings as its own screen (opened from the home screen).
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) => ClassicScaffold(
        path: const ['SETTINGS'],
        body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: const SettingsTab())),
      );
}
