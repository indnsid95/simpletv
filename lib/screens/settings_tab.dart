import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../downloads.dart';
import '../storage.dart';
import '../updater.dart';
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

  @override
  void initState() {
    super.initState();
    Downloads.folder().then((d) {
      if (mounted) setState(() => _folder = d.path);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
      const Text('Settings', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
      const SizedBox(height: 16),
      _section([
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
        ListTile(
          leading: const Icon(Icons.edit),
          title: const Text('Change provider or device ID'),
          onTap: () => Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const SetupScreen()), (_) => false),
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
          leading: const Icon(Icons.folder_outlined),
          title: const Text('Downloads are saved in'),
          subtitle: Text(_folder.isEmpty ? '…' : _folder),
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
