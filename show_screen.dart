import 'package:flutter/material.dart';

import '../config.dart';
import '../downloads.dart';
import '../models.dart';
import '../portal.dart';
import '../storage.dart';
import '../theme.dart';
import 'home_screen.dart';
import 'player_screen.dart';

// ------------------------------------------------------- favorite episodes

/// Favorite episodes (TV Shows → VIEW → Favorite episodes), kept on this device.
List<Map> favEpisodes() => [for (final e in (Storage.getJson('favEps', const []) as List? ?? const [])) if (e is Map) e];

bool isFavEpisode(String id) => favEpisodes().any((e) => '${e['id']}' == id);

void removeFavEpisode(String id) => Storage.setJson('favEps', favEpisodes().where((e) => '${e['id']}' != id).toList());

void playFavEpisode(BuildContext context, Map e) {
  final show = '${e['show']}', sid = '${e['sid']}', scmd = '${e['scmd'] ?? ''}';
  final ep = (e['ep'] as num?)?.toInt() ?? 1;
  final direct = e['direct'] == true;
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlayerScreen.vod(
      title: '${e['name']}',
      resolve: () => direct ? Future.value(scmd) : Portal.instance.vodUrl(scmd, episode: ep, movieId: show, seasonId: sid),
      resumeKey: 'e:$show:$sid:$ep',
    ),
  ));
}

/// Full page for a TV show (phones).
class ShowScreen extends StatelessWidget {
  final VodItem show;
  const ShowScreen({super.key, required this.show});

  @override
  Widget build(BuildContext context) {
    return ClassicScaffold(
      path: ['TV SHOWS', show.name.toUpperCase()],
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
  (int, int)? _continue; // season index, episode index

  VodItem get show => widget.show;
  String get _memKey => 'show:${show.id}';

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
      if (s.isEmpty) return;
      // Open on your next episode.
      final spot = await _resumeSpot();
      if (!mounted) return;
      if (spot != null) {
        setState(() {
          _continue = spot;
          _sel = spot.$1;
        });
      }
      _ensure(_sel);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// Makes sure a season's episodes are known (newer portals list them per season).
  Future<Season?> _ensure(int i) async {
    if (i < 0 || i >= _seasons.length) return null;
    final s = _seasons[i];
    if (s.episodes != null) return s;
    try {
      await Portal.instance.loadEpisodes(show, s);
    } catch (_) {
      s.episodes ??= const [1];
    }
    if (mounted) setState(() {});
    return s;
  }

  int _seasonNumber(Season s, int index) {
    final m = RegExp(r'(\d+)').firstMatch(s.name);
    return m != null ? int.parse(m.group(1)!) : index + 1;
  }

  String _epTitle(Season s, int sIndex, int ep) => 'S${_seasonNumber(s, sIndex)} E$ep';

  String _epName(Season s, int ep) {
    final t = s.titles['$ep'] ?? '';
    return t.isEmpty || RegExp(r'^\s*(episode|ep\.?|e)?\s*\d+\s*$', caseSensitive: false).hasMatch(t) ? '' : t;
  }

  String _cmd(Season s) => s.cmd == 'null' ? '' : s.cmd;

  Future<String> _url(Season s, int ep, {bool download = false}) async {
    if (show.direct) return show.cmd;
    if (!download) return Portal.instance.vodUrl(_cmd(s), episode: ep, movieId: show.id, seasonId: s.id);
    // The playing link first: some providers' download links answer "Not Found".
    try {
      return await Portal.instance.vodUrl(_cmd(s), episode: ep, movieId: show.id, seasonId: s.id);
    } catch (_) {
      return Portal.instance.vodUrl(_cmd(s), episode: ep, movieId: show.id, seasonId: s.id, forDownload: true);
    }
  }

  String _id(Season s, int ep) => 'ep:${show.id}:${s.id}:$ep';

  bool _queue(Season s, int sIndex, int ep) => Downloads.instance.add(
        id: _id(s, ep),
        title: _epTitle(s, sIndex, ep),
        group: show.name,
        resolveUrl: () => _url(s, ep, download: true),
      );

  void _toast(String msg) => toast(context, msg);

  Future<void> _downloadSeason(int sIndex) async {
    final s = await _ensure(sIndex);
    if (s == null || !mounted) return;
    var n = 0;
    for (final ep in s.episodes ?? const <int>[]) {
      if (_queue(s, sIndex, ep)) n++;
    }
    _toast(n == 0 ? 'This season is already in your downloads.' : 'Downloading $n episodes. See the Downloads tab.');
  }

  Future<void> _downloadAll() async {
    _toast('Getting every season ready…');
    for (var i = 0; i < _seasons.length; i++) {
      await _ensure(i);
    }
    if (!mounted) return;
    final total = _seasons.fold<int>(0, (a, s) => a + (s.episodes?.length ?? 0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: const Color(0xFF123F80),
        title: const Text('Download all seasons?'),
        content: Text('This adds $total episodes to your downloads. They download a couple at a time, so this can take a while. Keep the app open.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('CANCEL', style: TextStyle(color: Colors.white))),
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(c, true), child: const Text('DOWNLOAD ALL')),
        ],
      ),
    );
    if (ok != true) return;
    var n = 0;
    for (var i = 0; i < _seasons.length; i++) {
      for (final ep in _seasons[i].episodes ?? const <int>[]) {
        if (_queue(_seasons[i], i, ep)) n++;
      }
    }
    _toast(n == 0 ? 'Everything is already in your downloads.' : 'Downloading $n episodes. See the Downloads tab.');
  }

  // ------------------------------------------- continue watching & next

  Map? get _mem {
    final m = Storage.getJson(_memKey, null);
    return m is Map ? m : null;
  }

  Future<(int, int)?> _nextAfter(int si, int ei) async {
    final s = _seasons[si];
    if (s.episodes != null && ei + 1 < s.episodes!.length) return (si, ei + 1);
    for (var i = si + 1; i < _seasons.length; i++) {
      final x = await _ensure(i);
      if (x != null && (x.episodes ?? const []).isNotEmpty) return (i, 0);
    }
    return null;
  }

  /// Where "continue" lands: the episode after a finished one, or the one you were in.
  Future<(int, int)?> _resumeSpot() async {
    final m = _mem;
    if (m == null) return null;
    final si = _seasons.indexWhere((x) => x.id == '${m['sid']}');
    if (si < 0) return null;
    final s = await _ensure(si);
    if (s == null || s.episodes == null) return null;
    final ei = s.episodes!.indexOf((m['ep'] as num?)?.toInt() ?? -1);
    final at = ei < 0 ? 0 : ei;
    if (m['done'] == true) return _nextAfter(si, at);
    return (si, at);
  }

  Future<VodNext?> _entry(int si, int ei) async {
    final s = await _ensure(si);
    if (s == null || s.episodes == null || ei >= s.episodes!.length) return null;
    final ep = s.episodes![ei];
    return VodNext(
      title: '${show.name} · ${_epTitle(s, si, ep)}',
      resolve: () => _url(s, ep),
      resumeKey: 'e:${show.id}:${s.id}:$ep',
      onStart: () {
        Storage.setJson(_memKey, {'sid': s.id, 'ep': ep, 'done': false});
        if (mounted) {
          setState(() {
            _sel = si;
            _continue = (si, ei);
          });
        }
      },
      onProgress: (pos, dur) {
        if (dur.inSeconds > 0 && pos.inSeconds / dur.inSeconds > 0.93) {
          Storage.setJson(_memKey, {'sid': s.id, 'ep': ep, 'done': true});
        }
      },
      next: () async {
        final n = await _nextAfter(si, ei);
        if (n == null) return null;
        return _entry(n.$1, n.$2);
      },
    );
  }

  Future<void> _playAt(int si, int ei) async {
    final e = await _entry(si, ei);
    if (e == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen.next(entry: e)));
    if (!mounted) return;
    final spot = await _resumeSpot();
    if (mounted) setState(() => _continue = spot);
  }

