import 'dart:async';

import 'package:flutter/material.dart';

import 'remote_keys.dart';
import 'storage.dart';
import 'package:flutter/services.dart';

import 'config.dart';

/// Building blocks for the classic blue "set-top box" look.

/// True on a phone (or tablet) held upright: those get the phone layout.
/// Everything else gets the TV layout.
bool isPhonePortrait(BuildContext c) {
  final s = MediaQuery.sizeOf(c);
  return s.height > s.width;
}

// ------------------------------------------------------------- background

class ClassicBackground extends StatelessWidget {
  final Widget child;
  const ClassicBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.3),
          radius: 1.2,
          colors: [AppColors.bgGlow, AppColors.bg, AppColors.bgDeep],
          stops: [0, 0.45, 1],
        ),
      ),
      child: child,
    );
  }
}

const _rowGradient = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color(0xFF3368B8), Color(0xFF1C478C)],
);
// The current item (playing channel, open folder) when the cursor is elsewhere.
const _curGradient = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color(0xFF4F8FE8), Color(0xFF2763C4)],
);

const _selGradient = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color(0xFFFFFFFF), Color(0xFFD7DEE8)],
);
const _keyGradient = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color(0xFFF3F5F8), Color(0xFFC9D1DC)],
);

// ------------------------------------------------------------------ clock

String two(int n) => n.toString().padLeft(2, '0');
String hhmm(DateTime? t) => t == null ? '' : '${two(t.hour)}:${two(t.minute)}';

const _days = ['MONDAY', 'TUESDAY', 'WEDNESDAY', 'THURSDAY', 'FRIDAY', 'SATURDAY', 'SUNDAY'];
const _months = ['JANUARY', 'FEBRUARY', 'MARCH', 'APRIL', 'MAY', 'JUNE', 'JULY', 'AUGUST', 'SEPTEMBER', 'OCTOBER', 'NOVEMBER', 'DECEMBER'];

class ClockText extends StatefulWidget {
  final bool withDate;
  final TextStyle? style;
  const ClockText({super.key, this.withDate = false, this.style});

  @override
  State<ClockText> createState() => _ClockTextState();
}

class _ClockTextState extends State<ClockText> {
  late Timer _t;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time = hhmm(_now);
    final text = widget.withDate ? '${_days[_now.weekday - 1]}, ${_months[_now.month - 1]} ${_now.day}   $time' : time;
    return Text(text, style: widget.style ?? const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Color(0xFFD6E2F5), letterSpacing: 1));
  }
}

class AppLogo extends StatelessWidget {
  final double size;
  const AppLogo({super.key, this.size = 36});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF4D8BE0), Color(0xFF1F59B0)]),
        borderRadius: BorderRadius.circular(size * 0.24),
        border: Border.all(color: AppColors.accentLight),
      ),
      child: Icon(Icons.live_tv, color: Colors.white, size: size * 0.55),
    );
  }
}

// -------------------------------------------------------------- color keys

/// One of the four coloured remote buttons shown along the bottom.
class ColorKey {
  final Color color;
  final String label;
  final VoidCallback? onTap;
  const ColorKey(this.color, this.label, this.onTap);
}

class ColorKeyBar extends StatelessWidget {
  final List<ColorKey> keys;
  const ColorKeyBar({super.key, required this.keys});

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return Padding(
      padding: EdgeInsets.fromLTRB(narrow ? 8 : 24, 6, narrow ? 8 : 24, narrow ? 8 : 14),
      child: Row(children: [
        for (var i = 0; i < keys.length; i++) ...[
          if (i > 0) SizedBox(width: narrow ? 6 : 12),
          Expanded(child: _KeyButton(k: keys[i], narrow: narrow)),
        ],
      ]),
    );
  }
}

class _KeyButton extends StatelessWidget {
  final ColorKey k;
  final bool narrow;
  const _KeyButton({required this.k, required this.narrow});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: k.onTap,
        borderRadius: BorderRadius.circular(6),
        child: Ink(
          height: narrow ? 40 : 42,
          decoration: BoxDecoration(gradient: _keyGradient, borderRadius: BorderRadius.circular(6)),
          padding: EdgeInsets.symmetric(horizontal: narrow ? 6 : 14),
          child: Row(mainAxisAlignment: narrow ? MainAxisAlignment.center : MainAxisAlignment.start, children: [
            Container(width: 14, height: 14, decoration: BoxDecoration(color: k.color, shape: BoxShape.circle)),
            SizedBox(width: narrow ? 5 : 10),
            Flexible(
              child: Text(k.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.selectedText, fontWeight: FontWeight.w700, fontSize: narrow ? 12 : 16, letterSpacing: 0.5)),
            ),
          ]),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- scaffold

/// Every screen: blue background, a header with back / breadcrumb / clock,
/// the body, and the coloured-button bar. Esc / Back go back; the remote's
/// coloured buttons (or F1–F4 on a keyboard) press the matching key.
class ClassicScaffold extends StatelessWidget {
  final List<String> path; // e.g. ['LIVE TV', 'SPORTS']
  final Widget body;
  final List<ColorKey> keys;
  final bool showBack;
  final Widget? trailing;
  final VoidCallback? onBack;

