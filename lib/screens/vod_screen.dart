import 'package:flutter/material.dart';

import '../config.dart';
import '../downloads.dart';
import '../models.dart';
import '../portal.dart';
import '../storage.dart';
import '../theme.dart';
import 'browse_widgets.dart';
import 'home_screen.dart';
import 'player_screen.dart';
import 'show_screen.dart';

/// ★ Favorites and ▶ Continue watching, kept on this device.
class VodLists {
  static String _fav(bool series) => series ? 'favShows' : 'favMovies';
  static String _rec(bool series) => series ? 'recentShows' : 'recentMovies';
  static List<VodItem> _read(String k) => [
        for (final j in (Storage.getJson(k, const []) as List? ?? const []))
          if (j is Map) VodItem.fromJson(j)
      ];
  static List<VodItem> favorites(bool series) => _read(_fav(series));
  static List<VodItem> recent(bool series) => _read(_rec(series));
  static bool isFav(bool series, String id) => favorites(series).any((v) => v.id == id);

  /// Returns true when it's now a favorite.
  static bool toggleFav(bool series, VodItem v) {
    final l = favorites(series);
    final had = l.any((x) => x.id == v.id);
    l.removeWhere((x) => x.id == v.id);
    if (!had) l.insert(0, v);
    Storage.setJson(_fav(series), [for (final x in l) x.toJson()]);
    return !had;
  }

  static void markRecent(bool series, VodItem v) {
    final l = recent(series)..removeWhere((x) => x.id == v.id);
    l.insert(0, v);
    Storage.setJson(_rec(series), [for (final x in l.take(40)) x.toJson()]);
  }
}

String mmss(int t) {
  final h = t ~/ 3600, m = (t ~/ 60) % 60, x = t % 60;
  return '${h > 0 ? '$h:${m.toString().padLeft(2, '0')}' : '$m'}:${x.toString().padLeft(2, '0')}';
}

/// Movies (series: false) or TV Shows (series: true), classic style.
///   big screens: title list on the left, details on the right
///   phones:      folder list → title list → details
/// Coloured keys: red Folders, green Sort, yellow Download / Episodes, blue Search.
class VodScreen extends StatefulWidget {
  final bool series;
  final String? folderId;
  const VodScreen({super.key, required this.series, this.folderId});

  @override
  State<VodScreen> createState() => _VodScreenState();
}

class _VodScreenState extends State<VodScreen> {
  final RemoteJump _jump = RemoteJump();
  List<Genre> _folders = const [];
  bool _loadingFolders = true;

  String? _folder;
  final List<VodItem> _items = [];
  int _page = 0;
  int _pages = 1;
  bool _loadingItems = false;
  String _itemsError = '';
  String _search = '';
  bool _byName = false;
  bool _oldest = false;
  bool _known = false; // oldest first: total pages found out
  int _loadSeq = 0;
  int _selected = -1;
  final ScrollController _scroll = ScrollController();

