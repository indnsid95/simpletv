import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../downloads.dart';
import '../models.dart';
import '../players.dart';
import '../portal.dart';
import '../kodi.dart';
import '../storage.dart';
import '../theme.dart';
import '../updater.dart';
import '../weather.dart';
import 'downloads_tab.dart';
import 'live_screen.dart';
import 'settings_tab.dart';
import 'setup_screen.dart';
import 'website_screen.dart';
import 'vod_screen.dart';

enum Section { live, movies, shows, favorites, downloads, kodi, browser, site, settings }

class _Tile {
  final Section section;
  final String label;
  final IconData icon;
  final List<Color> colors;
  final String url; // for your websites
  const _Tile(this.section, this.label, this.icon, this.colors, {this.url = ''});
}

const _baseTiles = [
  _Tile(Section.live, 'LIVE TV', Icons.live_tv, [Color(0xFF5FA8FF), Color(0xFF2463C9), Color(0xFF0F2E6B)]),
  _Tile(Section.movies, 'MOVIES', Icons.movie, [Color(0xFFF7B733), Color(0xFFE2621B), Color(0xFF8A1E0E)]),
  _Tile(Section.shows, 'TV SHOWS', Icons.tv, [Color(0xFF7FE0B0), Color(0xFF1E9C73), Color(0xFF0B4A3A)]),
  _Tile(Section.favorites, '★ FAVORITES', Icons.star, [Color(0xFFFFE07A), Color(0xFFE0A21B), Color(0xFF6E4A0B)]),
  _Tile(Section.downloads, 'DOWNLOADS', Icons.download_for_offline, [Color(0xFFC59BFF), Color(0xFF7B4DDB), Color(0xFF34186E)]),
  _Tile(Section.settings, 'SETTINGS', Icons.settings, [Color(0xFFB8C4D6), Color(0xFF5E6F8C), Color(0xFF26324A)]),
];

// Optional tiles, switched on in Settings.
const _kodiTile = _Tile(Section.kodi, 'KODI', Icons.extension, [Color(0xFF6BD3F2), Color(0xFF17A2C9), Color(0xFF0B4B63)]);
const _browserTile = _Tile(Section.browser, 'WEB BROWSER', Icons.public, [Color(0xFFFFB0A0), Color(0xFFE0574A), Color(0xFF6E1E18)]);

/// The home tiles: the usual ones, plus Kodi / Web browser if switched on (before Settings).
List<_Tile> get _tiles => [
      for (final t in _baseTiles)
        if (t.section != Section.settings) t,
      // (Kodi, web browser and website tiles were taken out to keep things simple.)
      _baseTiles.last,
];

/// Opens a section, optionally straight into one folder.
Future<void> openSection(BuildContext context, Section s, {String? folderId}) async {
  final Widget page;
  switch (s) {
    case Section.kodi:
      final msg = await openKodi();
      if (msg != null && context.mounted) toast(context, msg);
      return;
    case Section.site:
      return; // opened from its tile (it carries the address)
    case Section.favorites:
      switch (folderId ?? 'live') {
        case 'movies':
          page = const VodScreen(series: false, folderId: '__fav');
          break;
        case 'shows':
          page = const VodScreen(series: true, folderId: '__fav');
          break;
        case 'episodes':
          page = const VodScreen(series: true, folderId: '__feps');
          break;
        default:
          page = const LiveScreen(folderId: 'fav');
      }
      break;
    case Section.browser:
      final msg = await openBrowser(installIfMissing: false);
      if (msg != null && context.mounted) {
        toast(context, msg == 'NO_BROWSER' ? 'No web browser yet. Go to Settings → Open web browser to install Chromium.' : msg);
      }
      return;
    case Section.live:
      page = LiveScreen(folderId: folderId);
      break;
    case Section.movies:
      page = VodScreen(series: false, folderId: folderId);
      break;
    case Section.shows:
      page = VodScreen(series: true, folderId: folderId);
      break;
    case Section.downloads:
      page = const DownloadsScreen();
      break;
    case Section.settings:
      page = const SettingsScreen();
      break;
  }
  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
}

