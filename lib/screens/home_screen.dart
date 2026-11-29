import 'package:flutter/material.dart';

import '../config.dart';
import '../updater.dart';
import 'downloads_tab.dart';
import 'live_tab.dart';
import 'settings_tab.dart';
import 'vod_tab.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;

  static const _dest = [
    (Icons.live_tv_outlined, Icons.live_tv, 'Live TV'),
    (Icons.movie_outlined, Icons.movie, 'Movies'),
    (Icons.tv_outlined, Icons.tv, 'TV Shows'),
    (Icons.download_outlined, Icons.download, 'Downloads'),
    (Icons.settings_outlined, Icons.settings, 'Settings'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => Updater.checkAndPrompt(context));
  }

  Widget _page() {
    switch (_index) {
      case 0:
        return const LiveTab();
      case 1:
        return const VodTab(key: ValueKey('movies'), series: false);
      case 2:
        return const VodTab(key: ValueKey('series'), series: true);
      case 3:
        return const DownloadsTab();
      default:
        return const SettingsTab();
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    if (wide) {
      return Scaffold(
        body: SafeArea(
          child: Row(children: [
            NavigationRail(
              backgroundColor: AppColors.bg,
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              labelType: NavigationRailLabelType.all,
              leading: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: AppColors.accent, borderRadius: BorderRadius.circular(12)),
                  child: const Icon(Icons.live_tv, color: Colors.white),
                ),
              ),
              destinations: [
                for (final d in _dest)
                  NavigationRailDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3)),
              ],
            ),
            const VerticalDivider(width: 1, color: AppColors.surface2),
            Expanded(child: _page()),
          ]),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(bottom: false, child: _page()),
      bottomNavigationBar: NavigationBar(
        backgroundColor: const Color(0xFF12161C),
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          for (final d in _dest) NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
        ],
      ),
    );
  }
}

/// Shared "something went wrong" view with a retry button.
class ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const ErrorView({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.wifi_off, size: 40, color: AppColors.muted),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.muted, height: 1.4)),
          const SizedBox(height: 16),
          FilledButton(autofocus: true, onPressed: onRetry, child: const Text('Try again')),
        ]),
      ),
    );
  }
}

/// Horizontal category chips.
class CategoryChips extends StatelessWidget {
  final List<(String, String)> items; // (id, label)
  final String selected;
  final ValueChanged<String> onSelected;
  const CategoryChips({super.key, required this.items, required this.selected, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final it = items[i];
          return ChoiceChip(
            label: Text(it.$2),
            selected: it.$1 == selected,
            onSelected: (_) => onSelected(it.$1),
            showCheckmark: false,
            selectedColor: AppColors.accent,
            backgroundColor: AppColors.surface,
            side: const BorderSide(color: AppColors.border),
          );
        },
      ),
    );
  }
}
