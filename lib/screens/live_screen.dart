import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../engine.dart';

import '../config.dart';
import '../models.dart';
import '../players.dart';
import '../portal.dart';
import '../storage.dart';
import '../theme.dart';
import 'browse_widgets.dart';
import 'home_screen.dart';
import 'catchup.dart';
import 'player_screen.dart';

/// Live TV in the classic style:
///   big screens: channel list on the left, live preview + guide on the right
///   phones:      folder list → channel list → full screen
/// Coloured keys: red Folders, green Sort, yellow Favorite, blue Search.
class LiveScreen extends StatefulWidget {
  final String? folderId;
  const LiveScreen({super.key, this.folderId});

  @override
  State<LiveScreen> createState() => _LiveScreenState();
}

class _LiveScreenState extends State<LiveScreen> {
  static const _fav = 'fav';
  static const _all = '*';

  List<Genre> _folders = const [];
  bool _loadingFolders = true;

  String? _folder;
  final List<Channel> _items = [];
  int _page = 0;
  int _pages = 1;
  bool _loadingItems = false;
  String _itemsError = '';
  String _search = '';
  bool _byName = false;
  int _loadSeq = 0;
  final RemoteJump _jump = RemoteJump();
  int _selected = -1; // the channel playing in the preview box
  int _hl = -1; // the row the remote is on (doesn't play until OK)
  int get _cur => _hl >= 0 && _hl < _items.length ? _hl : _selected;
  Set<String> _favs = Storage.favorites;

  final ScrollController _scroll = ScrollController();
  final GlobalKey<LivePreviewState> _preview = GlobalKey<LivePreviewState>();