/// Folder lists, loaded once and kept for the home screen.
class FolderCache {
  static final Map<Section, Future<List<Genre>>> _cache = {};

  /// Why the last load failed (shown on the home screen), per section.
  static final Map<Section, String> lastError = {};

  static String key(Section s) => s == Section.live ? 'live' : s == Section.movies ? 'movies' : s == Section.shows ? 'shows' : s.name;

  /// The folders you see: everything the provider has, minus the hidden ones.
  static Future<List<Genre>> get(Section s) async {
    final every = await all(s);
    final h = Storage.hidden(key(s));
    if (h.isEmpty) return every;
    return every.where((g) => !h.contains(g.id)).toList();
  }

  /// Every folder the provider has.
  static Future<List<Genre>> all(Section s) {
    return _cache.putIfAbsent(s, () async {
      try {
        switch (s) {
          case Section.live:
            final g = await Portal.instance.liveGenres();
            return [const Genre('fav', 'Favorites'), const Genre('*', 'All channels'), ...g];
          case Section.movies:
            return await Portal.instance.vodCategories(series: false);
          case Section.shows:
            return await Portal.instance.vodCategories(series: true);
          case Section.favorites:
            return const [Genre('live', '★ Live TV channels'), Genre('movies', '★ Movies'), Genre('shows', '★ TV Shows'), Genre('episodes', '★ Favorite episodes')];
          default:
            return const <Genre>[];
        }
      } catch (e) {
        _cache.remove(s); // try again next time
        lastError[s] = e is PortalException ? e.message : '$e';
        return const <Genre>[];
      }
    }).then((list) {
      if (list.isNotEmpty) lastError.remove(s);
      return list;
    });
  }

  static void clear() {
    _cache.clear();
    lastError.clear();
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tile = 0;
  // Tiles can be switched on / off in Settings: never point past the end.
  int get _ti => _tile.clamp(0, _tiles.length - 1);
  int _folder = 0;
  List<Genre> _folders = const [];
  bool _loadingFolders = false;
  int _autoRetries = 0;
  final FocusNode _focus = FocusNode();
  final ScrollController _folderScroll = ScrollController();
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    // Pressing Home / switching apps pauses the video; closing the app stops
    // every player so your provider's connection is freed.
    _life = AppLifecycleListener(
      onHide: () => Players.pauseAll(),
      onDetach: () => Players.stopAll(),
    );
    _loadFolders();
    WidgetsBinding.instance.addPostFrameCallback((_) => Updater.checkAndPrompt(context));
  }

  @override
  void dispose() {
    _life.dispose();
    _focus.dispose();
    _folderScroll.dispose();
    super.dispose();
  }

  Section get _section => _tiles[_ti].section;

