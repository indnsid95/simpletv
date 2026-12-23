import 'package:flutter/material.dart';

import '../config.dart';
import '../downloads.dart';
import '../theme.dart';
import 'player_screen.dart';

class DownloadsTab extends StatelessWidget {
  const DownloadsTab({super.key});

  String _size(int b) {
    if (b <= 0) return '';
    const units = ['B', 'KB', 'MB', 'GB'];
    var v = b.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(i >= 2 ? 1 : 0)} ${units[i]}';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Downloads.instance,
      builder: (context, _) {
        final tasks = Downloads.instance.tasks;
        final groups = <String, List<DownloadTask>>{};
        for (final t in tasks) {
          groups.putIfAbsent(t.group, () => []).add(t);
        }
        final active = tasks.where((t) => t.status == DlStatus.downloading || t.status == DlStatus.queued).length;
        return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
          Text(
            active > 0 ? '$active IN PROGRESS · Keep the app open while downloads are running.' : 'Keep the app open while downloads are running.',
            style: const TextStyle(color: AppColors.muted),
          ),
          const SizedBox(height: 12),
          if (tasks.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => _deleteAll(context),
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('DELETE ALL DOWNLOADS'),
              ),
            ),
          const SizedBox(height: 8),
          if (tasks.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 60),
              child: Center(
                child: Text('Nothing downloaded yet.\nOpen a movie or show and tap Download.',
                    textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted, height: 1.5)),
              ),
            ),
          for (final g in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
              child: Text(g.key.toUpperCase(), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: 1)),
            ),
            for (final t in g.value) _tile(context, t),
          ],
        ]);
      },
    );
  }

  void _play(BuildContext context, DownloadTask t) {
    Navigator.of(context).push(playerRoute((_) => PlayerScreen.vod(title: '${t.group} · ${t.title}', resolve: () async => t.filePath)));
  }

  Future<void> _menu(BuildContext context, DownloadTask t) async {
    final options = <(String, String)>[
      if (t.status == DlStatus.done) ('play', '▶  Play'),
      if (t.status == DlStatus.failed || t.status == DlStatus.cancelled) ('retry', '↻  Try again'),
      if (t.status == DlStatus.queued || t.status == DlStatus.downloading) ('cancel', '✕  Stop this download'),
      ('delete', t.status == DlStatus.done ? '🗑  Delete' : '🗑  Remove from the list'),
    ];
    final id = await showFolderPicker(context, title: t.title.toUpperCase(), folders: options, selected: options.first.$1);
    if (id == null || !context.mounted) return;
    switch (id) {
      case 'play':
        _play(context, t);
      case 'retry':
        Downloads.instance.retry(t);
      case 'cancel':
        Downloads.instance.cancel(t);
      case 'delete':
        await Downloads.instance.remove(t);
        if (context.mounted) toast(context, 'Deleted ${t.title}');
    }
  }

  Future<void> _deleteAll(BuildContext context) async {
    final n = Downloads.instance.tasks.length;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Delete all downloads?'),
        content: Text('This removes all $n downloads (and stops any still downloading). The files are deleted from this device.'),
        actions: [
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(c, false), child: const Text('Keep them')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete all')),
        ],
      ),
    );
    if (yes != true) return;
    for (final t in Downloads.instance.tasks.toList()) {
      await Downloads.instance.remove(t);
    }
    if (context.mounted) toast(context, 'All downloads deleted');
  }

  Widget _tile(BuildContext context, DownloadTask t) {
    String sub;
    Widget? progress;
    final actions = <Widget>[];
    switch (t.status) {
      case DlStatus.queued:
        sub = 'Waiting…';
        actions.add(IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close), onPressed: () => Downloads.instance.cancel(t)));
        break;
      case DlStatus.downloading:
        final pct = t.progress;
        sub = pct != null ? '${(pct * 100).toStringAsFixed(0)}% · ${_size(t.received)} of ${_size(t.total)}' : _size(t.received);
        progress = LinearProgressIndicator(value: pct, minHeight: 4, borderRadius: BorderRadius.circular(2));
        actions.add(IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close), onPressed: () => Downloads.instance.cancel(t)));
        break;
      case DlStatus.done:
        sub = 'Ready to watch';
        actions.add(IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: () => Downloads.instance.remove(t)));
        break;
      case DlStatus.failed:
        sub = t.error;
        actions.add(IconButton(tooltip: 'Try again', icon: const Icon(Icons.refresh), onPressed: () => Downloads.instance.retry(t)));
        actions.add(IconButton(tooltip: 'Remove', icon: const Icon(Icons.close), onPressed: () => Downloads.instance.remove(t)));
        break;
      case DlStatus.cancelled:
        sub = 'Cancelled';
        actions.add(IconButton(tooltip: 'Try again', icon: const Icon(Icons.refresh), onPressed: () => Downloads.instance.retry(t)));
        actions.add(IconButton(tooltip: 'Remove', icon: const Icon(Icons.close), onPressed: () => Downloads.instance.remove(t)));
        break;
    }
    return Card(
      color: AppColors.surface,
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        leading: Icon(t.status == DlStatus.done ? Icons.play_circle_fill : Icons.download, color: t.status == DlStatus.done ? AppColors.accent : AppColors.muted),
        title: Text(t.title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(sub, style: TextStyle(color: t.status == DlStatus.failed ? const Color(0xFFFF8A8A) : AppColors.muted)),
          if (progress != null) Padding(padding: const EdgeInsets.only(top: 6), child: progress),
        ]),
        // OK / tap: a short menu (Play, Delete, Try again…), easy with a remote.
        onTap: () => _menu(context, t),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: actions),
      ),
    );
  }
}

/// Downloads as its own screen (opened from the home screen).
class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) => const ClassicScaffold(path: ['DOWNLOADS'], body: DownloadsTab());
}