  // Every device uses the TV layout (see TvCanvas in main.dart).
  bool _wide(BuildContext c) => !isPhonePortrait(c);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels > _scroll.position.maxScrollExtent - 800) _more();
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
    final f = await FolderCache.get(Section.live);
    if (!mounted) return;
    setState(() {
      _folders = f.isEmpty ? const [Genre(_fav, 'Favorites'), Genre(_all, 'All channels')] : f;
      _loadingFolders = false;
    });
    final start = widget.folderId ?? (_wide(context) ? (_favs.isNotEmpty ? _fav : _all) : null);
    if (start != null) _openFolder(start);
  }

  String get _folderName => _folders.firstWhere((g) => g.id == _folder, orElse: () => const Genre('', 'Channels')).title;

  void _openFolder(String id) {
    _loadSeq++;
    setState(() {
      _folder = id;
      _items.clear();
      _page = 0;
      _pages = 1;
      _selected = -1;
      _hl = -1;
      _itemsError = '';
      _loadingItems = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _more();
  }

  void _sortItems() {
    if (_byName) {
      _items.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    } else {
      _items.sort((a, b) => a.number.compareTo(b.number));
    }
  }

  /// Loads the next page; keeps going until the list is comfortably long.
  Future<void> _more() async {
    final folder = _folder;
    if (folder == null || _loadingItems || _page >= _pages) return;
    if (folder == _fav) {
      var favs = Storage.favChannels;
      if (_search.isNotEmpty) {
        final s = _search.toLowerCase();
        favs = favs.where((c) => c.name.toLowerCase().contains(s)).toList();
      }
      setState(() {
        _items
          ..clear()
          ..addAll(favs);
        _sortItems();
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
      final keepId = _selected >= 0 && _selected < _items.length ? _items[_selected].id : null;
      setState(() {
        _page++;
        _pages = r.totalPages;
        _items.addAll(r.items);
        if (_byName) _sortItems();
        _loadingItems = false;
        // Nothing plays until you press OK on a channel.
        if (keepId != null) _selected = _items.indexWhere((c) => c.id == keepId);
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

  // ------------------------------------------------------- coloured keys

  Future<void> _pickFolder() async {
    final id = await showFolderPicker(context, title: 'LIVE TV FOLDERS', folders: [for (final g in _folders) (g.id, g.title)], selected: _folder, editLabel: 'Hide or show folders…');
    if (!mounted || id == null) return;
    if (id == '__edit__') {
      final changed = await manageFolders(context, 'live', 'LIVE TV · HIDE OR SHOW FOLDERS', () async => [for (final g in await FolderCache.all(Section.live)) (g.id, g.title)]);
      if (changed && mounted) await _loadFoldersOnly();
      if (mounted) _pickFolder();
      return;
    }
    _openFolder(id);
  }

  Future<void> _loadFoldersOnly() async {
    final f = await FolderCache.get(Section.live);
    if (!mounted) return;
    setState(() => _folders = f.isEmpty ? const [Genre(_fav, 'Favorites'), Genre(_all, 'All channels')] : f);
  }

  void _toggleSort() {
    setState(() {
      _byName = !_byName;
      final keepId = _selected >= 0 && _selected < _items.length ? _items[_selected].id : null;
      _sortItems();
      if (keepId != null) _selected = _items.indexWhere((c) => c.id == keepId);
    });
    toast(context, _byName ? 'Sorted by name' : 'Sorted by number');
  }

  Future<void> _toggleFav([Channel? ch]) async {
    final c = ch ?? (_cur >= 0 && _cur < _items.length ? _items[_cur] : null);
    if (c == null) {
      toast(context, 'Pick a channel first');
      return;
    }
    final had = _favs.contains(c.id);
    await Storage.toggleFavorite(c);
    if (!mounted) return;
    setState(() => _favs = Storage.favorites);
    toast(context, had ? 'Removed from favorites' : 'Added to favorites');
    if (_folder == _fav) _openFolder(_fav);
  }

  Future<void> _searchBox() async {
    final v = await showSearchBox(context, hint: 'Channel name', initial: _search);
    if (v == null || !mounted) return;
    _search = v;
    _openFolder(_folder ?? _all);
  }

  Future<void> _guide() async {
    final i = _cur;
    if (i < 0 || i >= _items.length) return;
    final ch = _items[i];
    final epg = await Portal.instance.shortEpg(ch);
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF123F80),
        title: Text('TV GUIDE · ${ch.name}', style: const TextStyle(fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: 460,
          child: epg.isEmpty
              ? const Text('No guide information for this channel.', style: TextStyle(color: AppColors.muted))
              : Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final e in epg)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(children: [
                        SizedBox(width: 70, child: Text(hhmm(e.start), style: const TextStyle(fontWeight: FontWeight.w700))),
                        Expanded(child: Text(e.title)),
                      ]),
                    ),
                ]),
        ),
        actions: [FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx), child: const Text('CLOSE'))],
      ),
    );
  }

  /// OK / tap plays the channel in the preview box; OK again on it goes full screen.
  void _tap(int i) {
    if (_selected == i) {
      final p = _preview.currentState;
      if (p != null) {
        p.goFullScreen();
      } else {
        Navigator.of(context).push(playerRoute((_) => PlayerScreen.live(channels: List.of(_items), index: i)));
      }
    } else {
      setState(() => _selected = i);
    }
  }

  // --------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final wide = _wide(context);
    final keys = [
      ColorKey(AppColors.keyRed, 'FOLDERS', _pickFolder),
      ColorKey(AppColors.keyGreen, 'SORT', _folder == null ? null : _toggleSort),
      ColorKey(AppColors.keyYellow, 'FAVORITE', _folder == null ? null : () => _toggleFav()),
      ColorKey(AppColors.keyBlue, 'SEARCH', _searchBox),
    ];

    if (_loadingFolders) {
      return ClassicScaffold(path: const ['LIVE TV'], body: const Center(child: CircularProgressIndicator()));
    }

    // Phones start with the folder list.
    if (_folder == null) {
      return ClassicScaffold(
        path: const ['LIVE TV'],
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

    final path = ['LIVE TV', _folderName.toUpperCase(), _byName ? 'BY NAME' : 'BY NUMBER', if (wide && _search.isNotEmpty) 'SEARCH: ${_search.toUpperCase()}'];
    final startedHere = widget.folderId == null && !wide;
    final list = _channelList();
    final hasSel = _selected >= 0 && _selected < _items.length;

    if (!wide) return _phone(path, list, hasSel, startedHere);

    return ClassicScaffold(
      path: path,
      keys: keys,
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
                child: _selected >= 0 && _selected < _items.length
                    ? _jump.panel(LivePreview(
                        key: _preview,
                        channels: _items,
                        index: _selected,
                        onGuide: _guide,
                        onCatchup: () {
                          if (_selected < 0 || _selected >= _items.length) return;
                          openCatchup(context, _items[_selected],
                              stopLive: () async => _preview.currentState?.stopPlayback(),
                              resumeLive: () => _preview.currentState?.reopen());
                        },
                        onIndexChanged: (i) {
                          if (i < _items.length) setState(() => _selected = i);
                        },
                      ))
                    : const Center(
                        child: Text('Pick a channel to preview it.\nPick it again for full screen.',
                            textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted, height: 1.5, fontSize: 17))),
              ),
              const SizedBox(width: 14),
              SideTab(label: 'TV GUIDE', left: false, onTap: _guide),
            ])
          : Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: list),
    );
  }

  /// Upright phone: buttons, preview, guide, sort / favourite, search, list.
  Widget _phone(List<String> path, Widget list, bool hasSel, bool startedHere) {
    return ClassicScaffold(
      path: path,
      onBack: startedHere ? () => setState(() => _folder = null) : null,
      body: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: PhoneButton(onTap: _pickFolder, child: const Text('◄  Folders'))),
            const SizedBox(width: 10),
            Expanded(child: PhoneButton(onTap: _guide, child: const Text('TV Guide  ►'))),
          ]),
          const SizedBox(height: 10),
          if (hasSel)
            LivePreview(
              key: _preview,
              channels: _items,
              index: _selected,
              compact: true,
              onIndexChanged: (i) {
                if (i < _items.length) setState(() => _selected = i);
              },
            )
          else
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                decoration: BoxDecoration(color: Colors.black, border: Border.all(color: AppColors.accentLight, width: 2), borderRadius: BorderRadius.circular(6)),
              ),
            ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: PhoneButton(
                onTap: _toggleSort,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.sort, size: 22),
                  const SizedBox(width: 8),
                  Text(_byName ? 'By name' : 'By number'),
                ]),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: PhoneButton(
                onTap: () => _toggleFav(),
                child: Icon(hasSel && _favs.contains(_items[_selected].id) ? Icons.star : Icons.star_border, size: 26),
              ),
            ),
          ]),
          const SizedBox(height: 10),
          InlineSearch(
            hint: 'Search',
            initial: _search,
            onSearch: (v) {
              if (v == _search) return;
              _search = v;
              _openFolder(_folder ?? _all);
            },
          ),
          const SizedBox(height: 8),
          Expanded(child: list),
        ]),
      ),
    );
  }

  Widget _channelList() {
    if (_itemsError.isNotEmpty) return ErrorView(message: _itemsError, onRetry: () => _openFolder(_folder!));
    if (_items.isEmpty) {
      if (_loadingItems) return const Center(child: CircularProgressIndicator());
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _folder == _fav
                ? 'No favorites yet.\nPick a channel and press the yellow FAVORITE button.'
                : (_search.isNotEmpty ? 'No channels match "$_search".' : 'No channels in this folder.'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.muted, height: 1.5, fontSize: 16),
          ),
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
          itemExtent: 43,
          itemBuilder: (_, i) {
            if (i >= _items.length) {
              return const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)));
            }
            final c = _items[i];
            final fav = _favs.contains(c.id);
            return GlossyRow(
              number: c.number > 0 ? '${c.number}' : '',
              leading: c.logo.isEmpty ? null : PosterThumb(url: c.logo, fallback: '', width: 30, height: 30),
              title: c.name,
              selected: i == _selected,
              autofocus: i == (_cur < 0 ? 0 : _cur),
              // ⟲ = the provider keeps recordings: you can rewind / catch up.
              trailing: (fav || c.archiveDays > 0)
                  ? Row(mainAxisSize: MainAxisSize.min, children: [
                      if (c.archiveDays > 0) const Icon(Icons.history, color: Color(0xFF7FD4FF), size: 20),
                      if (c.archiveDays > 0 && fav) const SizedBox(width: 6),
                      if (fav) const Icon(Icons.star, color: Color(0xFFFFC53D), size: 20),
                    ])
                  : null,
              onFocused: () => setState(() => _hl = i), // just highlight: OK plays it
              onTap: () => _tap(i),
            );
          },
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
        child: Text(
          '${_items.length} CHANNELS${more ? ' · LOADING MORE…' : ''}',
          style: const TextStyle(color: AppColors.muted, fontSize: 13, letterSpacing: 1, fontWeight: FontWeight.w600),
        ),
      ),
    ]);
  }
}