  bool _asking = false;
  Future<void> _askExit() async {
    if (_asking) return;
    _asking = true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Exit SimpleTV?', style: TextStyle(color: Colors.white)),
        actions: [
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Exit')),
        ],
      ),
    );
    _asking = false;
    if (leave == true) {
      await Players.stopAll();
      await SystemNavigator.pop();
    }
  }

  Future<void> _loadFolders() async {
    final s = _section;
    setState(() {
      _folders = const [];
      _folder = 0;
      _loadingFolders = s == Section.live || s == Section.movies || s == Section.shows;
    });
    final f = await FolderCache.get(s);
    if (!mounted || s != _section) return;
    // Provider hiccup (often right after an update): try again by itself a
    // few times, waiting a bit longer each time.
    if (f.isEmpty && FolderCache.lastError[s] != null && _autoRetries < 3) {
      final wait = const [5, 15, 30][_autoRetries];
      _autoRetries++;
      Future.delayed(Duration(seconds: wait), () {
        if (mounted && s == _section && _folders.isEmpty && !_loadingFolders) _loadFolders();
      });
    } else if (f.isNotEmpty) {
      _autoRetries = 0;
    }
    setState(() {
      _folders = f;
      _loadingFolders = false;
      // Live TV starts on "All channels" unless there are favourites.
      if (s == Section.live && f.length > 1 && Storage.favorites.isEmpty) _folder = 1;
    });
    _scrollToFolder();
  }

  void _moveTile(int d) {
    setState(() => _tile = (_ti + d + _tiles.length) % _tiles.length);
    _loadFolders();
  }

  void _moveFolder(int d) {
    if (_folders.isEmpty) return;
    setState(() => _folder = (_folder + d).clamp(0, _folders.length - 1).toInt());
    _scrollToFolder();
  }

  void _scrollToFolder() {
    if (!_folderScroll.hasClients) return;
    const rowH = 43.0;
    final target = (_folder - 2) * rowH;
    _folderScroll.animateTo(target.clamp(0.0, _folderScroll.position.maxScrollExtent).toDouble(),
        duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
  }

  Future<void> _open({String? folderId}) async {
    final tile = _tiles[_ti];
    final needsFolders = tile.section == Section.live || tile.section == Section.movies || tile.section == Section.shows;
    if (needsFolders && folderId == null && _folders.isEmpty && !_loadingFolders) {
      // Nothing loaded: reconnect and try again instead of opening an empty page.
      FolderCache.clear();
      try {
        await Portal.instance.connect(force: true);
      } catch (_) {}
      await _loadFolders();
      return;
    }
    if (tile.section == Section.site) {
      await openWebsite(context, tile.label, tile.url);
      if (mounted) _focus.requestFocus();
      return;
    }
    String? id = folderId;
    if (id == null && _folders.isNotEmpty && _folder < _folders.length) id = _folders[_folder].id;
    await openSection(context, _section, folderId: id);
    if (mounted) {
      setState(() {});
      _focus.requestFocus();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft) {
      _moveTile(-1);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _moveTile(1);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      _moveFolder(-1);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _moveFolder(1);
    } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.space) {
      _open();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = !isPhonePortrait(context); // upright phones get the phone home screen
    // Back on the home screen does nothing: SimpleTV never closes on Back.
    // (Use the remote's Home button to leave.)
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppColors.bgDeep,
        body: ClassicBackground(
          child: SafeArea(child: wide ? _wide(size) : _phone()),
        ),
      ),
    );
  }

  // ----------------------------------------------------------- big screens

  Widget _wide(Size size) {
    final t = _tiles[_ti];
    final prev = _tiles[(_ti - 1 + _tiles.length) % _tiles.length];
    final next = _tiles[(_ti + 1) % _tiles.length];
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: ExcludeFocus(
        child: Stack(children: [
          // Top: logo and date
          Positioned(
            left: 36,
            top: 24,
            child: Row(children: const [
              AppLogo(size: 44),
              SizedBox(width: 12),
              Text(kAppName, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: 0.5)),
            ]),
          ),
          Positioned(right: 0, top: 26, child: _DateBar()),
          // Right: the weather (now, the next hours, the next days)
          const Positioned(right: 40, top: 92, width: 250, child: WeatherBox()),
          // Left: when the subscription ends
          const Positioned(left: 40, top: 92, width: 250, child: _ExpiryBox()),
          // Folder pop-up above the middle tile
          Positioned(
            left: 0,
            right: 0,
            top: 84,
            bottom: 280,
            child: Center(child: SizedBox(width: 420, child: _folderPanel(t))),
          ),
          // Tiles
          Positioned(
            left: 0,
            right: 0,
            bottom: 34,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
              _ArrowButton(left: true, onTap: () => _moveTile(-1)),
              const SizedBox(width: 18),
              _TileCard(tile: prev, big: false, onTap: () => _moveTile(-1)),
              const SizedBox(width: 22),
              _TileCard(tile: t, big: true, onTap: () => _open()),
              const SizedBox(width: 22),
              _TileCard(tile: next, big: false, onTap: () => _moveTile(1)),
              const SizedBox(width: 18),
              _ArrowButton(left: false, onTap: () => _moveTile(1)),
            ]),
          ),
          const Positioned(
            left: 36,
            bottom: 8,
            child: Text('OK = open    ◄ ► = switch    ▲ ▼ = folder', style: TextStyle(color: AppColors.muted, fontSize: 13)),
          ),
        ]),
      ),
    );
  }

  Widget _folderPanel(_Tile t) {
    Widget inner;
    if (_loadingFolders) {
      inner = const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator()));
    } else if (_folders.isEmpty) {
      final msg = switch (t.section) {
        Section.downloads => 'Your saved movies and episodes.\nPress OK to open.',
        Section.settings => 'Device ID, provider link, updates.\nPress OK to open.',
        Section.kodi => 'Opens Kodi.\nPress OK to open. Quit Kodi to come back.',
        Section.site => 'Opens ${t.url}\nPress OK to open.',
        Section.browser => 'Opens the web browser.\nPress OK to open.',
        _ => FolderCache.lastError[t.section] != null
            ? "Couldn't reach your provider:\n${FolderCache.lastError[t.section]}\n\nPress OK to try again."
            : 'No folders found.\nPress OK to try again.',
      };
      inner = Padding(
        padding: const EdgeInsets.all(24),
        child: Text(msg, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.muted, fontSize: 17, height: 1.5)),
      );
    } else {
      inner = Column(mainAxisSize: MainAxisSize.min, children: [
        _Chevron(up: true, onTap: () => _moveFolder(-1)),
        Flexible(
          child: ListView.builder(
            controller: _folderScroll,
            shrinkWrap: true,
            itemCount: _folders.length,
            itemExtent: 43,
            itemBuilder: (_, i) => GlossyRow(
              title: _folders[i].title.toUpperCase(),
              selected: i == _folder,
              // One click opens it.
              onTap: () {
                setState(() => _folder = i);
                _open(folderId: _folders[i].id);
              },
            ),
          ),
        ),
        _Chevron(up: false, onTap: () => _moveFolder(1)),
      ]);
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: const Color(0x4778A0D7),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x59AAC8F0)),
      ),
      child: inner,
    );
  }

  // ---------------------------------------------------------------- phones

  Widget _phone() {
    final t = _tiles[_ti];
    // Provider, device ID and version live in Settings; the folders get the room.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const AppLogo(size: 34),
          const SizedBox(width: 10),
          const Text(kAppName, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const Spacer(),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: const [
            ClockText(withDate: true, style: TextStyle(color: AppColors.muted, fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.5)),
            ClockText(style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          ]),
        ]),
        const SizedBox(height: 12),
        // Folders for the tile below: as tall as the screen allows.
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              color: const Color(0x4778A0D7),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0x59AAC8F0)),
            ),
            child: _phoneFolders(t),
          ),
        ),
        const SizedBox(height: 12),
        // The tile: swipe or tap the arrows to switch, tap it to open.
        GestureDetector(
          onHorizontalDragEnd: (d) {
            final v = d.primaryVelocity ?? 0;
            if (v < -200) _moveTile(1);
            if (v > 200) _moveTile(-1);
          },
          child: Container(
            height: 92,
            decoration: BoxDecoration(
              color: const Color(0x4D78A0D7),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0x66AAC8F0)),
            ),
            child: Row(children: [
              IconButton(
                tooltip: 'Previous',
                iconSize: 44,
                onPressed: () => _moveTile(-1),
                icon: const Icon(Icons.chevron_left, color: Color(0xDDFFFFFF)),
              ),
              Expanded(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => _open(),
                    borderRadius: BorderRadius.circular(12),
                    child: Ink(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: t.colors),
                      ),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Icon(t.icon, size: 40, color: Colors.white),
                        const SizedBox(width: 12),
                        Flexible(
                          child: Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: 0.5)),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Next',
                iconSize: 44,
                onPressed: () => _moveTile(1),
                icon: const Icon(Icons.chevron_right, color: Color(0xDDFFFFFF)),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _phoneFolders(_Tile t) {
    if (_loadingFolders) return const Center(child: CircularProgressIndicator());
    if (_folders.isEmpty) {
      final msg = switch (t.section) {
        Section.downloads => 'Your saved movies and episodes.\nTap the picture to open.',
        Section.settings => 'Device ID, provider link, updates.\nTap the picture to open.',
        Section.kodi => 'Opens Kodi.\nTap the picture. Quit Kodi to come back.',
        Section.site => 'Opens ${t.url}\nTap the picture to open.',
        Section.browser => 'Opens the web browser.\nTap the picture to open.',
        _ => FolderCache.lastError[t.section] != null
            ? "Couldn't reach your provider:\n${FolderCache.lastError[t.section]}\n\nTap the picture to try again."
            : 'No folders found.\nTap the picture to try again.',
      };
      return Center(child: Text(msg, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.muted, fontSize: 16, height: 1.5)));
    }
    return ListView.builder(
      itemCount: _folders.length,
      itemExtent: 43,
      itemBuilder: (_, i) => GlossyRow(
        title: _folders[i].title.toUpperCase(),
        selected: i == _folder,
        // One tap opens the folder straight away on a phone.
        onTap: () {
          setState(() => _folder = i);
          _open(folderId: _folders[i].id);
        },
      ),
    );
  }
}

