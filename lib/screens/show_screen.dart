import 'package:flutter/material.dart';

import '../config.dart';
import '../downloads.dart';
import '../models.dart';
import '../portal.dart';
import 'home_screen.dart';
import 'player_screen.dart';

/// Full page for a TV show (phones).
class ShowScreen extends StatelessWidget {
  final VodItem show;
  const ShowScreen({super.key, required this.show});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(show.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: ShowBody(show: show),
    );
  }
}

/// Seasons, episodes and download buttons for a show. Used full page on
/// phones and inside the details box on big screens.
class ShowBody extends StatefulWidget {
  final VodItem show;
  final Widget? header;
  const ShowBody({super.key, required this.show, this.header});

  @override
  State<ShowBody> createState() => _ShowBodyState();
}

class _ShowBodyState extends State<ShowBody> {
  List<Season> _seasons = [];
  int _sel = 0;
  bool _loading = true;
  String _error = '';

  VodItem get show => widget.show;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final s = await Portal.instance.seasons(show);
      if (!mounted) return;
      setState(() {
        _seasons = s;
        _loading = false;
        if (s.isEmpty) _error = "Couldn't find any episodes for this show.";
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  int _seasonNumber(Season s, int index) {
    final m = RegExp(r'(\d+)').firstMatch(s.name);
    return m != null ? int.parse(m.group(1)!) : index + 1;
  }

  String _epTitle(Season s, int sIndex, int ep) => 'S${_seasonNumber(s, sIndex)} E$ep';

  Future<String> _url(Season s, int ep, {bool download = false}) {
    if (show.direct) return Future.value(show.cmd);
    return Portal.instance.vodUrl(s.cmd, episode: ep, forDownload: download);
  }

  String _id(Season s, int ep) => 'ep:${show.id}:${s.id}:$ep';

  bool _queue(Season s, int sIndex, int ep) => Downloads.instance.add(
        id: _id(s, ep),
        title: _epTitle(s, sIndex, ep),
        group: show.name,
        resolveUrl: () => _url(s, ep, download: true),
      );

  void _toast(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  void _downloadSeason(int sIndex) {
    final s = _seasons[sIndex];
    var n = 0;
    for (final ep in s.episodes) {
      if (_queue(s, sIndex, ep)) n++;
    }
    _toast(n == 0 ? 'This season is already in your downloads.' : 'Downloading $n episodes. See the Downloads tab.');
  }

  Future<void> _downloadAll() async {
    final total = _seasons.fold<int>(0, (a, s) => a + s.episodes.length);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Download all seasons?'),
        content: Text('This adds $total episodes to your downloads. They download a couple at a time, so this can take a while. Keep the app open.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(c, true), child: const Text('Download all')),
        ],
      ),
    );
    if (ok != true) return;
    var n = 0;
    for (var i = 0; i < _seasons.length; i++) {
      for (final ep in _seasons[i].episodes) {
        if (_queue(_seasons[i], i, ep)) n++;
      }
    }
    _toast(n == 0 ? 'Everything is already in your downloads.' : 'Downloading $n episodes. See the Downloads tab.');
  }

  @override
  Widget build(BuildContext context) {
    if (_loading || _error.isNotEmpty) {
      return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        if (widget.header != null) widget.header!,
        if (_loading)
          const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
        else
          SizedBox(height: 260, child: ErrorView(message: _error, onRetry: _load)),
      ]);
    }
    return AnimatedBuilder(animation: Downloads.instance, builder: (_, __) => _content());
  }

  Widget _content() {
    final s = _seasons[_sel];
    return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
      if (widget.header != null) widget.header!,
      if (widget.header == null && show.description.isNotEmpty && show.description != 'null')
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(show.description, maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFC9D1DC), height: 1.4)),
        ),
      FilledButton.icon(
        autofocus: true,
        onPressed: _downloadAll,
        icon: const Icon(Icons.download_for_offline),
        label: Text('Download all ${_seasons.length} season${_seasons.length == 1 ? '' : 's'}'),
        style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
      ),
      const SizedBox(height: 16),
      if (_seasons.length > 1)
        SizedBox(
          height: 48,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _seasons.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) => ChoiceChip(
              label: Text('Season ${_seasonNumber(_seasons[i], i)}'),
              selected: i == _sel,
              showCheckmark: false,
              selectedColor: AppColors.accent,
              backgroundColor: AppColors.surface,
              side: const BorderSide(color: AppColors.border),
              onSelected: (_) => setState(() => _sel = i),
            ),
          ),
        ),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: Text('Season ${_seasonNumber(s, _sel)} · ${s.episodes.length} episodes',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ),
        TextButton.icon(onPressed: () => _downloadSeason(_sel), icon: const Icon(Icons.download), label: const Text('Download season')),
      ]),
      const SizedBox(height: 4),
      for (final ep in s.episodes) _episodeTile(s, ep),
    ]);
  }

  Widget _episodeTile(Season s, int ep) {
    final id = _id(s, ep);
    final task = Downloads.instance.tasks.where((t) => t.id == id).firstOrNull;
    Widget trailing;
    if (task == null || task.status == DlStatus.failed || task.status == DlStatus.cancelled) {
      trailing = IconButton(
        tooltip: 'Download episode $ep',
        icon: const Icon(Icons.download),
        onPressed: () {
          _queue(s, _sel, ep);
          _toast('Downloading ${_epTitle(s, _sel, ep)}');
        },
      );
    } else if (task.status == DlStatus.done) {
      trailing = const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.check_circle, color: Color(0xFF3DD68C)));
    } else {
      trailing = Padding(
        padding: const EdgeInsets.all(12),
        child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5, value: task.progress)),
      );
    }
    return Card(
      color: AppColors.surface,
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        leading: const Icon(Icons.play_circle_outline),
        title: Text('Episode $ep', style: const TextStyle(fontWeight: FontWeight.w600)),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => PlayerScreen.vod(title: '${show.name} · ${_epTitle(s, _sel, ep)}', resolve: () => _url(s, ep)),
        )),
        trailing: trailing,
      ),
    );
  }
}