  const ClassicScaffold({
    super.key,
    required this.path,
    required this.body,
    this.keys = const [],
    this.showBack = true,
    this.trailing,
    this.onBack,
  });

  void _back(BuildContext context) {
    if (onBack != null) {
      onBack!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  KeyEventResult _onKey(BuildContext context, KeyEvent e) {
    // Your own remote buttons (Settings → Remote buttons) come first.
    final own = RemoteKeys.handle(e, [for (var i = 0; i < 4; i++) i < keys.length ? keys[i].onTap : null]);
    if (own == KeyEventResult.handled) return own;
    final k = e.logicalKey;
    // Android acts on Back when the button is let go: swallow that too, or
    // Back goes back two screens.
    if (e is! KeyDownEvent && isBackKey(k)) return KeyEventResult.handled;
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.browserBack) {
      _back(context);
      return KeyEventResult.handled;
    }
    const map = {
      0: [LogicalKeyboardKey.colorF0Red, LogicalKeyboardKey.f1],
      1: [LogicalKeyboardKey.colorF1Green, LogicalKeyboardKey.f2],
      2: [LogicalKeyboardKey.colorF2Yellow, LogicalKeyboardKey.f3],
      3: [LogicalKeyboardKey.colorF3Blue, LogicalKeyboardKey.f4],
    };
    for (final entry in map.entries) {
      if (entry.key < keys.length && entry.value.contains(k)) {
        keys[entry.key].onTap?.call();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final canBack = showBack && (onBack != null || Navigator.of(context).canPop());
    return Focus(
      onKeyEvent: (_, e) => _onKey(context, e),
      child: Scaffold(
        backgroundColor: AppColors.bgDeep,
        body: ClassicBackground(
          child: SafeArea(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: EdgeInsets.fromLTRB(narrow ? 4 : 16, 8, narrow ? 12 : 28, 4),
                child: Row(children: [
                  if (canBack)
                    // Touch / mouse only: with a remote, the Back button does
                    // this, and the arrow kept catching the cursor instead.
                    ExcludeFocus(
                      child: IconButton(
                        tooltip: 'Back',
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: () => _back(context),
                      ),
                    )
                  else
                    const SizedBox(width: 8),
                  if (!narrow) ...[const AppLogo(size: 34), const SizedBox(width: 12)],
                  Expanded(
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(text: path.isEmpty ? '' : path.first),
                        if (path.length > 1)
                          TextSpan(text: '  /  ${path.skip(1).join('  /  ')}', style: const TextStyle(color: AppColors.muted, fontWeight: FontWeight.w500)),
                      ]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: narrow ? 18 : 22, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: Colors.white),
                    ),
                  ),
                  if (trailing != null) trailing!,
                  if (!narrow) ...[const SizedBox(width: 16), const ClockText()],
                ]),
              ),
              Expanded(child: body),
              if (keys.isNotEmpty) ColorKeyBar(keys: keys),
            ]),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------- rows

/// The shiny blue list row; white when selected or focused (remote).
class GlossyRow extends StatefulWidget {
  final String? number;
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool selected;
  final bool autofocus;
  final VoidCallback? onTap;
  final VoidCallback? onFocused;
  final double height;
  final FocusNode? focusNode;

  const GlossyRow({
    super.key,
    required this.title,
    this.number,
    this.leading,
    this.subtitle,
    this.trailing,
    this.selected = false,
    this.autofocus = false,
    this.onTap,
    this.onFocused,
    this.height = 40,
    this.focusNode,
  });

  @override
  State<GlossyRow> createState() => _GlossyRowState();
}

class _GlossyRowState extends State<GlossyRow> {
  bool _focused = false;
  // Remote: Right from the row reaches its small buttons (star, download…),
  // Left from the first of them comes back to the row.
  FocusNode? _ownNode;
  FocusNode get _rowNode => widget.focusNode ?? (_ownNode ??= FocusNode());
  final FocusNode _trail = FocusNode(skipTraversal: true, canRequestFocus: false);

  @override
  void initState() {
    super.initState();
    _rowNode.addListener(_focusMoved);
  }

  // The row only looks "picked" while the cursor is on the row itself, not
  // on one of its buttons (those light up on their own).
  void _focusMoved() {
    final on = _rowNode.hasPrimaryFocus;
    if (on != _focused && mounted) setState(() => _focused = on);
  }

  @override
  void dispose() {
    _rowNode.removeListener(_focusMoved);
    _ownNode?.dispose();
    _trail.dispose();
    super.dispose();
  }

  List<FocusNode> get _buttons =>
      _trail.traversalDescendants.where((d) => d.canRequestFocus && d.context != null).toList()
        ..sort((a, b) => a.rect.left.compareTo(b.rect.left));

  KeyEventResult _keys(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || widget.trailing == null) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowRight && _rowNode.hasPrimaryFocus) {
      final b = _buttons;
      if (b.isEmpty) return KeyEventResult.ignored;
      b.first.requestFocus();
      return KeyEventResult.handled;
    }
    if (_trail.hasFocus) {
      final b = _buttons;
      final i = b.indexWhere((n) => n.hasPrimaryFocus);
      if (k == LogicalKeyboardKey.arrowLeft) {
        if (i > 0) {
          b[i - 1].requestFocus();
        } else {
          _rowNode.requestFocus();
        }
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowRight) {
        if (i >= 0 && i < b.length - 1) b[i + 1].requestFocus();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
        // Up / down leave the buttons and move along the list.
        _rowNode.requestFocus();
        return KeyEventResult.ignored;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    // Cursor (focus) = white. Current item without the cursor = bright blue
    // with a gold edge, so the two never look the same.
    final on = _focused;
    final cur = widget.selected && !_focused;
    final fg = on ? AppColors.selectedText : Colors.white;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _keys,
        child: Material(
        color: Colors.transparent,
        child: InkWell(
          focusNode: _rowNode,
          autofocus: widget.autofocus,
          onTap: widget.onTap,
          focusColor: Colors.transparent,
          hoverColor: Colors.white10,
          borderRadius: BorderRadius.circular(4),
          onFocusChange: (f) {
            _focusMoved();
            if (f) widget.onFocused?.call();
          },
          child: Ink(
            height: widget.height,
            decoration: BoxDecoration(
              gradient: on ? _selGradient : (cur ? _curGradient : _rowGradient),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: on ? Colors.white : (cur ? AppColors.gold : const Color(0xFF4F80C8)), width: cur ? 2 : 1),
            ),
            child: Row(children: [
              if (widget.number != null)
                Container(
                  width: 58,
                  height: double.infinity,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: on ? const Color(0xFF1F59B0) : const Color(0x55041230),
                    borderRadius: const BorderRadius.horizontal(left: Radius.circular(3)),
                  ),
                  child: Text(widget.number!, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16)),
                ),
              if (widget.leading != null) Padding(padding: const EdgeInsets.only(left: 6), child: widget.leading!),
              SizedBox(width: cur ? 6 : 12),
              if (cur) const Padding(padding: EdgeInsets.only(right: 6), child: Icon(Icons.play_arrow, size: 18, color: AppColors.gold)),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: 17, fontWeight: on || cur ? FontWeight.w700 : FontWeight.w500, letterSpacing: 0.3)),
                  if (widget.subtitle != null && widget.subtitle!.isNotEmpty)
                    Text(widget.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: on ? const Color(0xFF3B5683) : AppColors.muted, fontSize: 13)),
                ]),
              ),
              if (widget.trailing != null)
                Padding(padding: const EdgeInsets.only(right: 8), child: Focus(focusNode: _trail, child: widget.trailing!)),
            ]),
          ),
        ),
      ),
      ),
    );
  }
}

