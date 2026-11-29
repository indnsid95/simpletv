import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../config.dart';
import '../models.dart';
import '../portal.dart';
import '../storage.dart';
import 'browse_widgets.dart';
import 'home_screen.dart';
import 'player_screen.dart';

/// Live TV, organised like a TV box:
///   wide screens:  folders | channels | preview box
///   phones:        folders → channels → full screen
class LiveTab extends StatefulWidget {
  const LiveTab({super.key});

  @override
  State<LiveTab> createState() => _LiveTabState();
}

class _LiveTabState extends State<LiveTab> {
  static const _fav = 'fav';
  static const _all = '*';

  List<Genre> _genres = [];
  bool _loadingFolders = true;
  String _error = '';

  String? _folder; // null = showing the folder list (phones)
  final List<Channel> _items = [];
  int _page = 0;
  int _pages = 1;
  bool _loadingItems = false;
  String _itemsError = '';
  String _search = '';
  Timer? _debounce;
  int _loadSeq = 0;
  int _selected = -1;
  Set<String> _favs = Storage.favorites;

  final ScrollController _scroll = ScrollController();
  final GlobalKey<LivePreviewState> _preview = GlobalKey<LivePreviewState>();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 800) _more();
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
      final g = await Portal.instance.liveGenres();
      if (!mounted) return;
      setState(() {
        _genres = g;
        _loadingFolders = false;
      });
      // Big screens open the first folder straight away.
      if (isWide(context)) _openFolder(_favs.isNotEmpty ? _fav : _all);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loadingFolders = false;
      });
    }
  }

  List<(String, String)> get _folders => [
        (_fav, 'Favorites'),
        (_all, 'All channels'),
        for (final g in _genres) (g.id, g.title),
      ];

  String get _folderName => _folders.firstWhere((f) => f.$1 == _folder, orElse: () => ('', 'Channels')).$2;

  void _openFolder(String id) {
    setState(() {
      _folder = id;
      _items.clear();
      _page = 0;
      _pages = 1;
      _selected = -1;
      _itemsError = '';
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _more();
  }

  /// Loads the next page of the folder; keeps going until the list is
  /// comfortably long, so big screens never look half empty.
  Future<void> _more() async {
    final folder = _folder;
    if (folder == null || _loadingItems || _page >= _pages) return;
    if (folder == _fav) {
      var favs = Storage.favChannels;
      if (_search.isNotEmpty) {
        final s = _search.toLowerCase();
        favs = favs.where((c) => c.name.toLowerCase().contains(s)).toList();
      }
      favs.sort((a, b) => a.number.compareTo(b.number));
      setState(() {
        _items
          ..clear()
          ..addAll(favs);
        _page = 1;
        _pages = 1;
      });
      return;
    }
    final seq = ++_loadSeq;
    setState(() => _loadingItems = true);
    try {
      final r = await Portal.instance.liveChannelsPage(folder, _page + 1, search: _search);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _page++;
        _pages = r.totalPages;
        _items.addAll(r.items);
        _loadingItems = false;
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
    _debounce = Timer(const Duration(milliseconds: 450), () {
      _search = v.trim();
      _loadSeq++;
      _loadingItems = false;
      if (_folder != null) _openFolder(_folder!);
    });
  }

  Future<void> _toggleFav(Channel c) async {
    await Storage.toggleFavorite(c);
    setState(() => _favs = Storage.favorites);
    if (_folder == _fav) _openFolder(_fav);
  }

  void _tapChannel(int i) {
    if (isWide(context)) {
      if (_selected == i) {
        _preview.currentState?.goFullScreen();
      } else {
        setState(() => _selected = i);
        Storage.setLastChannel(_items[i].id);
      }
    } else {
      Storage.setLastChannel(_items[i].id);
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen.live(channels: List.of(_items), index: i)));
    }
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    if (_loadingFolders) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) return ErrorView(message: _error, onRetry: _loadFolders);

    if (!isWide(context)) {
      if (_folder == null) {
        return FolderPane(title: 'Live TV', folders: _folders, selected: null, onSelect: _openFolder);
      }
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _folder = null);
        },
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          BackHeader(title: _folderName, onBack: () => setState(() => _folder = null)),
          PaneSearch(hint: 'Search $_folderName', onChanged: _onSearch),
          Expanded(child: _channelList()),
        ]),
      );
    }

    final sel = _selected >= 0 && _selected < _items.length ? _items[_selected] : null;
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(width: 250, child: FolderPane(title: 'Live TV', folders: _folders, selected: _folder, onSelect: _openFolder)),
      const VerticalDivider(width: 1, color: AppColors.surface2),
      SizedBox(
        width: 380,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PaneSearch(hint: 'Search $_folderName', onChanged: _onSearch),
          Expanded(child: _channelList()),
        ]),
      ),
      const VerticalDivider(width: 1, color: AppColors.surface2),
      Expanded(
        child: sel == null
            ? const Center(
                child: Text('Pick a channel to preview it.\nPick it again for full screen.',
                    textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted, height: 1.5)))
            : LivePreview(key: _preview, channels: _items, index: _selected),
      ),
    ]);
  }

  Widget _channelList() {
    if (_itemsError.isNotEmpty) return ErrorView(message: _itemsError, onRetry: () => _openFolder(_folder!));
    if (_items.isEmpty) {
      if (_loadingItems) return const Center(child: CircularProgressIndicator());
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _folder == _fav ? 'No favorites yet.\nTap the star next to a channel to add it here.' : 'No channels in this folder.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.muted, height: 1.5),
          ),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      itemCount: _items.length + (_page < _pages ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= _items.length) {
          return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)));
        }
        final c = _items[i];
        final fav = _favs.contains(c.id);
        final on = i == _selected;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: ListTile(
            selected: on,
            selectedTileColor: AppColors.accent,
            selectedColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            onTap: () => _tapChannel(i),
            leading: Row(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                width: 40,
                child: Text(c.number > 0 ? '${c.number}' : '', textAlign: TextAlign.right,
                    style: TextStyle(color: on ? Colors.white : AppColors.muted, fontSize: 13)),
              ),
              const SizedBox(width: 10),
              PosterThumb(url: c.logo, fallback: initials(c.name), width: 44, height: 44),
            ]),
            title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            trailing: IconButton(
              tooltip: fav ? 'Remove from favorites' : 'Add to favorites',
              icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? const Color(0xFFFFC53D) : (on ? Colors.white70 : AppColors.muted)),
              onPressed: () => _toggleFav(c),
            ),
          ),
        );
      },
    );
  }
}

