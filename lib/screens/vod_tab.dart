import 'dart:async';

import 'package:flutter/material.dart';

import '../config.dart';
import '../downloads.dart';
import '../models.dart';
import '../portal.dart';
import 'browse_widgets.dart';
import 'home_screen.dart';
import 'player_screen.dart';
import 'show_screen.dart';

/// Movies (series: false) or TV Shows (series: true).
///   wide screens:  folders | titles | details box
///   phones:        folders → poster grid → details
class VodTab extends StatefulWidget {
  final bool series;
  const VodTab({super.key, required this.series});

  @override
  State<VodTab> createState() => _VodTabState();
}

class _VodTabState extends State<VodTab> {
  List<Genre> _cats = [];
  bool _loadingFolders = true;
  String _error = '';

  String? _folder;
  final List<VodItem> _items = [];
  int _page = 0;
  int _pages = 1;
  bool _loadingItems = false;
  String _itemsError = '';
  String _search = '';
  Timer? _debounce;
  int _loadSeq = 0;
  int _selected = -1;
  final ScrollController _scroll = ScrollController();

  String get _label => widget.series ? 'TV Shows' : 'Movies';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 900) _more();
    });
    _loadFolders();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadFolders() async {
    setState(() {
      _loadingFolders = true;
      _error = '';
    });
    try {
      var cats = await Portal.instance.vodCategories(series: widget.series);
      if (cats.isEmpty) cats = const [Genre('*', 'All')];
      if (!mounted) return;
      setState(() {
        _cats = cats;
        _loadingFolders = false;
      });
      if (isWide(context)) _openFolder(cats.first.id);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loadingFolders = false;
      });
    }
  }

  List<(String, String)> get _folders => [for (final c in _cats) (c.id, c.title)];

  String get _folderName => _folders.firstWhere((f) => f.$1 == _folder, orElse: () => ('', _label)).$2;

  void _openFolder(String id) {
    _loadSeq++;
    setState(() {
      _folder = id;
      _items.clear();
      _page = 0;
      _pages = 1;
      _selected = -1;
      _itemsError = '';
      _loadingItems = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _more();
  }

  /// Loads the next page; keeps going until there's plenty on screen.
  Future<void> _more() async {
    final folder = _folder;
    if (folder == null || _loadingItems || _page >= _pages) return;
    final seq = ++_loadSeq;
    setState(() => _loadingItems = true);
    try {
      final r = await Portal.instance.vodItems(series: widget.series, categoryId: folder, page: _page + 1, search: _search);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _page++;
        _pages = r.totalPages;
        _items.addAll(r.items);
        _loadingItems = false;
        if (_selected < 0 && _items.isNotEmpty && isWide(context)) _selected = 0;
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

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      _search = v.trim();
      if (_folder != null) _openFolder(_folder!);
    });
  }

  void _openOnPhone(VodItem item) {
    if (widget.series || item.isSeries) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => ShowScreen(show: item)));
    } else {
      showModalBottomSheet(
        context: context,
        backgroundColor: AppColors.surface,
        isScrollControlled: true,
        builder: (_) => MovieSheet(movie: item),
      );
    }
  }

  void _tapWide(int i) {
    final item = _items[i];
    if (_selected == i && !(widget.series || item.isSeries)) {
      playMovie(context, item);
    } else {
      setState(() => _selected = i);
    }
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    if (_loadingFolders) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) return ErrorView(message: _error, onRetry: _loadFolders);

    if (!isWide(context)) {
      if (_folder == null) {
        return FolderPane(title: _label, folders: _folders, selected: null, onSelect: _openFolder);
      }
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _folder = null);
        },
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          BackHeader(title: _folderName, onBack: () => setState(() => _folder = null)),
          PaneSearch(hint: 'Search ${_label.toLowerCase()}', onChanged: _onSearch),
          Expanded(child: _grid()),
        ]),
      );
    }

    final sel = _selected >= 0 && _selected < _items.length ? _items[_selected] : null;
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(width: 250, child: FolderPane(title: _label, folders: _folders, selected: _folder, onSelect: _openFolder)),
      const VerticalDivider(width: 1, color: AppColors.surface2),
      SizedBox(
        width: 380,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PaneSearch(hint: 'Search ${_label.toLowerCase()}', onChanged: _onSearch),
          Expanded(child: _list()),
        ]),
      ),
      const VerticalDivider(width: 1, color: AppColors.surface2),
      Expanded(
        child: sel == null
            ? Center(child: Text('Pick a title to see it here.', style: const TextStyle(color: AppColors.muted)))
            : VodDetail(key: ValueKey('${widget.series}:${sel.id}'), item: sel, series: widget.series || sel.isSeries),
      ),
    ]);
  }

  Widget? _emptyOrError() {
    if (_itemsError.isNotEmpty) return ErrorView(message: _itemsError, onRetry: () => _openFolder(_folder!));
    if (_items.isEmpty) {
      if (_loadingItems) return const Center(child: CircularProgressIndicator());
      return const Center(child: Text('Nothing in this folder.', style: TextStyle(color: AppColors.muted)));
    }
    return null;
  }

  Widget _list() {
    final e = _emptyOrError();
    if (e != null) return e;
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      itemCount: _items.length + (_page < _pages ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= _items.length) {
          return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)));
        }
        final v = _items[i];
        final on = i == _selected;
        final year = v.year.isNotEmpty && v.year != 'null' ? v.year : '';
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: ListTile(
            selected: on,
            selectedTileColor: AppColors.accent,
            selectedColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            onTap: () => _tapWide(i),
            leading: PosterThumb(url: v.poster, fallback: initials(v.name), width: 40, height: 58, fit: BoxFit.cover),
            title: Text(v.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: year.isEmpty ? null : Text(year, style: TextStyle(color: on ? Colors.white70 : AppColors.muted)),
          ),
        );
      },
    );
  }

  Widget _grid() {
    final e = _emptyOrError();
    if (e != null) return e;
    return GridView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        childAspectRatio: 0.56,
      ),
      itemCount: _items.length,
      itemBuilder: (_, i) => PosterCard(item: _items[i], autofocus: i == 0, onTap: () => _openOnPhone(_items[i])),
    );
  }
}

