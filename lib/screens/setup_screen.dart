import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../portal.dart';
import '../storage.dart';
import '../theme.dart';
import 'home_screen.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, this.notice = ''});

  /// Shown at the top, e.g. when the service has ended.
  final String notice;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _url = TextEditingController(text: Storage.portalUrl);
  final _m3u = TextEditingController(text: Storage.m3uUrl);
  final _xtUrl = TextEditingController(text: Storage.xtUrl);
  final _xtUser = TextEditingController(text: Storage.xtUser);
  final _xtPass = TextEditingController(text: Storage.xtPass);
  late String _kind = Storage.kind;
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _url.dispose();
    _m3u.dispose();
    _xtUrl.dispose();
    _xtUser.dispose();
    _xtPass.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    // Keep what worked before, in case the new details don't.
    final old = (Storage.kind, Storage.portalUrl, Storage.xtUrl, Storage.xtUser, Storage.xtPass, Storage.m3uUrl);
    if (_kind == 'xtream') {
      if (_xtUrl.text.trim().isEmpty || _xtUser.text.trim().isEmpty || _xtPass.text.trim().isEmpty) {
        setState(() => _error = 'Type the server link, your username and your password.');
        return;
      }
    } else if (_kind == 'm3u') {
      if (_m3u.text.trim().isEmpty) {
        setState(() => _error = 'Paste the playlist link.');
        return;
      }
    } else if (_url.text.trim().isEmpty) {
      setState(() => _error = 'Paste the link your provider gave you.');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    if (_kind == 'xtream') {
      await Storage.setXtream(_xtUrl.text, _xtUser.text, _xtPass.text);
    } else if (_kind == 'm3u') {
      await Storage.setM3uUrl(_m3u.text);
    } else {
      await Storage.setPortalUrl(_url.text.trim());
    }
    await Storage.setKind(_kind);
    try {
      await Portal.instance.connect(force: true);
      if (!mounted) return;
      FolderCache.clear();
      Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const HomeScreen()), (_) => false);
    } catch (e) {
      await Storage.setKind(old.$1);
      await Storage.setPortalUrl(old.$2);
      await Storage.setXtream(old.$3, old.$4, old.$5);
      await Storage.setM3uUrl(old.$6);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  Widget _kindButton(String k, String label, String sub) {
    final on = _kind == k;
    return Expanded(
      child: OutlinedButton(
        onPressed: () => setState(() {
          _kind = k;
          _error = '';
        }),
        style: OutlinedButton.styleFrom(
          backgroundColor: on ? Colors.white : Colors.transparent,
          foregroundColor: on ? AppColors.selectedText : Colors.white,
          padding: const EdgeInsets.all(12),
          alignment: Alignment.centerLeft,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(sub, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w400)),
        ]),
      ),
    );
  }

  Future<void> _editMac() async {
    final c = TextEditingController(text: Storage.mac);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        alignment: Alignment.topCenter,
        title: const Text('Change device ID'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Only change this if your provider already has a different ID for you.', style: TextStyle(color: AppColors.muted)),
          const SizedBox(height: 12),
          TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: '00:1A:79:XX:XX:XX')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, Storage.generateMac()), child: const Text('New random')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
    if (result == null) return;
    if (!Storage.isValidMac(result)) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That ID should look like 00:1A:79:12:34:56')));
      return;
    }
    await Storage.setMac(result);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgDeep,
      body: ClassicBackground(
       child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const _Logo(),
                const SizedBox(height: 28),
                if (widget.notice.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0x33FF7A7A),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFFF7A7A)),
                    ),
                    child: Text(widget.notice, style: const TextStyle(fontSize: 15, color: Colors.white)),
                  ),
                  const SizedBox(height: 18),
                ],
                const Text("Let's get you watching", style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                const Text('How did your provider set you up?', style: TextStyle(fontSize: 16, color: AppColors.muted)),
                const SizedBox(height: 16),
                Row(children: [
                  _kindButton('mac', 'Device ID + link', 'Like a MAG box: a portal link for your ID'),
                  const SizedBox(width: 10),
                  _kindButton('xtream', 'Username + password', 'A server link with a login (like in Kodi)'),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  _kindButton('m3u', 'M3U playlist link', 'A channel list link, like the ones VLC opens'),
                ]),
                const SizedBox(height: 16),
                if (_kind == 'xtream')
                  _Card(children: [
                    const _Label('SERVER LINK'),
                    const SizedBox(height: 8),
                    _TypeField(controller: _xtUrl, title: 'Server link', hint: 'http://server.com:8080', url: true, onChanged: () => setState(() {})),
                    const SizedBox(height: 14),
                    const _Label('USERNAME'),
                    const SizedBox(height: 8),
                    _TypeField(controller: _xtUser, title: 'Username', hint: 'Your username', onChanged: () => setState(() {})),
                    const SizedBox(height: 14),
                    const _Label('PASSWORD'),
                    const SizedBox(height: 8),
                    _TypeField(controller: _xtPass, title: 'Password', hint: 'Your password', secret: true, onChanged: () => setState(() {})),
                    const SizedBox(height: 8),
                    const Text("The same details you'd type into Kodi or TiviMate. They stay on this device.", style: TextStyle(color: AppColors.muted, height: 1.4)),
                  ]),
                if (_kind == 'm3u')
                  _Card(children: [
                    const _Label('PLAYLIST LINK'),
                    const SizedBox(height: 8),
                    _TypeField(controller: _m3u, title: 'Playlist link', hint: 'http://example.com/playlist.m3u', url: true, onChanged: () => setState(() {})),
                    const SizedBox(height: 8),
                    const Text('Any playlist link works, even one without .m3u in it. No device ID, username or password needed.', style: TextStyle(color: AppColors.muted, height: 1.4)),
                  ]),
                if (_kind == 'mac') ...[
                _Card(children: [
                  const _Label('STEP 1 · YOUR DEVICE ID'),
                  const SizedBox(height: 10),
                  Text(Storage.mac, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600, letterSpacing: 1)),
                  const SizedBox(height: 8),
                  const Text('Send this to your IPTV provider so they can turn on your account.', style: TextStyle(color: AppColors.muted, height: 1.4)),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: Storage.mac));
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Device ID copied')));
                        },
                        icon: const Icon(Icons.copy, size: 18),
                        label: const Text('Copy'),
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _editMac,
                        icon: const Icon(Icons.edit, size: 18),
                        label: const Text('Change'),
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                      ),
                    ),
                  ]),
                ]),
                const SizedBox(height: 16),
                _Card(children: [
                  const _Label('STEP 2 · PROVIDER LINK'),
                  const SizedBox(height: 10),
                  _TypeField(controller: _url, title: 'Provider link', hint: 'http://your-provider.com/c/', url: true, onChanged: () => setState(() {})),
                  const SizedBox(height: 8),
                  const Text('Paste the link your provider gave you.', style: TextStyle(color: AppColors.muted)),
                ]),
                ],
                if (_error.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(_error, style: const TextStyle(color: Color(0xFFFF8A8A), height: 1.4)),
                ],
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _busy ? null : _start,
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 56), textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  child: _busy
                      ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                      : const Text('Start watching'),
                ),
              ]),
            ),
          ),
        ),
       ),
      ),
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo();
  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(color: AppColors.accent, borderRadius: BorderRadius.circular(12)),
        child: const Icon(Icons.live_tv, color: Colors.white),
      ),
      const SizedBox(width: 12),
      const Text(kAppName, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
    ]);
  }
}