  // ------------------------------------------------------------ favorites

  bool get _showFav => (Storage.getJson('favShows', const []) as List? ?? const []).any((j) => j is Map && '${j['id']}' == show.id);

  void _toggleShowFav() {
    final l = [for (final j in (Storage.getJson('favShows', const []) as List? ?? const [])) if (j is Map && '${j['id']}' != show.id) j];
    final had = _showFav;
    if (!had) l.insert(0, show.toJson());
    Storage.setJson('favShows', l);
    _toast(had ? 'Removed "${show.name}" from favorites' : '★ Added "${show.name}" to favorites');
    setState(() {});
  }

  String _favEpId(Season s, int ep) => '${show.id}:${s.id}:$ep';

  void _toggleEpFav(Season s, int sIndex, int ep) {
    final id = _favEpId(s, ep);
    final had = isFavEpisode(id);
    if (had) {
      removeFavEpisode(id);
    } else {
      final name = _epName(s, ep);
      Storage.setJson('favEps', [
        {
          'id': id,
          'name': '${show.name} · ${_epTitle(s, sIndex, ep)}${name.isNotEmpty ? ' · $name' : ''}',
          'show': show.id,
          'sid': s.id,
          'scmd': show.direct ? show.cmd : _cmd(s),
          'ep': ep,
          'direct': show.direct,
          'poster': show.poster,
        },
        ...favEpisodes(),
      ]);
    }
    _toast(had ? 'Removed from favorite episodes' : '★ ${_epTitle(s, sIndex, ep)} added to favorite episodes');
    setState(() {});
  }

  // ---------------------------------------------------------------- build