/// The preview box on the right: plays the selected channel small, with
/// the guide underneath. Full screen keeps the same connection.
class LivePreview extends StatefulWidget {
  final List<Channel> channels;
  final int index;
  final ValueChanged<int>? onIndexChanged;
  final bool compact; // phone: just the video and a small guide box
  const LivePreview({super.key, required this.channels, required this.index, this.onIndexChanged, this.compact = false, this.onGuide, this.onCatchup});
  final VoidCallback? onGuide;
  final VoidCallback? onCatchup;

  @override
  State<LivePreview> createState() => LivePreviewState();
}

class LivePreviewState extends State<LivePreview> {
  // Android: Android's own player; computers: the mpv player. If Android's
  // player can't play a channel on this device, switch to the other one.
  bool _exo = useAndroidPlayer;
  Player? _mk;
  VideoController? _video;
  late PlayerEngine _eng = _makeEngine();
  bool _fellBack = false;
  int _viewGen = 0; // new picture surface after coming back from full screen

  PlayerEngine _makeEngine() {
    if (_exo) return ExoEngine();
    final mk = Player();
    _mk = mk;
    _video = VideoController(mk, configuration: videoConfig(live: true));
    Players.tuneForLive(mk);
    return MkEngine(mk);
  }

  void _wire() {
    _subs.add(_eng.errorStream.listen((e) {
      if (!mounted || e.isEmpty) return;
      if (_exo && !_fellBack) {
        _fallBack();
        return;
      }
      setState(() => _error = "This channel isn't playing right now.");
    }));
    _subs.add(_eng.playingStream.listen((p) {
      if (mounted && p && _loading) setState(() => _loading = false);
    }));
    _subs.add(_eng.positionStream.listen((d) {
      if (mounted && _loading && d > Duration.zero) setState(() => _loading = false);
    }));
  }

