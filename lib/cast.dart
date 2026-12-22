// Chromecast / Google TV casting.
//
// Finds Chromecasts on your Wi-Fi (they announce themselves as
// "_googlecast._tcp"), opens Google's standard video player on the TV and
// hands it the video link. The TV then fetches the video itself.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:multicast_dns/multicast_dns.dart';

import 'config.dart';
import 'storage.dart';

class CastDevice {
  final String name;
  final String host;
  final int port;
  const CastDevice(this.name, this.host, [this.port = 8009]);
}

/// Looks for Chromecasts / Google TVs on the network for a few seconds.
Future<List<CastDevice>> findCastDevices({Duration wait = const Duration(seconds: 4)}) async {
  final found = <String, CastDevice>{};
  final noReusePort = Platform.isAndroid || Platform.isWindows;
  final client = MDnsClient(
    rawDatagramSocketFactory: (dynamic host, int port, {bool reuseAddress = true, bool reusePort = false, int ttl = 1}) =>
        RawDatagramSocket.bind(host, port, reuseAddress: true, reusePort: noReusePort ? false : reusePort, ttl: ttl),
  );
  try {
    await client.start();
    final names = <String>{};
    await for (final ptr in client.lookup<PtrResourceRecord>(
        ResourceRecordQuery.serverPointer('_googlecast._tcp.local'),
        timeout: wait)) {
      names.add(ptr.domainName);
    }
    for (final name in names) {
      var friendly = name.split('._googlecast').first;
      try {
        await for (final txt in client.lookup<TxtResourceRecord>(ResourceRecordQuery.text(name), timeout: const Duration(seconds: 2))) {
          for (final line in txt.text.split('\n')) {
            if (line.startsWith('fn=') && line.length > 3) friendly = line.substring(3);
          }
        }
      } catch (_) {}
      await for (final srv in client.lookup<SrvResourceRecord>(ResourceRecordQuery.service(name), timeout: const Duration(seconds: 2))) {
        await for (final ip in client.lookup<IPAddressResourceRecord>(ResourceRecordQuery.addressIPv4(srv.target), timeout: const Duration(seconds: 2))) {
          found[ip.address.address] = CastDevice(friendly, ip.address.address, srv.port);
          break;
        }
        break;
      }
    }
  } catch (_) {
    // Search not possible on this network/device: the "type the address" option still works.
  } finally {
    try {
      client.stop();
    } catch (_) {}
  }
  return found.values.toList()..sort((a, b) => a.name.compareTo(b.name));
}

/// What the TV is doing right now.
class CastState {
  final String player; // 'LOADING', 'BUFFERING', 'PLAYING', 'PAUSED', 'IDLE', 'STOPPED'
  final double position; // seconds
  final double duration; // seconds (0 = unknown / live)
  final String error;
  const CastState({this.player = 'LOADING', this.position = 0, this.duration = 0, this.error = ''});
  bool get playing => player == 'PLAYING' || player == 'BUFFERING';
}

/// One connection to a Chromecast (Cast v2 protocol, done by hand).
class CastSession {
  static const _app = 'CC1AD845'; // Google's standard media player on the TV
  static const _nsConn = 'urn:x-cast:com.google.cast.tp.connection';
  static const _nsBeat = 'urn:x-cast:com.google.cast.tp.heartbeat';
  static const _nsRecv = 'urn:x-cast:com.google.cast.receiver';
  static const _nsMedia = 'urn:x-cast:com.google.cast.media';

  final CastDevice device;
  final state = ValueNotifier<CastState>(const CastState());
  SecureSocket? _sock;
  final List<int> _in = [];
  Timer? _ping;
  String? _transport;
  String? _session;
  int? _mediaId;
  int _req = 1;
  DateTime _stamp = DateTime.now();
  Completer<void>? _ready;
  bool _closed = false;

  CastSession._(this.device);

  static Future<CastSession> connect(CastDevice d) async {
    final s = CastSession._(d);
    s._sock = await SecureSocket.connect(d.host, d.port, onBadCertificate: (_) => true, timeout: const Duration(seconds: 6));
    s._sock!.listen(s._onData, onDone: s._gone, onError: (_) => s._gone(), cancelOnError: true);
    s._send('receiver-0', _nsConn, {'type': 'CONNECT', 'origin': {}});
    s._ping = Timer.periodic(const Duration(seconds: 5), (_) {
      s._send('receiver-0', _nsBeat, {'type': 'PING'});
      if (s._transport != null && s._mediaId != null) s._send(s._transport!, _nsMedia, {'type': 'GET_STATUS', 'requestId': s._req++});
    });
    s._ready = Completer<void>();
    s._send('receiver-0', _nsRecv, {'type': 'LAUNCH', 'appId': _app, 'requestId': s._req++});
    try {
      await s._ready!.future.timeout(const Duration(seconds: 15));
    } catch (e) {
      s.close(stopTv: false);
      throw Exception("The TV didn't answer. Make sure it's on and on the same Wi-Fi.");
    }
    return s;
  }

