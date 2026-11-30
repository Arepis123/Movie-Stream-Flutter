import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../services/torrent_service.dart';
import '../widgets/tv_focus.dart';
import 'player_screen.dart';

class DownloadsScreen extends StatefulWidget {
  /// Only poll the engine while this tab is on screen.
  final bool visible;
  const DownloadsScreen({super.key, required this.visible});

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  List<TorrentStatus> _items = [];
  Timer? _timer;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    if (widget.visible) _startPolling();
  }

  @override
  void didUpdateWidget(covariant DownloadsScreen old) {
    super.didUpdateWidget(old);
    if (widget.visible && !old.visible) _startPolling();
    if (!widget.visible && old.visible) _timer?.cancel();
  }

  void _startPolling() {
    _refresh();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  Future<void> _refresh() async {
    try {
      final all = await TorrentService.list();
      if (!mounted) return;
      setState(() {
        _items = all.where((t) => t.mode == TorrentMode.download).toList()
          ..sort((a, b) => a.title.compareTo(b.title));
        _loaded = true;
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _delete(TorrentStatus t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete download?'),
        content: Text(
          '${t.title} (${formatBytes(t.size)}) will be removed from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await TorrentService.stop(t.hash, deleteFiles: true);
      _refresh();
    }
  }

  void _play(TorrentStatus t) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          // A finished file plays straight from disk; otherwise go through the stream server.
          url: t.finished ? t.path : t.url,
          hash: t.hash,
          title: t.title,
          imdb: t.imdb,
          deleteOnClose: false,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Downloads')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No downloads yet.\nOpen a movie and tap "Download" to save it for offline viewing.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : TorrentService.isTv
          ? ListView.separated(
              padding: const EdgeInsets.all(20),
              itemCount: _items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 14),
              // The whole row is focusable (OK = play); ▶ reaches pause/delete.
              itemBuilder: (_, i) => TvFocusable(
                key: ValueKey(_items[i].hash),
                scale: 1.02,
                autofocus: i == 0,
                onTap: () => _play(_items[i]),
                child: Container(
                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: _tile(_items[i], tappable: false),
                ),
              ),
            )
          : ListView.separated(
              itemCount: _items.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) => _tile(_items[i]),
            ),
    );
  }

  Widget _tile(TorrentStatus t, {bool tappable = true}) {
    final subtitle = t.finished
        ? '${t.quality ?? ''} · ${formatBytes(t.size)} · Ready to watch offline'
        : t.paused
        ? 'Paused · ${formatBytes(t.done)} of ${formatBytes(t.size)}'
        : '${formatBytes(t.done)} of ${formatBytes(t.size)} · ↓ ${formatBytes(t.downRate)}/s · ${t.peers} peers';
    return ListTile(
      onTap: tappable ? () => _play(t) : null,
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: t.poster == null
            ? const SizedBox(width: 40, height: 60, child: Icon(Icons.movie))
            : CachedNetworkImage(
                imageUrl: t.poster!,
                width: 40,
                height: 60,
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => const SizedBox(
                  width: 40,
                  height: 60,
                  child: Icon(Icons.movie),
                ),
              ),
      ),
      title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(subtitle, style: const TextStyle(fontSize: 12)),
          if (!t.finished)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(value: t.progress),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!t.finished)
            IconButton(
              tooltip: t.paused ? 'Resume' : 'Pause',
              icon: Icon(
                t.paused
                    ? Icons.play_circle_outline
                    : Icons.pause_circle_outline,
              ),
              onPressed: () async {
                t.paused
                    ? await TorrentService.resume(t.hash)
                    : await TorrentService.pause(t.hash);
                _refresh();
              },
            ),
          IconButton(
            tooltip: 'Delete',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _delete(t),
          ),
        ],
      ),
    );
  }
}