  String get _label => widget.series ? 'TV SHOWS' : 'MOVIES';
  // Every device uses the TV layout (see TvCanvas in main.dart).
  bool _wide(BuildContext c) => !isPhonePortrait(c);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels > _scroll.position.maxScrollExtent - 900) _more();
    });
    _loadFolders();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _jump.dispose();
    super.dispose();
  }

  Future<void> _loadFolders() async {
    var f = await FolderCache.get(widget.series ? Section.shows : Section.movies);
    if (f.isEmpty) f = const [Genre('*', 'All')];
    f = [const Genre(_favId, '★ Favorites'), const Genre(_recId, '▶ Continue watching'), ...f];
    if (!mounted) return;
    setState(() {
      _folders = f;
      _loadingFolders = false;
    });
    final start = widget.folderId ?? (_wide(context) ? f[2].id : null);
    if (start != null) _openFolder(start);
  }

  static const _favId = '__fav', _recId = '__recent', _epsId = '__feps';
  bool get _local => _folder == _favId || _folder == _recId || _folder == _epsId;
  String get _firstFolder => _folders.length > 2 ? _folders[2].id : _folders.first.id;

  String get _folderName => _folder == _epsId ? '★ Favorite episodes' : _folders.firstWhere((g) => g.id == _folder, orElse: () => Genre('', _label)).title;

  void _openFolder(String id) {
    _loadSeq++;
    setState(() {
      _folder = id;
      _items.clear();
      _page = 0;
      _pages = 1;
      _known = false;
      _selected = -1;
      _itemsError = '';
      _loadingItems = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _more();
  }

  Future<void> _more() async {
    final folder = _folder;
    if (folder == null) return;
    if (_local) {
      if (_page > 0) return;
      var l = folder == _favId
          ? VodLists.favorites(widget.series)
          : folder == _recId
              ? VodLists.recent(widget.series)
              : [for (final e in favEpisodes()) VodItem(id: '${e['id']}', name: '${e['name']}', cmd: '', poster: '${e['poster'] ?? ''}')];
      if (_search.isNotEmpty) l = l.where((v) => Portal.nameMatches(_search, v.name)).toList();
      if (_byName) l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (_oldest && !_byName) l = l.reversed.toList();
      setState(() {
        _items.addAll(l);
        _page = 1;
        _pages = 1;
        if (_selected < 0 && _items.isNotEmpty && _wide(context)) _selected = 0;
      });
      return;
    }
    if (_loadingItems || _page >= _pages) return;
    final seq = ++_loadSeq;
    setState(() => _loadingItems = true);
    try {
      // Oldest first: the provider lists newest first, so read its pages from the end.
      final reverse = _oldest && !_byName;
      if (reverse && !_known) {
        final r1 = await Portal.instance.vodItems(series: widget.series, categoryId: folder, page: 1, search: _search);
        if (!mounted || seq != _loadSeq) return;
        _pages = r1.totalPages;
        _known = true;
        if (_pages <= 1) {
          setState(() {
            _page = 1;
            _items.addAll(r1.items.reversed);
            _loadingItems = false;
            if (_selected < 0 && _items.isNotEmpty && _wide(context)) _selected = 0;
          });
          return;
        }
      }
      final want = reverse ? _pages - _page : _page + 1;
      final r = await Portal.instance.vodItems(series: widget.series, categoryId: folder, page: want, search: _search, byName: _byName);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _page++;
        if (!reverse) _pages = r.totalPages;
        _items.addAll(reverse ? r.items.reversed : r.items);
        _loadingItems = false;
        if (_selected < 0 && _items.isNotEmpty && _wide(context)) _selected = 0;
      });
      if (_items.length < 80 && _page < _pages) _more();
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loadingItems = false;
        if (_items.isEmpty) _itemsError = e.toString();
      });
    }
  }

  VodItem? get _sel => _selected >= 0 && _selected < _items.length ? _items[_selected] : null;
  bool _isShow(VodItem v) => widget.series || v.isSeries;

  // ------------------------------------------------------- coloured keys

  String get _secKey => widget.series ? 'shows' : 'movies';

  Future<void> _pickFolder() async {
    final id = await showFolderPicker(context, title: '$_label FOLDERS', folders: [for (final g in _folders) (g.id, g.title)], selected: _folder, editLabel: 'Hide or show folders…');
    if (!mounted || id == null) return;
    if (id == '__edit__') {
      final sec = widget.series ? Section.shows : Section.movies;
      final changed = await manageFolders(context, _secKey, '$_label · HIDE OR SHOW FOLDERS', () async => [for (final g in await FolderCache.all(sec)) (g.id, g.title)]);
      if (changed && mounted) {
        var f = await FolderCache.get(sec);
        if (f.isEmpty) f = const [Genre('*', 'All')];
        if (mounted) setState(() => _folders = [const Genre(_favId, '★ Favorites'), const Genre(_recId, '▶ Continue watching'), ...f]);
      }
      if (mounted) _pickFolder();
      return;
    }
    _openFolder(id);
  }

  /// VIEW: what to show (all / favorites / continue watching) and in what order.
  Future<void> _viewMenu() async {
    final cur = _byName ? 'name' : _oldest ? 'old' : 'new';
    final id = await showFolderPicker(context, title: '$_label · VIEW', selected: _local ? _folder : 'all', folders: [
      ('all', 'View all · pick a folder'),
      (_favId, '★ View favorites'),
      (_recId, '▶ Continue watching'),
      if (widget.series) (_epsId, '★ Favorite episodes'),
      ('new', '${cur == 'new' ? '✓ ' : ''}Latest first'),
      ('old', '${cur == 'old' ? '✓ ' : ''}Oldest first'),
      ('name', '${cur == 'name' ? '✓ ' : ''}A to Z'),
    ]);
    if (id == null || !mounted) return;
    if (id == 'all') {
      await _pickFolder();
      return;
    }
    if (id == _favId || id == _recId || id == _epsId) {
      _openFolder(id);
      return;
    }
    _byName = id == 'name';
    _oldest = id == 'old';
    toast(context, {'new': 'Latest first', 'old': 'Oldest first', 'name': 'Sorted A to Z'}[id]!);
    _openFolder(_folder ?? _firstFolder);
  }

  void _toggleSort() {
    _byName = !_byName;
    _oldest = false;
    toast(context, _byName ? 'Sorted A–Z' : 'Latest first');
    _openFolder(_folder ?? _firstFolder);
  }

  bool _isFav(VodItem v) => _folder == _epsId ? true : VodLists.isFav(_isShow(v), v.id);

  void _yellow() {
    final v = _sel;
    if (v == null) {
      toast(context, 'Pick a title first');
      return;
    }
    _toggleFav(v);
  }

  void _toggleFav(VodItem v) {
    if (_folder == _epsId) {
      removeFavEpisode(v.id);
      toast(context, 'Removed from favorite episodes');
    } else {
      final now = VodLists.toggleFav(_isShow(v), v);
      toast(context, now ? '★ Added "${v.name}" to favorites' : 'Removed "${v.name}" from favorites');
    }
    setState(() {
      if ((_folder == _favId || _folder == _epsId) && !_isFavStill(v)) {
        _items.removeWhere((x) => x.id == v.id);
        if (_selected >= _items.length) _selected = _items.length - 1;
      }
    });
  }

  bool _isFavStill(VodItem v) => _folder == _epsId ? favEpisodes().any((e) => '${e['id']}' == v.id) : VodLists.isFav(_isShow(v), v.id);

  Future<void> _searchBox() async {
    final v = await showSearchBox(context, hint: widget.series ? 'Show name' : 'Movie name', initial: _search);
    if (v == null || !mounted) return;
    _search = v;
    _openFolder(_folder ?? _firstFolder);
  }

  void _openItem(VodItem v) {
    if (_folder == _epsId) {
      final e = favEpisodes().where((x) => '${x['id']}' == v.id).firstOrNull;
      if (e != null) playFavEpisode(context, e);
      return;
    }
    if (_isShow(v)) {
      VodLists.markRecent(true, v);
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => ShowScreen(show: v))).then((_) {
        if (mounted) setState(() {});
      });
    } else {
      playMovie(context, v);
    }
  }

  void _tap(int i) {
    final v = _items[i];
    if (_wide(context)) {
      if (_selected == i) {
        _openItem(v);
      } else {
        setState(() => _selected = i);
      }
      return;
    }
    if (_isShow(v) || _folder == _epsId) {
      _openItem(v);
    } else {
      showModalBottomSheet(context: context, isScrollControlled: true, builder: (_) => MovieSheet(movie: v));
    }
  }

  // --------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final wide = _wide(context);
    final sel = _sel;
    final keys = [
      ColorKey(AppColors.keyRed, 'VIEW', _viewMenu),
      ColorKey(AppColors.keyGreen, _byName ? 'LATEST' : 'A–Z', _folder == null ? null : _toggleSort),
      ColorKey(AppColors.keyYellow, sel != null && _isFav(sel) ? 'UNFAVORITE' : 'FAVORITE', _folder == null ? null : _yellow),
      ColorKey(AppColors.keyBlue, 'SEARCH', _searchBox),
    ];

    if (_loadingFolders) {
      return ClassicScaffold(path: [_label], body: const Center(child: CircularProgressIndicator()));
    }

    if (_folder == null) {
      return ClassicScaffold(
        path: [_label],
        keys: [keys[0], keys[3]],
        body: ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          itemCount: _folders.length,
          itemBuilder: (_, i) => GlossyRow(
            title: _folders[i].title.toUpperCase(),
            height: 48,
            autofocus: i == 0,
            trailing: const Icon(Icons.chevron_right, color: Colors.white70),
            onTap: () => _openFolder(_folders[i].id),
          ),
        ),
      );
    }

    final path = [_label, _folderName.toUpperCase(), if (wide) _byName ? 'A–Z' : _oldest ? 'OLDEST' : 'LATEST', if (wide && _search.isNotEmpty) 'SEARCH: ${_search.toUpperCase()}'];
    final startedHere = widget.folderId == null && !wide;
    final list = _list();

    return ClassicScaffold(
      path: path,
      keys: wide ? keys : const [],
      onBack: startedHere ? () => setState(() => _folder = null) : null,
      body: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SideTab(label: 'FOLDERS', left: true, onTap: _pickFolder),
              const SizedBox(width: 14),
              _jump.list(SizedBox(width: 500, child: list), onLeft: () {
                if (startedHere) {
                  setState(() => _folder = null);
                } else {
                  Navigator.of(context).maybePop();
                }
              }),
              const SizedBox(width: 22),
              Expanded(
                child: _jump.panel(sel == null
                    ? const Center(child: Text('Pick a title to see it here.', style: TextStyle(color: AppColors.muted, fontSize: 17)))
                    : _folder == _epsId
                        ? Center(
                            child: FilledButton.icon(
                              onPressed: () => _openItem(sel),
                              icon: const Icon(Icons.play_arrow),
                              label: Text('PLAY ${sel.name.toUpperCase()}'),
                            ),
                          )
                        : VodDetail(
                            key: ValueKey('${widget.series}:${sel.id}:${_isFav(sel)}'),
                            item: sel,
                            series: _isShow(sel),
                            favorite: _isFav(sel),
                            onFavorite: () => _toggleFav(sel),
                          )),
              ),
              const SizedBox(width: 24),
            ])
          : Padding(
              // Upright phone: buttons, search, then the list.
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(child: PhoneButton(onTap: _viewMenu, child: const Text('◄  View'))),
                  const SizedBox(width: 10),
                  Expanded(
                    child: PhoneButton(
                      onTap: _toggleSort,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.sort, size: 22),
                        const SizedBox(width: 8),
                        Text(_byName ? 'A–Z' : 'Newest'),
                      ]),
                    ),
                  ),
                ]),
                const SizedBox(height: 10),
                InlineSearch(
                  hint: widget.series ? 'Search shows' : 'Search movies',
                  initial: _search,
                  onSearch: (v) {
                    if (v == _search) return;
                    _search = v;
                    _openFolder(_folder ?? _firstFolder);
                  },
                ),
                const SizedBox(height: 8),
                Expanded(child: list),
              ]),
            ),
    );
  }

  Widget _list() {
    if (_itemsError.isNotEmpty) return ErrorView(message: _itemsError, onRetry: () => _openFolder(_folder!));
    if (_items.isEmpty) {
      if (_loadingItems) return const Center(child: CircularProgressIndicator());
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
              _search.isNotEmpty
                  ? 'Nothing matches "$_search".'
                  : _folder == _favId
                      ? 'No favorites yet. Pick a title and press the yellow FAVORITE key to add it here.'
                      : _folder == _recId
                          ? 'Nothing yet. Titles you watch show up here.'
                          : _folder == _epsId
                              ? 'No favorite episodes yet. Open a show, pick an episode and press FAVORITE.'
                              : 'Nothing in this folder.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.muted, fontSize: 16)),
        ),
      );
    }
    final more = _page < _pages;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          itemCount: _items.length + (more ? 1 : 0),
          itemExtent: 55,
          itemBuilder: (_, i) {
            if (i >= _items.length) {
              return const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)));
            }
            final v = _items[i];
            final year = v.year.isNotEmpty && v.year != 'null' ? v.year : '';
            return GlossyRow(
              height: 52,
              leading: PosterThumb(url: v.poster, fallback: initials(v.name), width: 32, height: 44, fit: BoxFit.cover),
              title: '${_isFav(v) ? '★ ' : ''}${v.name}',
              subtitle: [if (year.isNotEmpty) year, if (_isShow(v) && _folder != _epsId) 'SERIES'].join(' · '),
              selected: i == _selected,
              autofocus: i == (_selected < 0 ? 0 : _selected),
              onFocused: _wide(context) ? () => setState(() => _selected = i) : null,
              onTap: () => _tap(i),
            );
          },
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
        child: Text('${_items.length} ${_search.isNotEmpty ? 'MATCHES' : 'TITLES'}${more ? (_search.isNotEmpty ? ' · SEARCHING $_page/$_pages…' : ' · LOADING MORE…') : ''}',
            style: const TextStyle(color: AppColors.muted, fontSize: 13, letterSpacing: 1, fontWeight: FontWeight.w600)),
      ),
    ]);
  }
}