  /// Plays [url] on the TV, starting at [startAt] seconds.
  void load(String url, {required String title, bool live = false, double startAt = 0}) {
    state.value = const CastState(player: 'LOADING');
    _mediaId = null;
    _send(_transport!, _nsMedia, {
      'type': 'LOAD',
      'requestId': _req++,
      'sessionId': _session,
      'autoplay': true,
      'currentTime': live ? 0 : startAt,
      'media': {
        'contentId': url,
        'contentType': _contentType(url, live),
        'streamType': live ? 'LIVE' : 'BUFFERED',
        'metadata': {'metadataType': 0, 'title': title},
      },
    });
  }

  /// Where the TV is now (counts forward between the TV's own updates).
  double get position {
    final st = state.value;
    var p = st.position;
    if (st.player == 'PLAYING') p += DateTime.now().difference(_stamp).inMilliseconds / 1000.0;
    if (st.duration > 0 && p > st.duration) p = st.duration;
    return p;
  }

  void play() => _media('PLAY');
  void pause() => _media('PAUSE');
  void seek(double seconds) => _media('SEEK', {'currentTime': seconds < 0 ? 0 : seconds});

  /// Ends casting. With [stopTv] the TV goes back to its home screen.
  void close({bool stopTv = true}) {
    if (_closed) return;
    if (stopTv && _session != null) _send('receiver-0', _nsRecv, {'type': 'STOP', 'sessionId': _session, 'requestId': _req++});
    _closed = true;
    _ping?.cancel();
    final s = _sock;
    _sock = null;
    Future.delayed(const Duration(milliseconds: 300), () {
      try {
        s?.destroy();
      } catch (_) {}
    });
    if (state.value.player != 'STOPPED') {
      state.value = CastState(player: 'STOPPED', position: state.value.position, duration: state.value.duration);
    }
  }

  // ---- inside ----

  void _media(String type, [Map<String, dynamic> extra = const {}]) {
    if (_transport == null || _mediaId == null) return;
    _send(_transport!, _nsMedia, {'type': type, 'requestId': _req++, 'mediaSessionId': _mediaId, ...extra});
  }

  static String _contentType(String url, bool live) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? url.toLowerCase();
    if (url.toLowerCase().contains('m3u8')) return 'application/x-mpegURL';
    if (path.endsWith('.mkv')) return 'video/x-matroska';
    if (path.endsWith('.webm')) return 'video/webm';
    if (path.endsWith('.ts') || (live && !path.endsWith('.mp4'))) return 'video/mp2t';
    return 'video/mp4';
  }

  void _gone() {
    if (_closed) return;
    _closed = true;
    _ping?.cancel();
    if (_ready != null && !_ready!.isCompleted) _ready!.completeError('closed');
    state.value = CastState(player: 'STOPPED', position: state.value.position, duration: state.value.duration, error: 'Lost the connection to the TV.');
  }

  void _send(String dest, String ns, Map<String, dynamic> payload) {
    final sock = _sock;
    if (sock == null) return;
    final body = <int>[
      0x08, 0x00, // protocol_version = CASTV2_1_0
      ..._str(2, 'sender-0'),
      ..._str(3, dest),
      ..._str(4, ns),
      0x28, 0x00, // payload_type = STRING
      ..._str(6, jsonEncode(payload)),
    ];
    final n = body.length;
    try {
      sock.add([(n >> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff, ...body]);
    } catch (_) {
      _gone();
    }
  }

  static List<int> _varint(int v) {
    final out = <int>[];
    while (v >= 0x80) {
      out.add((v & 0x7f) | 0x80);
      v >>= 7;
    }
    out.add(v);
    return out;
  }

  static List<int> _str(int field, String s) {
    final b = utf8.encode(s);
    return [(field << 3) | 2, ..._varint(b.length), ...b];
  }

  void _onData(List<int> data) {
    _in.addAll(data);
    while (_in.length >= 4) {
      final n = (_in[0] << 24) | (_in[1] << 16) | (_in[2] << 8) | _in[3];
      if (_in.length < 4 + n) return;
      final msg = _in.sublist(4, 4 + n);
      _in.removeRange(0, 4 + n);
      try {
        _handle(msg);
      } catch (_) {}
    }
  }

  void _handle(List<int> m) {
    String ns = '', source = '', payload = '';
    var i = 0;
    int readVarint() {
      var shift = 0, v = 0;
      while (i < m.length) {
        final b = m[i++];
        v |= (b & 0x7f) << shift;
        if (b < 0x80) break;
        shift += 7;
      }
      return v;
    }

    while (i < m.length) {
      final key = readVarint();
      final field = key >> 3, wire = key & 7;
      if (wire == 0) {
        readVarint();
      } else if (wire == 2) {
        final len = readVarint();
        final bytes = m.sublist(i, i + len);
        i += len;
        if (field == 2) source = utf8.decode(bytes, allowMalformed: true);
        if (field == 4) ns = utf8.decode(bytes, allowMalformed: true);
        if (field == 6) payload = utf8.decode(bytes, allowMalformed: true);
      } else if (wire == 1) {
        i += 8;
      } else if (wire == 5) {
        i += 4;
      } else {
        return;
      }
    }
    if (payload.isEmpty) return;
    final j = jsonDecode(payload);
    if (j is! Map) return;
    final type = '${j['type']}';

    if (ns == _nsBeat && type == 'PING') {
      _send(source.isEmpty ? 'receiver-0' : source, _nsBeat, {'type': 'PONG'});
      return;
    }
    if (ns == _nsRecv && type == 'RECEIVER_STATUS') {
      final apps = (j['status'] is Map ? j['status']['applications'] : null) as List?;
      final ours = apps?.cast<dynamic>().firstWhere((a) => a is Map && a['appId'] == _app, orElse: () => null);
      if (ours is Map && _transport == null) {
        _transport = '${ours['transportId']}';
        _session = '${ours['sessionId']}';
        _send(_transport!, _nsConn, {'type': 'CONNECT', 'origin': {}});
        if (_ready != null && !_ready!.isCompleted) _ready!.complete();
      } else if (ours == null && _transport != null) {
        // Someone else started something on the TV, or it was switched off.
        close(stopTv: false);
      }
      return;
    }
    if (ns == _nsRecv && type == 'LAUNCH_ERROR') {
      if (_ready != null && !_ready!.isCompleted) _ready!.completeError('launch');
      return;
    }
    if (ns == _nsMedia) {
      if (type == 'MEDIA_STATUS') {
        final list = j['status'] as List?;
        if (list == null || list.isEmpty) return;
        final s = list.first as Map;
        if (s['mediaSessionId'] != null) _mediaId = (s['mediaSessionId'] as num).toInt();
        final media = s['media'];
        final dur = media is Map && media['duration'] is num ? (media['duration'] as num).toDouble() : state.value.duration;
        final pos = s['currentTime'] is num ? (s['currentTime'] as num).toDouble() : state.value.position;
        var player = '${s['playerState'] ?? state.value.player}';
        var error = '';
        if (player == 'IDLE' && s['idleReason'] == 'ERROR') {
          error = "The TV couldn't play this video. Your provider may only allow it on this device.";
        }
        if (player == 'IDLE' && s['idleReason'] == 'FINISHED') player = 'FINISHED';
        _stamp = DateTime.now();
        state.value = CastState(player: player, position: pos, duration: dur, error: error);
      } else if (type == 'LOAD_FAILED' || type == 'LOAD_CANCELLED' || type == 'INVALID_REQUEST') {
        state.value = CastState(
          player: 'IDLE',
          position: state.value.position,
          duration: state.value.duration,
          error: "The TV couldn't play this video. Your provider may only allow it on this device, or the TV can't play this format.",
        );
      }
    }
  }
}

