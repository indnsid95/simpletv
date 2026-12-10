import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../downloads.dart';
import '../storage.dart';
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
        if (Storage.kind == 'xtream') ...[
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