/// Vertical tab on the left/right edge ("FOLDERS", "TV GUIDE").
class SideTab extends StatelessWidget {
  final String label;
  final bool left;
  final VoidCallback onTap;
  const SideTab({super.key, required this.label, required this.left, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Material(
        color: const Color(0x40789FD7),
        borderRadius: left ? const BorderRadius.horizontal(right: Radius.circular(8)) : const BorderRadius.horizontal(left: Radius.circular(8)),
        child: InkWell(
          // Touch / mouse only: on a remote, right from a list goes to the
          // buttons beside it (the coloured keys open Folders / Guide).
          canRequestFocus: false,
          onTap: onTap,
          borderRadius: left ? const BorderRadius.horizontal(right: Radius.circular(8)) : const BorderRadius.horizontal(left: Radius.circular(8)),
          child: SizedBox(
            width: 28,
            height: 280,
            child: Center(
              child: RotatedBox(
                quarterTurns: left ? 3 : 1,
                child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 4, color: Color(0xFFC9D8EE))),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A darker rounded box for details, settings and messages.
class ClassicPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const ClassicPanel({super.key, required this.child, this.padding = const EdgeInsets.all(18)});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: const Color(0x8C04122D),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x553E6DB0)),
      ),
      child: child,
    );
  }
}

