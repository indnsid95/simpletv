import 'package:flutter/material.dart';

import '../config.dart';
import '../models.dart';
import '../portal.dart';
import '../storage.dart';
import 'home_screen.dart';
import 'player_screen.dart';

class LiveTab extends StatefulWidget {
  const LiveTab({super.key});

  @override
  State<LiveTab> createState() => _LiveTabState();
}

class _LiveTabState extends State<LiveTab> {
  List<Genre> _genres = [];
  List<Channel> _all = [];
  String _cat = 'all';
  String _search = '';
  bool _loading = true;
  String _error = '';
  Set<String> _favs = Storage.favorites;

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
      final g = await Portal.instance.liveGenres();
      final c = await Portal.instance.liveChannels();
      if (!mounted) return;
      setState(() {
        _genres = g;
        _all = c;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<Channel> get _visible {
    Iterable<Channel> list = _all;
    if (_cat == 'fav') {
      list = list.where((c) => _favs.contains(c.id));
    } else if (_cat != 'all') {
      list = list.where((c) => c.genreId == _cat);
    }
    if (_search.isNotEmpty) {
      final s = _search.toLowerCase();
      list = list.where((c) => c.name.toLowerCase().contains(s) || '${c.number}' == s);
    }
    return list.toList();
  }

  Future<void> _toggleFav(Channel c) async {
    final f = {..._favs};
    if (!f.remove(c.id)) f.add(c.id);
    await Storage.setFavorites(f);
    setState(() => _favs = f);
  }

  void _play(List<Channel> list, int index) {
    Storage.setLastChannel(list[index].id);
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen.live(channels: list, index: index)));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) return ErrorView(message: _error, onRetry: _load);
    final visible = _visible;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
        child: Row(children: [
          const Text('Live TV', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
          const Spacer(),
          Text('${_all.length} channels', style: const TextStyle(color: AppColors.muted)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: TextField(
          onChanged: (v) => setState(() => _search = v.trim()),
          decoration: const InputDecoration(
            hintText: 'Search channels',
            prefixIcon: Icon(Icons.search),
            fillColor: AppColors.surface,
            contentPadding: EdgeInsets.symmetric(vertical: 12),
          ),
        ),
      ),
      CategoryChips(
        items: [('all', 'All'), ('fav', 'Favorites'), for (final g in _genres) (g.id, g.title)],
        selected: _cat,
        onSelected: (id) => setState(() => _cat = id),
      ),
      const SizedBox(height: 8),
      Expanded(
        child: visible.isEmpty
            ? Center(
                child: Text(_cat == 'fav' ? 'No favorites yet. Tap the star next to a channel.' : 'No channels found.',
                    style: const TextStyle(color: AppColors.muted)))
            : ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                itemCount: visible.length,
                itemBuilder: (_, i) {
                  final c = visible[i];
                  final fav = _favs.contains(c.id);
                  return ListTile(
                    autofocus: i == 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    onTap: () => _play(visible, i),
                    leading: Row(mainAxisSize: MainAxisSize.min, children: [
                      SizedBox(
                        width: 36,
                        child: Text('${c.number}', textAlign: TextAlign.right, style: const TextStyle(color: AppColors.muted, fontSize: 13)),
                      ),
                      const SizedBox(width: 12),
                      _Logo(url: c.logo, name: c.name),
                    ]),
                    title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                    trailing: IconButton(
                      tooltip: fav ? 'Remove from favorites' : 'Add to favorites',
                      icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? const Color(0xFFFFC53D) : AppColors.muted),
                      onPressed: () => _toggleFav(c),
                    ),
                  );
                },
              ),
      ),
    ]);
  }
}

class _Logo extends StatelessWidget {
  final String url;
  final String name;
  const _Logo({required this.url, required this.name});

  @override
  Widget build(BuildContext context) {
    final fallback = Center(
      child: Text(
        name.isEmpty ? '?' : name.characters.take(2).toString().toUpperCase(),
        style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFFC9D1DC)),
      ),
    );
    return Container(
      width: 48,
      height: 48,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(10)),
      child: url.isEmpty
          ? fallback
          : Image.network(url, fit: BoxFit.contain, errorBuilder: (_, __, ___) => fallback),
    );
  }
}
