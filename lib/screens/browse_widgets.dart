import 'package:flutter/material.dart';

import '../config.dart';

/// Screens at least this wide get the 3-column "folders" layout.
bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= 1000;

/// The left column: a vertical list of folders (categories).
class FolderPane extends StatelessWidget {
  final String title;
  final List<(String, String)> folders; // (id, name)
  final String? selected;
  final ValueChanged<String> onSelect;
  final Widget? header;

  const FolderPane({super.key, required this.title, required this.folders, required this.selected, required this.onSelect, this.header});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 16, 10),
        child: Text(title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
      ),
      if (header != null) header!,
      Expanded(
        child: folders.isEmpty
            ? const Center(child: Text('No folders', style: TextStyle(color: AppColors.muted)))
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                itemCount: folders.length,
                itemBuilder: (_, i) {
                  final f = folders[i];
                  final on = f.$1 == selected;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1),
                    child: ListTile(
                      autofocus: on,
                      selected: on,
                      selectedTileColor: AppColors.surface2,
                      selectedColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      leading: Icon(on ? Icons.folder_open : Icons.folder_outlined, size: 20, color: on ? AppColors.accent : AppColors.muted),
                      title: Text(f.$2, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: on ? FontWeight.w700 : FontWeight.w500, fontSize: 15)),
                      dense: true,
                      onTap: () => onSelect(f.$1),
                    ),
                  );
                },
              ),
      ),
    ]);
  }
}

/// Search box used at the top of the middle column.
class PaneSearch extends StatelessWidget {
  final String hint;
  final ValueChanged<String> onChanged;
  const PaneSearch({super.key, required this.hint, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
      child: TextField(
        onChanged: onChanged,
        decoration: InputDecoration(
          hintText: hint,
          prefixIcon: const Icon(Icons.search),
          fillColor: AppColors.surface,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );
  }
}

/// A phone-style page header with a back button.
class BackHeader extends StatelessWidget {
  final String title;
  final VoidCallback onBack;
  final Widget? trailing;
  const BackHeader({super.key, required this.title, required this.onBack, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 12, 4),
      child: Row(children: [
        ExcludeFocus(child: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: onBack)),
        Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

/// Small rounded image with a text fallback (channel logos, posters).
class PosterThumb extends StatelessWidget {
  final String url;
  final String fallback;
  final double width;
  final double height;
  final BoxFit fit;
  const PosterThumb({super.key, required this.url, required this.fallback, this.width = 48, this.height = 48, this.fit = BoxFit.contain});

  @override
  Widget build(BuildContext context) {
    final fb = Center(
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Text(fallback, textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFFC9D1DC), fontSize: 12)),
      ),
    );
    return Container(
      width: width,
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(8)),
      child: url.isEmpty ? fb : Image.network(url, fit: fit, errorBuilder: (_, __, ___) => fb),
    );
  }
}

String initials(String name) {
  final t = name.trim();
  if (t.isEmpty) return '?';
  return t.characters.take(2).toString().toUpperCase();
}