// ------------------------------------------------------------- helpers

// MAG boxes use the title's files when its own command gives nothing.
Future<String> _movieUrl(VodItem m, {bool download = false}) async {
  final cmd = m.cmd == 'null' ? '' : m.cmd;
  if (!download) return Portal.instance.vodUrl(cmd, direct: m.direct, movieId: m.id);
  // The playing link first: some providers' download links answer "Not Found".
  try {
    return await Portal.instance.vodUrl(cmd, direct: m.direct, movieId: m.id);
  } catch (_) {
    return Portal.instance.vodUrl(cmd, direct: m.direct, movieId: m.id, forDownload: true);
  }
}

void playMovie(BuildContext context, VodItem m) {
  VodLists.markRecent(false, m);
  Navigator.of(context).push(playerRoute((_) => PlayerScreen.vod(title: m.name, resolve: () => _movieUrl(m), resumeKey: 'm:${m.id}')));
}

void downloadMovie(BuildContext context, VodItem m) {
  final added = Downloads.instance.add(id: 'movie:${m.id}', title: m.name, group: 'Movies', resolveUrl: () => _movieUrl(m, download: true));
  toast(context, added ? 'Downloading "${m.name}". See Downloads.' : 'Already in your downloads.');
}

/// Details on the right (big screens): poster, info, Play / Download,
/// or for a show its seasons and episodes.
class VodDetail extends StatelessWidget {
  final VodItem item;
  final bool series;
  final bool favorite;
  final VoidCallback? onFavorite;
  const VodDetail({super.key, required this.item, required this.series, this.favorite = false, this.onFavorite});