  Future<void> _fallBack() async {
    if (_fellBack) return;
    _fellBack = true;
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    final old = _eng;
    Players.removeEngine(old);
    _exo = false;
    _eng = _makeEngine();
    Players.addEngine(_eng);
    _wire();
    if (mounted) setState(() {});
    try {
      await old.dispose();
    } catch (_) {}
    if (mounted) _open();
  }
  List<EpgItem> _epg = const [];
  String _error = '';
  bool _loading = true;
  int _seq = 0;
  String _openedId = '';
  Timer? _debounce;
  final List<StreamSubscription<dynamic>> _subs = [];

  Channel get _ch => widget.channels[widget.index];

  @override
  void initState() {
    super.initState();
    Players.addEngine(_eng);
    _wire();
    _open();
  }

  @override
  void didUpdateWidget(LivePreview old) {
    super.didUpdateWidget(old);
    if (widget.index >= 0 && widget.index < widget.channels.length && _ch.id != _openedId) {
      // Moving quickly through the list (remote) only tunes the one you stop on.
      _debounce?.cancel();
      _openedId = _ch.id;
      _seq++; // ignore anything still arriving for the old channel
      // (build() runs right after this, so plain assignments are enough)
      _loading = true;
      _error = '';
      _epg = const [];
      _debounce = Timer(const Duration(milliseconds: 450), _open);
    }
  }