/// Shows the list of TVs to cast to. Returns null if cancelled.
Future<CastDevice?> pickCastDevice(BuildContext context) {
  return showDialog<CastDevice>(
    context: context,
    builder: (ctx) => const _CastPicker(),
  );
}

class _CastPicker extends StatefulWidget {
  const _CastPicker();
  @override
  State<_CastPicker> createState() => _CastPickerState();
}

class _CastPickerState extends State<_CastPicker> {
  List<CastDevice>? _list;

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    setState(() => _list = null);
    final l = await findCastDevices();
    if (mounted) setState(() => _list = l);
  }

  Future<void> _typeAddress() async {
    final c = TextEditingController(text: Storage.castIp);
    final ip = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text("TV's address", style: TextStyle(color: Colors.white)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text(
            "On the Chromecast / Google TV: Settings → System → About → Status → IP address.",
            style: TextStyle(color: AppColors.muted),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: TextInputType.url,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(hintText: '192.168.1.50', hintStyle: TextStyle(color: AppColors.muted)),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Cast')),
        ],
      ),
    );
    final v = (ip ?? '').trim();
    if (v.isEmpty || !mounted) return;
    await Storage.setCastIp(v);
    if (mounted) Navigator.pop(context, CastDevice('TV ($v)', v));
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: const Row(children: [
        Icon(Icons.cast, color: Colors.white),
        SizedBox(width: 10),
        Text('Cast to TV', style: TextStyle(color: Colors.white)),
      ]),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (list == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Row(children: [
                SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
                SizedBox(width: 14),
                Text('Looking for Chromecasts…', style: TextStyle(color: AppColors.muted)),
              ]),
            )
          else if (list.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                "No Chromecast found. Make sure the TV is on and on the same Wi-Fi as this device, then search again — or type the TV's address.",
                style: TextStyle(color: AppColors.muted),
              ),
            )
          else
            for (final d in list)
              ListTile(
                leading: const Icon(Icons.tv, color: Colors.white),
                title: Text(d.name, style: const TextStyle(color: Colors.white)),
                subtitle: Text(d.host, style: const TextStyle(color: AppColors.muted)),
                onTap: () => Navigator.pop(context, d),
              ),
          ListTile(
            leading: const Icon(Icons.edit, color: AppColors.muted),
            title: const Text("Type the TV's address", style: TextStyle(color: AppColors.muted)),
            onTap: _typeAddress,
          ),
        ]),
      ),
      actions: [
        if (list != null) TextButton(onPressed: _search, child: const Text('Search again')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      ],
    );
  }
}