// ----------------------------------------------------------------- dialogs

/// The folder pop-up (red button). Returns the chosen folder id.
/// [editLabel]: adds a last row that returns '__edit__' (hide / show folders).
Future<String?> showFolderPicker(BuildContext context, {required String title, required List<(String, String)> folders, String? selected, String? editLabel}) {
  if (editLabel != null) folders = [...folders, ('__edit__', editLabel)];
  return showDialog<String>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 460, maxHeight: MediaQuery.sizeOf(ctx).height * 0.8),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
          decoration: BoxDecoration(
            color: const Color(0xF0123F80),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0x99AAC8F0)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: 1)),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: folders.length,
                itemBuilder: (_, i) {
                  final f = folders[i];
                  final on = f.$1 == selected;
                  return GlossyRow(
                    title: f.$1 == '__edit__' ? '✎  ${f.$2}' : f.$2.toUpperCase(),
                    selected: on,
                    autofocus: on || (selected == null && i == 0),
                    onTap: () => Navigator.pop(ctx, f.$1),
                  );
                },
              ),
            ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CLOSE', style: TextStyle(color: Colors.white))),
          ]),
        ),
      ),
    ),
  );
}

/// The search box (blue button). Returns the text, '' to clear, null if cancelled.
Future<String?> showSearchBox(BuildContext context, {required String hint, String initial = ''}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF123F80),
      title: const Text('SEARCH', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 1)),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: c,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
          decoration: InputDecoration(hintText: hint, prefixIcon: const Icon(Icons.search)),
        ),
      ),
      actions: [
        if (initial.isNotEmpty) TextButton(onPressed: () => Navigator.pop(ctx, ''), child: const Text('CLEAR', style: TextStyle(color: Colors.white))),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CANCEL', style: TextStyle(color: Colors.white))),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('SEARCH')),
      ],
    ),
  );
}

/// Simple message in the classic style ("Added to favorites").
void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(color: AppColors.selectedText, fontWeight: FontWeight.w600)),
      backgroundColor: const Color(0xFFE6ECF4),
      behavior: SnackBarBehavior.floating,
    ));
}

/// The rounded outlined button used on the phone layout
/// ("◄ Folders", "TV Guide ►", sort, favourite).
class PhoneButton extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double height;
  const PhoneButton({super.key, required this.child, this.onTap, this.height = 46});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Ink(
          height: height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0x998FB6EE), width: 1.5),
            gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF15508F), Color(0xFF0C3A70)]),
          ),
          child: Center(
            child: DefaultTextStyle.merge(
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500, color: Colors.white),
              child: IconTheme.merge(data: const IconThemeData(color: Colors.white), child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// Search box that sits in the page (phone layout).
class InlineSearch extends StatefulWidget {
  final String initial;
  final String hint;
  final ValueChanged<String> onSearch;
  const InlineSearch({super.key, required this.onSearch, this.initial = '', this.hint = 'Search'});

  @override
  State<InlineSearch> createState() => _InlineSearchState();
}

class _InlineSearchState extends State<InlineSearch> {
  late final TextEditingController _c = TextEditingController(text: widget.initial);
  Timer? _t;

  @override
  void dispose() {
    _t?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      textInputAction: TextInputAction.search,
      onChanged: (v) {
        _t?.cancel();
        _t = Timer(const Duration(milliseconds: 600), () => widget.onSearch(v.trim()));
      },
      onSubmitted: (v) {
        _t?.cancel();
        widget.onSearch(v.trim());
      },
      style: const TextStyle(fontSize: 18),
      decoration: InputDecoration(
        hintText: widget.hint,
        prefixIcon: const Icon(Icons.search, color: AppColors.muted),
        fillColor: const Color(0xFF0C3A70),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Color(0x998FB6EE), width: 1.5)),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Color(0x998FB6EE), width: 1.5)),
      ),
    );
  }
}


