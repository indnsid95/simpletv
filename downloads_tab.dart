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
          const SizedBox(height: 16),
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
        onTap: t.status == DlStatus.done
            ? () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => PlayerScreen.vod(title: '${t.group} · ${t.title}', resolve: () async => t.filePath),
                ))
            : null,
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