Future<String> _movieUrl(VodItem m, {bool download = false}) =>
    Portal.instance.vodUrl(m.cmd, direct: m.direct, forDownload: download);

void playMovie(BuildContext context, VodItem m) {
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen.vod(title: m.name, resolve: () => _movieUrl(m))));
}

void downloadMovie(BuildContext context, VodItem m) {
  final added = Downloads.instance.add(id: 'movie:${m.id}', title: m.name, group: 'Movies', resolveUrl: () => _movieUrl(m, download: true));
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(added ? 'Downloading "${m.name}". See the Downloads tab.' : 'Already in your downloads.'),
  ));
}

/// The details box on the right (big screens).
class VodDetail extends StatelessWidget {
  final VodItem item;
  final bool series;
  const VodDetail({super.key, required this.item, required this.series});

  @override
  Widget build(BuildContext context) {
    final year = item.year.isNotEmpty && item.year != 'null' ? item.year : '';
    final desc = item.description.isNotEmpty && item.description != 'null' ? item.description : '';
    final header = Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 20),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        PosterThumb(url: item.poster, fallback: item.name, width: 170, height: 250, fit: BoxFit.cover),
        const SizedBox(width: 22),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(item.name, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
            if (year.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(year, style: const TextStyle(color: AppColors.muted, fontSize: 16))),
            if (desc.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(desc, maxLines: 7, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFC9D1DC), height: 1.45)),
              ),
            if (!series) ...[
              const SizedBox(height: 20),
              Wrap(spacing: 10, runSpacing: 10, children: [
                FilledButton.icon(
                  autofocus: true,
                  onPressed: () => playMovie(context, item),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Play'),
                  style: FilledButton.styleFrom(minimumSize: const Size(140, 52)),
                ),
                OutlinedButton.icon(
                  onPressed: () => downloadMovie(context, item),
                  icon: const Icon(Icons.download),
                  label: const Text('Download'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(140, 52)),
                ),
              ]),
            ],
          ]),
        ),
      ]),
    );
    if (series) return ShowBody(show: item, header: header);
    return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 24), children: [header]);
  }
}

class PosterCard extends StatelessWidget {
  final VodItem item;
  final VoidCallback onTap;
  final bool autofocus;
  const PosterCard({super.key, required this.item, required this.onTap, this.autofocus = false});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      autofocus: autofocus,
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      focusColor: Colors.white24,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) => PosterThumb(url: item.poster, fallback: item.name, width: box.maxWidth, height: box.maxHeight, fit: BoxFit.cover),
            ),
          ),
          const SizedBox(height: 6),
          Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          if (item.year.isNotEmpty && item.year != 'null') Text(item.year, style: const TextStyle(color: AppColors.muted, fontSize: 12)),
        ]),
      ),
    );
  }
}

/// Phone pop-up for a movie.
class MovieSheet extends StatelessWidget {
  final VodItem movie;
  const MovieSheet({super.key, required this.movie});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(movie.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          if (movie.year.isNotEmpty && movie.year != 'null')
            Padding(padding: const EdgeInsets.only(top: 4), child: Text(movie.year, style: const TextStyle(color: AppColors.muted))),
          if (movie.description.isNotEmpty && movie.description != 'null')
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(movie.description, maxLines: 6, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFC9D1DC), height: 1.4)),
            ),
          const SizedBox(height: 20),
          FilledButton.icon(
            autofocus: true,
            onPressed: () {
              final nav = Navigator.of(context);
              nav.pop();
              nav.push(MaterialPageRoute(builder: (_) => PlayerScreen.vod(title: movie.name, resolve: () => _movieUrl(movie))));
            },
            icon: const Icon(Icons.play_arrow),
            label: const Text('Play'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () {
              final messenger = ScaffoldMessenger.of(context);
              final added = Downloads.instance.add(
                  id: 'movie:${movie.id}', title: movie.name, group: 'Movies', resolveUrl: () => _movieUrl(movie, download: true));
              Navigator.pop(context);
              messenger.showSnackBar(SnackBar(content: Text(added ? 'Downloading "${movie.name}". See the Downloads tab.' : 'Already in your downloads.')));
            },
            icon: const Icon(Icons.download),
            label: const Text('Download'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
          ),
        ]),
      ),
    );
  }
}