class _Card extends StatelessWidget {
  final List<Widget> children;
  const _Card({required this.children});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }
}

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);
  @override
  Widget build(BuildContext context) =>
      Text(text, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.muted, letterSpacing: 0.6));
}


/// A box that shows what's typed. Tapping it (or OK on a remote) opens a
/// typing box at the TOP of the screen, so the on-screen keyboard never
/// covers what you're typing (it used to on TVs).
class _TypeField extends StatefulWidget {
  final TextEditingController controller;
  final String title;
  final String hint;
  final bool url;
  final bool secret;
  final VoidCallback onChanged;
  const _TypeField({required this.controller, required this.title, required this.hint, this.url = false, this.secret = false, required this.onChanged});
  @override
  State<_TypeField> createState() => _TypeFieldState();
}

class _TypeFieldState extends State<_TypeField> {
  bool _focused = false;

  Future<void> _edit() async {
    final result = await typeText(context, title: widget.title, hint: widget.hint, initial: widget.controller.text, url: widget.url, secret: widget.secret);
    if (result == null) return;
    widget.controller.text = result.trim();
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.controller.text;
    final shown = t.isEmpty ? widget.hint : (widget.secret ? '•' * t.length : t);
    return InkWell(
      onTap: _edit,
      onFocusChange: (f) => setState(() => _focused = f),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: _focused ? Colors.white : const Color(0x22FFFFFF),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _focused ? AppColors.gold : AppColors.border, width: _focused ? 3 : 1),
        ),
        child: Row(children: [
          Expanded(
            child: Text(
              shown,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                color: _focused ? AppColors.selectedText : (t.isEmpty ? AppColors.muted : Colors.white),
              ),
            ),
          ),
          Icon(Icons.edit, size: 18, color: _focused ? AppColors.selectedText : AppColors.muted),
        ]),
      ),
    );
  }
}

/// Typing box pinned to the top of the screen, big text, with Done.
Future<String?> typeText(BuildContext context,
    {required String title, String hint = '', String initial = '', bool url = false, bool secret = false}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => Dialog(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
      backgroundColor: AppColors.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 700),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.white)),
            const SizedBox(height: 10),
            TextField(
              controller: c,
              autofocus: true,
              obscureText: secret,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: url ? TextInputType.url : TextInputType.text,
              textInputAction: TextInputAction.done,
              style: const TextStyle(fontSize: 20, color: Colors.white),
              decoration: InputDecoration(hintText: hint, hintStyle: const TextStyle(color: AppColors.muted)),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              const SizedBox(width: 8),
              FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Done')),
            ]),
          ]),
        ),
      ),
    ),
  );
}