class _TileCard extends StatelessWidget {
  final _Tile tile;
  final bool big;
  final VoidCallback onTap;
  const _TileCard({required this.tile, required this.big, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final w = big ? 300.0 : 270.0;
    final h = big ? 150.0 : 124.0;
    final card = Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: tile.colors),
        border: big ? Border.all(color: Colors.white, width: 3) : null,
      ),
      child: Icon(tile.icon, size: big ? 78 : 64, color: Colors.white),
    );
    final label = Text(tile.label,
        style: TextStyle(fontSize: big ? 32 : 26, fontWeight: big ? FontWeight.w700 : FontWeight.w500, color: big ? Colors.white : const Color(0xFFC9D8EE), letterSpacing: 0.5));
    return GestureDetector(
      onTap: onTap,
      child: big
          ? Container(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
              decoration: BoxDecoration(
                color: const Color(0x4D78A0D7),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0x66AAC8F0)),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [card, const SizedBox(height: 8), label]),
            )
          : Opacity(opacity: 0.85, child: Column(mainAxisSize: MainAxisSize.min, children: [card, const SizedBox(height: 10), label])),
    );
  }
}

class _PhoneTile extends StatelessWidget {
  final _Tile tile;
  final bool autofocus;
  final VoidCallback onTap;
  const _PhoneTile({required this.tile, required this.onTap, this.autofocus = false});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        autofocus: autofocus,
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        focusColor: Colors.white24,
        child: Ink(
          height: 86,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: tile.colors),
            border: Border.all(color: const Color(0x66FFFFFF)),
          ),
          child: Row(children: [
            const SizedBox(width: 20),
            Icon(tile.icon, size: 44, color: Colors.white),
            const SizedBox(width: 18),
            Expanded(child: Text(tile.label, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: 0.5))),
            const Icon(Icons.chevron_right, color: Colors.white, size: 32),
            const SizedBox(width: 12),
          ]),
        ),
      ),
    );
  }
}

