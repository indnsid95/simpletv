import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'config.dart';
import 'storage.dart';

/// Your own remote buttons for the four options at the bottom of the screen
/// (red / green / yellow / blue). A button can be a quick press or a hold.
///
/// Android keeps Home (and Google TV's YouTube / Netflix buttons) for itself,
/// so those can't be used. Arrows, OK and Back are needed to move around.
class RemoteKeys {
  static const slots = ['Red box · View / Folders', 'Green box · A–Z / Sort', 'Yellow box · Favorite', 'Blue box · Search / Play'];

  /// slot -> {key, hold, name}
  static List<Map> get all => [for (final m in (Storage.getJson('remoteKeys', const []) as List? ?? const [])) if (m is Map) m];

  static Map? forSlot(int slot) => all.where((m) => m['slot'] == slot).firstOrNull;

  static Future<void> set(int slot, int key, bool hold, String name) {
    final l = all.where((m) => m['slot'] != slot && !(m['key'] == key && m['hold'] == hold)).toList();
    l.add({'slot': slot, 'key': key, 'hold': hold, 'name': name});
    return Storage.setJson('remoteKeys', l);
  }

  static Future<void> clear(int slot) => Storage.setJson('remoteKeys', all.where((m) => m['slot'] != slot).toList());

  static String describe(int slot) {
    final m = forSlot(slot);
    if (m == null) return 'No remote button yet — press OK to pick one';
    return 'Remote button: ${m['name']}${m['hold'] == true ? ' (hold it)' : ' (quick press)'}';
  }

  /// Buttons that can't be used: you need them to move around.
  static bool reserved(LogicalKeyboardKey k) => <LogicalKeyboardKey>{
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.goBack,
        LogicalKeyboardKey.browserBack,
        LogicalKeyboardKey.backspace,
        LogicalKeyboardKey.tab,
      }.contains(k);

  static String nameOf(LogicalKeyboardKey k) {
    final known = <LogicalKeyboardKey, String>{
      LogicalKeyboardKey.contextMenu: 'Menu ☰',
      LogicalKeyboardKey.mediaPlayPause: 'Play / Pause',
      LogicalKeyboardKey.mediaPlay: 'Play',
      LogicalKeyboardKey.mediaPause: 'Pause',
      LogicalKeyboardKey.mediaRewind: 'Rewind ⏪',
      LogicalKeyboardKey.mediaFastForward: 'Fast-forward ⏩',
      LogicalKeyboardKey.mediaStop: 'Stop',
      LogicalKeyboardKey.mediaTrackNext: 'Next',
      LogicalKeyboardKey.mediaTrackPrevious: 'Previous',
      LogicalKeyboardKey.channelUp: 'Channel +',
      LogicalKeyboardKey.channelDown: 'Channel −',
      LogicalKeyboardKey.info: 'Info',
      LogicalKeyboardKey.guide: 'Guide',
      LogicalKeyboardKey.colorF0Red: 'Red',
      LogicalKeyboardKey.colorF1Green: 'Green',
      LogicalKeyboardKey.colorF2Yellow: 'Yellow',
      LogicalKeyboardKey.colorF3Blue: 'Blue',
    };
    final n = known[k];
    if (n != null) return n;
    final label = k.keyLabel;
    return label.trim().isNotEmpty ? label : 'Button ${k.keyId}';
  }

  // ---------------------------------------------------- handling presses

  static int? _downKey;
  static DateTime _downAt = DateTime.now();
  static bool _holdFired = false;

  /// Runs your own buttons. [actions] are the four options on this screen.
  static KeyEventResult handle(KeyEvent e, List<VoidCallback?> actions) {
    final maps = all;
    if (maps.isEmpty) return KeyEventResult.ignored;
    final id = e.logicalKey.keyId;
    final mine = maps.where((m) => m['key'] == id).toList();
    if (mine.isEmpty) return KeyEventResult.ignored;
    final press = mine.where((m) => m['hold'] != true).firstOrNull;
    final hold = mine.where((m) => m['hold'] == true).firstOrNull;
    void run(Map? m) {
      final slot = (m?['slot'] as num?)?.toInt() ?? -1;
      if (slot >= 0 && slot < actions.length) actions[slot]?.call();
    }

    if (e is KeyDownEvent) {
      _downKey = id;
      _downAt = DateTime.now();
      _holdFired = false;
      // No hold set for this button: act right away.
      if (hold == null) {
        run(press);
        _downKey = null;
      }
      return KeyEventResult.handled;
    }
    if (e is KeyRepeatEvent) {
      if (hold != null && _downKey == id && !_holdFired && DateTime.now().difference(_downAt).inMilliseconds >= 500) {
        _holdFired = true;
        run(hold);
      }
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) {
      if (_downKey == id) {
        if (!_holdFired && DateTime.now().difference(_downAt).inMilliseconds >= 500 && hold != null) {
          run(hold); // some remotes don't send repeats while held
        } else if (!_holdFired) {
          run(press);
        }
      }
      _downKey = null;
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
}

/// Settings: "press the remote button you want". Returns true if saved / cleared.
Future<bool> learnRemoteKey(BuildContext context, int slot) async {
  final r = await showDialog<bool>(context: context, builder: (_) => _LearnDialog(slot: slot));
  return r == true;
}

class _LearnDialog extends StatefulWidget {
  final int slot;
  const _LearnDialog({required this.slot});

  @override
  State<_LearnDialog> createState() => _LearnDialogState();
}

class _LearnDialogState extends State<_LearnDialog> {
  String _msg = 'Press the remote button you want.\nHold it for a second to make it a long press.';
  int? _key;
  DateTime _at = DateTime.now();
  bool _done = false;

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (_done) return KeyEventResult.handled;
    final k = e.logicalKey;
    if (e is KeyDownEvent) {
      if (k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.browserBack) {
        Navigator.pop(context);
        return KeyEventResult.handled;
      }
      if (RemoteKeys.reserved(k)) {
        setState(() => _msg = "That button is needed to move around. Pick another one\n(for example Menu ☰, Play/Pause, Rewind or Fast-forward).");
        return KeyEventResult.handled;
      }
      _key = k.keyId;
      _at = DateTime.now();
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent && _key == k.keyId) {
      final hold = DateTime.now().difference(_at).inMilliseconds >= 500;
      _done = true;
      RemoteKeys.set(widget.slot, k.keyId, hold, RemoteKeys.nameOf(k)).then((_) {
        if (mounted) Navigator.pop(context, true);
      });
      return KeyEventResult.handled;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(RemoteKeys.slots[widget.slot]),
      content: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_msg, style: const TextStyle(fontSize: 16, height: 1.4)),
          const SizedBox(height: 12),
          Text('Now: ${RemoteKeys.describe(widget.slot)}', style: const TextStyle(color: AppColors.muted)),
          const SizedBox(height: 6),
          const Text("Home can't be used: Android keeps it for itself.", style: TextStyle(color: AppColors.muted, fontSize: 13)),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await RemoteKeys.clear(widget.slot);
            if (context.mounted) Navigator.pop(context, true);
          },
          child: const Text('Clear', style: TextStyle(color: Colors.white)),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel', style: TextStyle(color: Colors.white))),
      ],
    );
  }
}
