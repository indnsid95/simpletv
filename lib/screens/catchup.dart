// Catch up: watch earlier programmes on channels where the provider keeps
// recordings (marked with the ⟲ clock icon in the channel list).
import 'package:flutter/material.dart';

import '../models.dart';
import '../portal.dart';
import '../theme.dart';
import 'player_screen.dart';

String _two(int v) => v.toString().padLeft(2, '0');

String _when(DateTime t) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  final diff = today.difference(day).inDays;
  const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final d = diff == 0 ? 'Today' : diff == 1 ? 'Yesterday' : names[t.weekday - 1];
  return '$d ${_two(t.hour)}:${_two(t.minute)}';
}

/// Shows the list of recordings for [ch] and plays the one you pick.
/// [stopLive] stops the live picture first (providers often allow only one
/// stream at a time); [resumeLive] starts it again when you come back.
Future<void> openCatchup(BuildContext context, Channel ch, {Future<void> Function()? stopLive, VoidCallback? resumeLive}) async {
  toast(context, 'Loading earlier programmes…');
  List<CatchupItem> items;
  try {
    items = await Portal.instance.catchup(ch);
  } catch (e) {
    if (context.mounted) toast(context, "Couldn't load earlier programmes: ${e is PortalException ? e.message : e}");
    return;
  }
  if (!context.mounted) return;
  if (items.isEmpty) {
    toast(context, 'No earlier programmes for ${ch.name} right now.');
    return;
  }
  final id = await showFolderPicker(context, title: 'CATCH UP · ${ch.name.toUpperCase()}', folders: [
    for (var i = 0; i < items.length; i++) ('$i', '${_when(items[i].start)}  ·  ${items[i].title}'),
  ]);
  if (id == null || !context.mounted) return;
  final it = items[int.parse(id)];
  await stopLive?.call();
  if (!context.mounted) return;
  await Navigator.of(context).push(playerRoute((_) => PlayerScreen.vod(
        title: '${ch.name} · ${it.title}',
        resolve: () => Portal.instance.catchupUrl(ch, it),
      )));
  resumeLive?.call();
}