  Future<void> _pickSeason() async {
    final id = await showFolderPicker(context,
        title: '${show.name.toUpperCase()} · SEASONS',
        selected: '$_sel',
        folders: [
          for (var i = 0; i < _seasons.length; i++)
            ('$i', 'Season ${_seasonNumber(_seasons[i], i)}${_seasons[i].episodes != null ? ' · ${_seasons[i].episodes!.length} episodes' : ''}')
        ]);
    if (id != null && mounted) _selectSeason(int.parse(id));
  }

  void _selectSeason(int i) {
    if (i < 0 || i >= _seasons.length) return;
    setState(() => _sel = i);
    _ensure(i);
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
    final eps = s.episodes;
    final cont = _continue;
    String? contLabel;
    if (cont != null && cont.$1 < _seasons.length) {
      final cs = _seasons[cont.$1];
      if (cs.episodes != null && cont.$2 < cs.episodes!.length) contLabel = _epTitle(cs, cont.$1, cs.episodes![cont.$2]);
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
      if (widget.header != null) widget.header!,
      if (widget.header == null && show.description.isNotEmpty && show.description != 'null')
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(show.description, maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFD6E2F5), height: 1.4)),
        ),
      Wrap(spacing: 10, runSpacing: 10, children: [
        if (contLabel != null)
          FilledButton.icon(
            autofocus: widget.header == null,
            onPressed: () => _playAt(cont!.$1, cont!.$2),
            icon: const Icon(Icons.play_arrow),
            label: Text('CONTINUE $contLabel'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 52), backgroundColor: AppColors.gold, foregroundColor: const Color(0xFF1B1300)),
          ),
        FilledButton.icon(
          autofocus: widget.header == null && contLabel == null,
          onPressed: _downloadAll,
          icon: const Icon(Icons.download_for_offline),
          label: Text('DOWNLOAD ALL ${_seasons.length} SEASON${_seasons.length == 1 ? '' : 'S'}'),
          style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
        ),
        OutlinedButton.icon(
          onPressed: _toggleShowFav,
          icon: Icon(_showFav ? Icons.star : Icons.star_border, color: _showFav ? AppColors.gold : null),
          label: const Text('FAVORITE SHOW'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
        ),
      ]),
      const SizedBox(height: 16),
      // One season button with ◄ ► instead of a long row of every season.
      Row(children: [
        IconButton(
          tooltip: 'Previous season',
          onPressed: _sel > 0 ? () => _selectSeason(_sel - 1) : null,
          icon: const Icon(Icons.chevron_left, color: Colors.white),
        ),
        SizedBox(
          width: 260,
          child: GlossyRow(
            title: 'SEASON ${_seasonNumber(s, _sel)} ▾   of ${_seasons.length}',
            selected: true,
            height: 44,
            onTap: _pickSeason,
          ),
        ),
        IconButton(
          tooltip: 'Next season',
          onPressed: _sel < _seasons.length - 1 ? () => _selectSeason(_sel + 1) : null,
          icon: const Icon(Icons.chevron_right, color: Colors.white),
        ),
      ]),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: Text('SEASON ${_seasonNumber(s, _sel)} · ${eps == null ? 'LOADING EPISODES…' : '${eps.length} EPISODES'}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: 0.5)),
        ),
        OutlinedButton.icon(onPressed: () => _downloadSeason(_sel), icon: const Icon(Icons.download), label: const Text('DOWNLOAD SEASON')),
      ]),
      const SizedBox(height: 4),
      if (eps == null)
        const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator()))
      else
        for (var i = 0; i < eps.length; i++) _episodeTile(s, i, eps[i]),
    ]);
  }

  Widget _episodeTile(Season s, int index, int ep) {
    final id = _id(s, ep);
    final task = Downloads.instance.tasks.where((t) => t.id == id).firstOrNull;
    Widget dl;
    if (task == null || task.status == DlStatus.failed || task.status == DlStatus.cancelled) {
      dl = IconButton(
        tooltip: 'Download episode $ep',
        icon: const Icon(Icons.download, color: Colors.white),
        onPressed: () {
          _queue(s, _sel, ep);
          _toast('Downloading ${_epTitle(s, _sel, ep)}');
        },
      );
    } else if (task.status == DlStatus.done) {
      dl = const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.check_circle, color: Color(0xFF3DD68C)));
    } else {
      dl = Padding(
        padding: const EdgeInsets.all(10),
        child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, value: task.progress)),
      );
    }
    final fav = isFavEpisode(_favEpId(s, ep));
    final name = _epName(s, ep);
    return GlossyRow(
      number: 'E$ep',
      title: '${fav ? '★ ' : ''}EPISODE $ep${name.isNotEmpty ? ' · ${name.toUpperCase()}' : ''}',
      height: 46,
      onTap: () => _playAt(_sel, index),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: fav ? 'Remove from favorite episodes' : 'Favorite episode',
          icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? AppColors.gold : Colors.white),
          onPressed: () => _toggleEpFav(s, _sel, ep),
        ),
        dl,
      ]),
    );
  }
}
