import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../portal.dart';
import '../storage.dart';
import '../theme.dart';
import 'home_screen.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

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
                    TextField(controller: _xtUrl, keyboardType: TextInputType.url, autocorrect: false, decoration: const InputDecoration(hintText: 'http://server.com:8080')),
                    const SizedBox(height: 14),
                    const _Label('USERNAME'),
                    const SizedBox(height: 8),
                    TextField(controller: _xtUser, autocorrect: false, enableSuggestions: false),
                    const SizedBox(height: 14),
                    const _Label('PASSWORD'),
                    const SizedBox(height: 8),
                    TextField(controller: _xtPass, obscureText: true, autocorrect: false, enableSuggestions: false, onSubmitted: (_) => _start()),
                    const SizedBox(height: 8),
                    const Text("The same details you'd type into Kodi or TiviMate. They stay on this device.", style: TextStyle(color: AppColors.muted, height: 1.4)),
                  ]),
                if (_kind == 'm3u')
                  _Card(children: [
                    const _Label('PLAYLIST LINK'),
                    const SizedBox(height: 8),
                    TextField(controller: _m3u, keyboardType: TextInputType.url, autocorrect: false, onSubmitted: (_) => _start(), decoration: const InputDecoration(hintText: 'http://example.com/playlist.m3u')),
                    const SizedBox(height: 8),
                    const Text('Any playlist link works, even one without .m3u in it. No device ID, username or password needed.', style: TextStyle(color: AppColors.muted, height: 1.4)),
                  ]),
                if (_kind == 'mac') ...[
                _Card(children: [
                  const _Label('STEP 1 · YOUR DEVICE ID'),
                  const SizedBox(height: 10),
                  SelectableText(Storage.mac, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600, letterSpacing: 1)),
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
                  TextField(
                    controller: _url,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    onSubmitted: (_) => _start(),
                    decoration: const InputDecoration(hintText: 'http://your-provider.com/c/'),
                  ),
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