/// The square box on the right: plays the selected channel small,
/// with what's on now and next, and a Full screen button.
class LivePreview extends StatefulWidget {
  final List<Channel> channels;
  final int index;
  const LivePreview({super.key, required this.channels, required this.index});

  @override
  State<LivePreview> createState() => LivePreviewState();
}

class LivePreviewState extends State<LivePreview> {
  final Player _player = Player();
  late final VideoController _video = VideoController(_player);
  List<EpgItem> _epg = const [];
  String _error = '';
  bool _loading = true;
  int _seq = 0;
  StreamSubscription<String>? _errSub;
  StreamSubscription<bool>? _bufSub;

  Channel get _ch => widget.channels[widget.index];

  @override
  void initState() {
    super.initState();
    _errSub = _player.stream.error.listen((e) {
      if (mounted && e.isNotEmpty) setState(() => _error = "This channel isn't playing right now.");
    });
    _bufSub = _player.stream.buffering.listen((b) {
      if (mounted && !b && _loading) setState(() => _loading = false);
    });
    _open();
  }

  @override
  void didUpdateWidget(LivePreview old) {
    super.didUpdateWidget(old);
    if (_ch.id != _openedId) _open();
  }

  String _openedId = '';

  Future<void> _open() async {
    final seq = ++_seq;
    final ch = _ch;
    _openedId = ch.id;
    setState(() {
      _error = '';
      _loading = true;
      _epg = const [];
    });
    try {
      final url = await Portal.instance.liveUrl(ch);
      if (!mounted || seq != _seq) return;
      await _player.open(Media(url, httpHeaders: Portal.instance.streamHeaders));
      final e = await Portal.instance.shortEpg(ch);
      if (mounted && seq == _seq) setState(() => _epg = e);
    } catch (e) {
      if (mounted && seq == _seq) setState(() => _error = e is PortalException ? e.message : "Couldn't start this channel.");
    }
  }

  Future<void> goFullScreen() async {
    final seq = ++_seq;
    await _player.stop();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen.live(channels: List.of(widget.channels), index: widget.index),
    ));
    if (mounted && seq == _seq) _open();
  }

  @override
  void dispose() {
    _seq++;
    _errSub?.cancel();
    _bufSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  String _fmt(DateTime? t) => t == null ? '' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final ch = _ch;
    final now = _epg.isNotEmpty ? _epg.first : null;
    return ListView(padding: const EdgeInsets.all(20), children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(fit: StackFit.expand, children: [
            Container(color: Colors.black),
            LayoutBuilder(
              builder: (_, box) => Video(
                controller: _video,
                width: box.maxWidth,
                height: box.maxHeight,
                fit: BoxFit.contain,
                fill: Colors.black,
                controls: NoVideoControls,
              ),
            ),
            if (_loading && _error.isEmpty) const Center(child: CircularProgressIndicator(color: Colors.white)),
            if (_error.isNotEmpty)
              Center(child: Padding(padding: const EdgeInsets.all(16), child: Text(_error, textAlign: TextAlign.center))),
            Positioned(
              left: 12,
              top: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: AppColors.live, borderRadius: BorderRadius.circular(6)),
                child: const Text('LIVE', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white)),
              ),
            ),
            Positioned.fill(
              child: Material(
                color: Colors.transparent,
                child: InkWell(onTap: goFullScreen, focusColor: Colors.white10),
              ),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 16),
      Text('${ch.number > 0 ? '${ch.number} · ' : ''}${ch.name}', style: const TextStyle(color: AppColors.muted, fontSize: 15)),
      const SizedBox(height: 6),
      Text(now?.title.isNotEmpty == true ? now!.title : ch.name, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
      if (now?.start != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('${_fmt(now!.start)}${now.end != null ? ' – ${_fmt(now.end)}' : ''}', style: const TextStyle(color: AppColors.muted)),
        ),
      const SizedBox(height: 16),
      Row(children: [
        FilledButton.icon(
          onPressed: goFullScreen,
          icon: const Icon(Icons.fullscreen),
          label: const Text('Full screen'),
          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
        ),
        const SizedBox(width: 10),
        OutlinedButton.icon(
          onPressed: _open,
          icon: const Icon(Icons.refresh),
          label: const Text('Reload'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
        ),
      ]),
      if (_epg.length > 1) ...[
        const SizedBox(height: 22),
        const Text('COMING UP', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.muted, letterSpacing: 0.6)),
        const SizedBox(height: 6),
        for (final e in _epg.skip(1))
          Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.surface2))),
            child: Row(children: [
              SizedBox(width: 64, child: Text(_fmt(e.start), style: const TextStyle(color: AppColors.muted))),
              Expanded(child: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ]),
          ),
      ],
    ]);
  }
}