class _ArrowButton extends StatelessWidget {
  final bool left;
  final VoidCallback onTap;
  const _ArrowButton({required this.left, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 70),
      child: IconButton(
        iconSize: 52,
        tooltip: left ? 'Previous' : 'Next',
        onPressed: onTap,
        icon: Icon(left ? Icons.chevron_left : Icons.chevron_right, color: Colors.white),
      ),
    );
  }
}

class _Chevron extends StatelessWidget {
  final bool up;
  final VoidCallback onTap;
  const _Chevron({required this.up, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 26,
        child: Center(child: Icon(up ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down, color: Colors.white, size: 28)),
      ),
    );
  }
}

class _DateBar extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      padding: const EdgeInsets.fromLTRB(28, 0, 40, 0),
      decoration: const BoxDecoration(
        gradient: LinearGradient(colors: [Color(0xFF0A2348), Color(0xFF0F2F5E)]),
        border: Border.symmetric(horizontal: BorderSide(color: AppColors.border)),
      ),
      alignment: Alignment.center,
      child: const ClockText(withDate: true),
    );
  }
}

/// "Last watched" and downloads summary.
class _InfoBox extends StatelessWidget {
  final VoidCallback onOpenDownloads;
  const _InfoBox({required this.onOpenDownloads});

  @override
  Widget build(BuildContext context) {
    final last = Storage.lastChannelName;
    return AnimatedBuilder(
      animation: Downloads.instance,
      builder: (_, __) {
        final tasks = Downloads.instance.tasks;
        final ready = tasks.where((t) => t.status == DlStatus.done).length;
        final active = tasks.where((t) => t.status == DlStatus.downloading || t.status == DlStatus.queued).length;
        return ClassicPanel(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('LAST WATCHED', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.5, color: AppColors.accentLight)),
            const SizedBox(height: 4),
            Text(last.isEmpty ? 'Nothing yet' : last, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            const Text('DOWNLOADS', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.5, color: AppColors.accentLight)),
            const SizedBox(height: 4),
            Text(
              ready == 0 && active == 0 ? 'None yet' : '$ready ready${active > 0 ? ' · $active in progress' : ''}',
              style: const TextStyle(fontSize: 16, color: Color(0xFFC9D8EE)),
            ),
          ]),
        );
      },
    );
  }
}

