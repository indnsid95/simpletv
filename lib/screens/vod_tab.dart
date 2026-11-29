import 'dart:async';

import 'package:flutter/material.dart';

import '../config.dart';
import '../downloads.dart';
import '../models.dart';
import '../portal.dart';
import 'home_screen.dart';
import 'player_screen.dart';
import 'show_screen.dart';

/// Movies (series: false) or TV Shows (series: true).
class VodTab extends StatefulWidget {
  final bool series;
  const VodTab({super.key, required this.series});

  @override
  State<VodTab> createState() => _VodTabState();
}

class _VodTabState extends State<VodTab> {
  List<Genre> _cats = [];
  String _cat = '';
  final List<VodItem> _items = [];
  int _page = 0;
  int _pages = 1;
  bool _loading = true;
  bool _loadingMore = false;
  String _error = '';
  String _search = '';
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final cats = await Portal.instance.vodCategories(series: widget.series);
      if (!mounted) return;
      _cats = cats;
      _cat = cats.isNotEmpty ? cats.first.id : '*';
      await _reload();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = '';
      _items.clear();
      _page = 0;
      _pages = 1;
    });
    await _more();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _more() async {
    if (_loadingMore || _page >= _pages) return;
    _loadingMore = true;
    try {
      final r = await Portal.instance.vodItems(series: widget.series, categoryId: _cat, page: _page + 1, search: _search);
      if (!mounted) return;
      setState(() {
        _page++;
        _pages = r.totalPages;
        _items.addAll(r.items);
      });
    } catch (e) {
      if (mounted && _items.isEmpty) setState(() => _error = e.toString());
    } finally {
      _loadingMore = false;
    }
  }

  void _open(VodItem item) {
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

  @override
  Widget build(BuildContext context) {
    final label = widget.series ? 'TV Shows' : 'Movies';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
        child: Text(label, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: TextField(
          onChanged: (v) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 500), () {
              _search = v.trim();
              _reload();
            });
          },
          decoration: InputDecoration(
            hintText: 'Search ${label.toLowerCase()}',
            prefixIcon: const Icon(Icons.search),
            fillColor: AppColors.surface,
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
          ),
        ),
      ),
      if (_cats.length > 1)
        CategoryChips(
          items: [for (final g in _cats) (g.id, g.title)],
          selected: _cat,
          onSelected: (id) {
            _cat = id;
            _reload();
          },
        ),
      const SizedBox(height: 8),
      Expanded(child: _body()),
    ]);
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) return ErrorView(message: _error, onRetry: _init);
    if (_items.isEmpty) return const Center(child: Text('Nothing here.', style: TextStyle(color: AppColors.muted)));
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.pixels > n.metrics.maxScrollExtent - 600) _more();
        return false;
      },
      child: GridView.builder(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 180,
          mainAxisSpacing: 14,
          crossAxisSpacing: 12,
          childAspectRatio: 0.56,
        ),
        itemCount: _items.length,
        itemBuilder: (_, i) => PosterCard(item: _items[i], autofocus: i == 0, onTap: () => _open(_items[i])),
      ),
    );
  }
}

class PosterCard extends StatelessWidget {
  final VodItem item;
  final VoidCallback onTap;
  final bool autofocus;
  const PosterCard({super.key, required this.item, required this.onTap, this.autofocus = false});

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      color: AppColors.surface2,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(8),
      child: Text(item.name, textAlign: TextAlign.center, maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFC9D1DC))),
    );
    return InkWell(
      autofocus: autofocus,
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      focusColor: Colors.white24,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox.expand(
                child: item.poster.isEmpty
                    ? placeholder
                    : Image.network(item.poster, fit: BoxFit.cover, errorBuilder: (_, __, ___) => placeholder),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          if (item.year.isNotEmpty && item.year != 'null')
            Text(item.year, style: const TextStyle(color: AppColors.muted, fontSize: 12)),
        ]),
      ),
    );
  }
}

class MovieSheet extends StatelessWidget {
  final VodItem movie;
  const MovieSheet({super.key, required this.movie});

  Future<String> _url({bool download = false}) =>
      Portal.instance.vodUrl(movie.cmd, direct: movie.direct, forDownload: download);

  @override
  Widget build(BuildContext context) {
    final dlId = 'movie:${movie.id}';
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
              nav.push(MaterialPageRoute(builder: (_) => PlayerScreen.vod(title: movie.name, resolve: _url)));
            },
            icon: const Icon(Icons.play_arrow),
            label: const Text('Play'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () {
              final added = Downloads.instance.add(id: dlId, title: movie.name, group: 'Movies', resolveUrl: () => _url(download: true));
              final messenger = ScaffoldMessenger.of(context);
              Navigator.pop(context);
              messenger.showSnackBar(SnackBar(
                content: Text(added ? 'Downloading "${movie.name}". See the Downloads tab.' : 'Already in your downloads.'),
              ));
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