  @override
  Widget build(BuildContext context) {
    final year = item.year.isNotEmpty && item.year != 'null' ? item.year : '';
    final desc = item.description.isNotEmpty && item.description != 'null' ? item.description : '';
    final header = Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 16),
      child: ClassicPanel(
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          PosterThumb(url: item.poster, fallback: item.name, width: 160, height: 236, fit: BoxFit.cover),
          const SizedBox(width: 20),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item.name.toUpperCase(), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: 0.5)),
              if (year.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(year, style: const TextStyle(color: AppColors.muted, fontSize: 16))),
              if (desc.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(desc, maxLines: 7, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFD6E2F5), height: 1.45)),
                ),
              if (onFavorite != null && series) ...[
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  onPressed: onFavorite,
                  icon: Icon(favorite ? Icons.star : Icons.star_border, color: favorite ? AppColors.gold : null),
                  label: Text(favorite ? 'FAVORITE' : 'ADD TO FAVORITES'),
                ),
              ],
              if (!series) ...[
                const SizedBox(height: 18),
                Wrap(spacing: 10, runSpacing: 10, children: [
                  FilledButton.icon(
                    onPressed: () => playMovie(context, item),
                    icon: const Icon(Icons.play_arrow),
                    label: Text(Storage.position('m:${item.id}') > 0 ? 'RESUME ${mmss(Storage.position('m:${item.id}'))}' : 'PLAY'),
                    style: FilledButton.styleFrom(minimumSize: const Size(140, 50)),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => downloadMovie(context, item),
                    icon: const Icon(Icons.download),
                    label: const Text('DOWNLOAD'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(140, 50)),
                  ),
                  if (onFavorite != null)
                    OutlinedButton.icon(
                      onPressed: onFavorite,
                      icon: Icon(favorite ? Icons.star : Icons.star_border, color: favorite ? AppColors.gold : null),
                      label: Text(favorite ? 'FAVORITE' : 'ADD TO FAVORITES'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size(140, 50)),
                    ),
                ]),
              ],
            ]),
          ),
        ]),
      ),
    );
    if (series) return ShowBody(show: item, header: header);
    return ListView(padding: const EdgeInsets.only(bottom: 16), children: [header]);
  }
}

