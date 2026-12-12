import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../downloads.dart';
import '../kodi.dart';
import '../storage.dart';
import '../subtitles.dart';
import '../remote_keys.dart';
import '../updater.dart';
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
      _section([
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
      const SizedBox(height: 16),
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
      const SizedBox(height: 16),
      _section([
        ListTile(
          leading: const Icon(Icons.subtitles_outlined),
          title: const Text('Subtitles from the internet'),
          subtitle: Text(OnlineSubtitles.ready
              ? 'On · language: ${Storage.subsLang.toUpperCase()}. In the player: Audio & Subtitles → Find subtitles online.'
              : 'Off. Add a free OpenSubtitles.com API key to find subtitles for any movie or episode.'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _subtitleSettings,
        ),
      ]),
      const SizedBox(height: 16),
      _section([
        const ListTile(
          leading: Icon(Icons.language),
          title: Text('My websites'),
          subtitle: Text('Each one gets its own tile on the home screen. On TV boxes it opens inside SimpleTV: '
              'arrows move a pointer, OK clicks, Back goes back.'),
        ),
        for (final w in Storage.sites)
          ListTile(
            contentPadding: const EdgeInsets.only(left: 72, right: 8),
            title: Text('${w['name']}'),
            subtitle: Text('${w['url']}', maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: 'Remove',
              icon: const Icon(Icons.delete_outline, color: Colors.white),
              onPressed: () async {
                await Storage.setSites(Storage.sites.where((x) => x['url'] != w['url']).toList());
                if (mounted) setState(() {});
              },
            ),
          ),
        ListTile(
          contentPadding: const EdgeInsets.only(left: 72, right: 16),
          title: const Text('+ Add a website'),
          onTap: _addSite,
        ),
        SwitchListTile(
          secondary: const Icon(Icons.extension),
          title: const Text('Kodi tile on the home screen'),
          subtitle: const Text('Off = hidden from the home screen.'),
          value: Storage.showKodiTile,
          onChanged: (v) async {
            await Storage.setShowKodiTile(v);
            if (mounted) setState(() {});
          },
        ),
        SwitchListTile(
          secondary: const Icon(Icons.public),
          title: const Text('Web browser tile on the home screen'),
          subtitle: const Text('Off = hidden from the home screen.'),
          value: Storage.showBrowserTile,
          onChanged: (v) async {
            await Storage.setShowBrowserTile(v);
            if (mounted) setState(() {});
          },
        ),
        ListTile(
          leading: const Icon(Icons.open_in_new),
          title: const Text('Open Kodi'),
          subtitle: const Text('For services that only work in Kodi. Quit Kodi to come back here.'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            final msg = await openKodi();
            if (msg != null && mounted) toast(context, msg);
          },
        ),
        ListTile(
          leading: const Icon(Icons.public),
          title: const Text('Open web browser'),
          subtitle: const Text('Chromium, Chrome or your usual browser.'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            var msg = await openBrowser();
            if (msg == 'NO_BROWSER' && mounted) {
              final yes = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  backgroundColor: AppColors.surface,
                  title: const Text('No web browser yet'),
                  content: const Text('Install Chromium now? It downloads from the internet and takes a few minutes.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now', style: TextStyle(color: Colors.white))),
                    FilledButton(autofocus: true, onPressed: () => Navigator.pop(c, true), child: const Text('Install Chromium')),
                  ],
                ),
              );
              msg = yes == true ? await openBrowser(installIfMissing: true) : null;
            }
            if (msg != null && mounted) toast(context, msg);
          },
        ),
      ]),
      const SizedBox(height: 16),
      _section([
        const ListTile(
          leading: Icon(Icons.settings_remote),
          title: Text('Remote buttons'),
          subtitle: Text('Choose remote buttons for the four options at the bottom of the screen. '
              'A quick press or a hold both work. Home can\'t be used (Android keeps it).'),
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
      const SizedBox(height: 16),
      _section([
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
        ListTile(
          leading: const Icon(Icons.folder_open),
          title: const Text('Download location'),
          subtitle: Text(_folder.isEmpty ? '…' : _folder),
          trailing: const Icon(Icons.chevron_right),
          onTap: _pickDownloadPlace,
        ),
      ]),
    ]);
  }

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