/// Tick = shown, no tick = hidden. Returns the new hidden set, or null if closed without changes.
Future<Set<String>?> showFolderManager(BuildContext context, {required String title, required List<(String, String)> folders, required Set<String> hidden}) {
  final hid = {...hidden};
  var query = '';
  return showDialog<Set<String>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) {
        final rows = folders.where((f) => query.isEmpty || f.$2.toLowerCase().contains(query)).toList();
        final shown = folders.where((f) => !hid.contains(f.$1)).length;
        void setAll(bool show) => setD(() {
              for (final f in rows) {
                show ? hid.remove(f.$1) : hid.add(f.$1);
              }
            });
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 560, maxHeight: MediaQuery.sizeOf(ctx).height * 0.86),
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              decoration: BoxDecoration(color: const Color(0xF0123F80), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x99AAC8F0))),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: 1)),
                const SizedBox(height: 4),
                Text('Ticked folders are shown. $shown of ${folders.length} shown.', style: const TextStyle(color: AppColors.muted)),
                const SizedBox(height: 8),
                TextField(
                  decoration: const InputDecoration(hintText: 'Find a folder', isDense: true),
                  onChanged: (v) => setD(() => query = v.trim().toLowerCase()),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: rows.length,
                    itemBuilder: (_, i) {
                      final f = rows[i];
                      final on = !hid.contains(f.$1);
                      return Opacity(
                        opacity: on ? 1 : 0.55,
                        child: GlossyRow(
                          leading: Icon(on ? Icons.check_box : Icons.check_box_outline_blank, color: Colors.white),
                          title: f.$2.toUpperCase(),
                          subtitle: on ? 'SHOWN' : 'HIDDEN',
                          autofocus: i == 0,
                          height: 46,
                          onTap: () => setD(() => on ? hid.add(f.$1) : hid.remove(f.$1)),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(child: OutlinedButton(onPressed: () => setAll(true), child: const Text('SHOW ALL'))),
                  const SizedBox(width: 8),
                  Expanded(child: OutlinedButton(onPressed: () => setAll(false), child: const Text('HIDE ALL'))),
                  const SizedBox(width: 8),
                  Expanded(child: FilledButton(onPressed: () => Navigator.pop(ctx, hid), child: const Text('DONE'))),
                ]),
              ]),
            ),
          ),
        );
      },
    ),
  );
}

/// Opens the hide / show list for a section and saves it. True if something changed.
Future<bool> manageFolders(BuildContext context, String sectionKey, String title, Future<List<(String, String)>> Function() all) async {
  final folders = await all();
  if (!context.mounted) return false;
  final r = await showFolderManager(context, title: title, folders: folders, hidden: Storage.hidden(sectionKey));
  if (r == null) return false;
  await Storage.setHidden(sectionKey, r);
  return true;
}


/// The remote's Back button (and Esc on keyboards).
bool isBackKey(LogicalKeyboardKey k) =>
    k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.browserBack;


/// TV remote: Right from a list jumps into the panel beside it (Play,
/// Reload, Full screen…), and Left from the panel's left-most button comes
/// back to the row you were on. Flutter's own arrow moves couldn't always
/// find their way across.
class RemoteJump {
  final FocusNode panelNode = FocusNode(debugLabel: 'panel', skipTraversal: true, canRequestFocus: false);
  FocusNode? _row;

  void dispose() => panelNode.dispose();

  Iterable<FocusNode> get _targets =>
      panelNode.traversalDescendants.where((d) => d.context != null && d.canRequestFocus && d.rect.width > 0);

  /// [onLeft]: Left in the list goes back a page (nothing is to its left).
  Widget list(Widget child, {VoidCallback? onLeft}) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, e) {
          if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.arrowLeft && onLeft != null) {
            onLeft();
            return KeyEventResult.handled;
          }
          if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.arrowRight) return KeyEventResult.ignored;
          final t = _targets.toList();
          if (t.isEmpty) return KeyEventResult.ignored;
          _row = FocusManager.instance.primaryFocus;
          // The button nearest the top-left.
          t.sort((a, b) {
            final dy = a.rect.top.compareTo(b.rect.top);
            return dy != 0 ? dy : a.rect.left.compareTo(b.rect.left);
          });
          t.first.requestFocus();
          return KeyEventResult.handled;
        },
        child: child,
      );

  Widget panel(Widget child) => Focus(
        focusNode: panelNode,
        onKeyEvent: (node, e) {
          if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.arrowLeft) return KeyEventResult.ignored;
          final cur = FocusManager.instance.primaryFocus;
          if (cur == null) return KeyEventResult.ignored;
          // Another button to the left in the panel: let the arrow move there.
          final r = cur.rect;
          final more = _targets.any((d) => d != cur && d.rect.right <= r.left + 2 && d.rect.bottom > r.top && d.rect.top < r.bottom);
          if (more) return KeyEventResult.ignored;
          final row = _row;
          if (row != null && row.context != null) {
            row.requestFocus();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child,
      );
}