/// Phone pop-up for a movie.
class MovieSheet extends StatelessWidget {
  final VodItem movie;
  const MovieSheet({super.key, required this.movie});

  @override
  Widget build(BuildContext context) {
    final year = movie.year.isNotEmpty && movie.year != 'null' ? movie.year : '';
    final desc = movie.description.isNotEmpty && movie.description != 'null' ? movie.description : '';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(movie.name.toUpperCase(), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          if (year.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(year, style: const TextStyle(color: AppColors.muted))),
          if (desc.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(desc, maxLines: 6, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFD6E2F5), height: 1.4)),
            ),
          const SizedBox(height: 20),
          FilledButton.icon(
            autofocus: true,
            onPressed: () {
              final nav = Navigator.of(context);
              nav.pop();
              VodLists.markRecent(false, movie);
              nav.push(playerRoute((_) => PlayerScreen.vod(title: movie.name, resolve: () => _movieUrl(movie), resumeKey: 'm:${movie.id}')));
            },
            icon: const Icon(Icons.play_arrow),
            label: const Text('PLAY'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () {
              final messenger = ScaffoldMessenger.of(context);
              final added = Downloads.instance.add(id: 'movie:${movie.id}', title: movie.name, group: 'Movies', resolveUrl: () => _movieUrl(movie, download: true));
              Navigator.pop(context);
              messenger.showSnackBar(SnackBar(content: Text(added ? 'Downloading "${movie.name}". See Downloads.' : 'Already in your downloads.')));
            },
            icon: const Icon(Icons.download),
            label: const Text('DOWNLOAD'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
          ),
        ]),
      ),
    );
  }
}