  Future<void> _open() async {
    if (widget.index < 0 || widget.index >= widget.channels.length) return;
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
      try {
        await _eng.open(url, Portal.instance.streamHeaders);
      } catch (e) {
        if (_exo && !_fellBack && e is! PortalException) {
          _fallBack();
          return;
        }
        rethrow;
      }
      Storage.setLastChannel(ch.id);
      Storage.setLastChannelName('${ch.number > 0 ? '${ch.number} · ' : ''}${ch.name}');
      final e = await Portal.instance.shortEpg(ch);
      if (mounted && seq == _seq) setState(() => _epg = e);
    } catch (e) {
      if (mounted && seq == _seq) {
        setState(() {
          _loading = false;
          _error = e is PortalException ? e.message : "Couldn't start this channel.";
        });
      }
    }
  }

  /// Catch up: stop the live picture while a recording plays, then restart it.
  Future<void> stopPlayback() async {
    _seq++;
    try {
      await _eng.stop();
    } catch (_) {}
  }

  void reopen() {
    if (mounted) _open();
  }

  Future<void> goFullScreen() async {
    final channels = List.of(widget.channels);
    final idx = await Navigator.of(context).push<int>(playerRoute<int>((_) => PlayerScreen.live(channels: channels, index: widget.index, engine: _eng, controller: _video),
    ));
    if (mounted) setState(() => _viewGen++);
    if (!mounted || idx == null || idx < 0 || idx >= channels.length) return;
    if (channels[idx].id != _openedId) {
      _openedId = channels[idx].id;
      _seq++;
      setState(() {
        _loading = false;
        _error = '';
        _epg = const [];
      });
      final ch = channels[idx];
      Portal.instance.shortEpg(ch).then((e) {
        if (mounted && ch.id == _openedId) setState(() => _epg = e);
      });
      widget.onIndexChanged?.call(idx);
    }
  }

  @override
  void dispose() {
    _seq++;
    _debounce?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    Players.removeEngine(_eng);
    _eng.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ch = _ch;
    final videoBox = Container(
        decoration: BoxDecoration(border: Border.all(color: AppColors.accentLight, width: 2), borderRadius: BorderRadius.circular(6)),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(fit: StackFit.expand, children: [
              Container(color: Colors.black),
              if (_eng is ExoEngine)
                (_eng as ExoEngine).view(key: ValueKey(_viewGen))
              else
              LayoutBuilder(
                builder: (_, box) => Video(
                  controller: _video!,
                  width: box.maxWidth,
                  height: box.maxHeight,
                  fit: BoxFit.contain,
                  fill: Colors.black,
                  controls: NoVideoControls,
                ),
              ),
              if (_loading && _error.isEmpty) const Center(child: CircularProgressIndicator()),
              if (_error.isNotEmpty)
                Center(child: Padding(padding: const EdgeInsets.all(16), child: Text(_error, textAlign: TextAlign.center))),
              Positioned(
                left: 10,
                top: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: AppColors.live, borderRadius: BorderRadius.circular(4)),
                  child: const Text('LIVE', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white, letterSpacing: 1)),
                ),
              ),
              Positioned.fill(
                child: Material(color: Colors.transparent, child: InkWell(canRequestFocus: false, onTap: goFullScreen)),
              ),
            ]),
          ),
        ),
      );

    if (widget.compact) {
      // Phone: video, then a small guide box (time – programme).
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        videoBox,
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          decoration: BoxDecoration(
            color: const Color(0xFF0C3A70),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0x998FB6EE), width: 1.5),
          ),
          child: _epg.isEmpty
              ? Text('${ch.number > 0 ? '${ch.number} · ' : ''}${ch.name}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (var i = 0; i < _epg.length && i < 3; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text.rich(
                        TextSpan(children: [
                          TextSpan(text: '${hhmm(_epg[i].start)} - ', style: const TextStyle(color: AppColors.muted)),
                          TextSpan(text: _epg[i].title, style: TextStyle(color: i == 0 ? Colors.white : const Color(0xFFC9D8EE), fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400)),
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16),
                      ),
                    ),
                ]),
        ),
      ]);
    }

    return ListView(padding: const EdgeInsets.only(top: 4, bottom: 12, right: 4), children: [
      videoBox,
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: Text('${ch.number > 0 ? '${ch.number}  ' : ''}${ch.name.toUpperCase()}',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: 0.5)),
        ),
        OutlinedButton.icon(
          onPressed: _open,
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('RELOAD'),
        ),
        if (widget.onCatchup != null && ch.archiveDays > 0) ...[
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: widget.onCatchup,
            icon: const Icon(Icons.history, size: 18),
            label: const Text('CATCH UP'),
          ),
        ],
        if (widget.onGuide != null) ...[
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: widget.onGuide,
            icon: const Icon(Icons.list_alt, size: 18),
            label: const Text('GUIDE'),
          ),
        ],
        const SizedBox(width: 8),
        FilledButton.icon(
          onPressed: goFullScreen,
          icon: const Icon(Icons.fullscreen, size: 20),
          label: const Text('FULL SCREEN'),
        ),
      ]),
      const SizedBox(height: 10),
      if (_epg.isEmpty)
        const Text('No guide information.', style: TextStyle(color: AppColors.muted))
      else
        for (var i = 0; i < _epg.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              SizedBox(
                width: 72,
                child: Text(hhmm(_epg[i].start), style: TextStyle(fontSize: 18, fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400, color: i == 0 ? Colors.white : const Color(0xFFC9D8EE))),
              ),
              Expanded(
                child: Text(_epg[i].title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 18, fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400, color: i == 0 ? Colors.white : const Color(0xFFC9D8EE))),
              ),
            ]),
          ),
    ]);
  }
}