/// "Something went wrong" with a retry button.
class ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const ErrorView({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ClassicPanel(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.wifi_off, size: 36, color: AppColors.muted),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFC9D8EE), height: 1.4)),
            ),
            const SizedBox(height: 16),
            FilledButton(autofocus: true, onPressed: onRetry, child: const Text('TRY AGAIN')),
          ]),
        ),
      ),
    );
  }
}


/// Subscription end date and days left (left side of the home screen).
class _ExpiryBox extends StatefulWidget {
  const _ExpiryBox();
  @override
  State<_ExpiryBox> createState() => _ExpiryBoxState();
}

class _ExpiryBoxState extends State<_ExpiryBox> {
  static Future<DateTime?>? _cache;
  static DateTime _at = DateTime(2000);

  @override
  void initState() {
    super.initState();
    if (!Storage.isSetUp) return;
    if (_cache == null || DateTime.now().difference(_at).inHours >= 6) {
      _at = DateTime.now();
      _cache = Portal.instance.expiry().catchError((_) => null);
    }
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DateTime?>(
      future: _cache,
      builder: (context, snap) {
        final d = snap.data;
        // Only shown for a live subscription with a known end date: nothing
        // for a new setup with no service, an unknown date, or an expired one.
        if (!Storage.isSetUp || snap.connectionState != ConnectionState.done || d == null || d.isBefore(DateTime.now())) {
          return const SizedBox.shrink();
        }
        String big, small;
        Color color = Colors.white;
        if (snap.connectionState != ConnectionState.done) {
          big = '…';
          small = 'Checking your subscription';
        } else if (d == null) {
          big = '—';
          small = "Your provider doesn't share the end date";
        } else {
          final left = d.difference(DateTime.now());
          final days = left.inHours <= 0 ? 0 : (left.inHours / 24).ceil();
          const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
          const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
          final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
          final when = '${names[d.weekday - 1]} ${d.day} ${months[d.month - 1]} ${d.year}, $h:${_two(d.minute)} ${d.hour < 12 ? 'AM' : 'PM'}';
          if (left.isNegative) {
            big = 'Expired';
            small = 'Ended $when';
            color = const Color(0xFFFF7A7A);
          } else {
            big = days == 1 ? '1 day left' : '$days days left';
            small = 'Ends $when';
            if (days <= 7) color = const Color(0xFFFFB347);
          }
        }
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          decoration: BoxDecoration(
            color: const Color(0x66061C40),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            const Text('SUBSCRIPTION', style: TextStyle(color: AppColors.muted, fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
            const SizedBox(height: 6),
            Text(big, style: TextStyle(color: color, fontSize: 26, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(small, style: const TextStyle(color: AppColors.muted, fontSize: 13)),
          ]),
        );
      },
    );
  }
}
