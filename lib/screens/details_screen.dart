import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../services/torrent_service.dart';
import '../services/yts_api.dart';
import '../widgets/tv_focus.dart';
import 'player_screen.dart';

class DetailsScreen extends StatefulWidget {
  final Movie movie;
  const DetailsScreen({super.key, required this.movie});

  @override
  State<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends State<DetailsScreen> {
  late Movie _movie = widget.movie;
  YtsTorrent? _selected;
  bool _busy = false;
  String _busyText = '';

  @override
  void initState() {
    super.initState();
    _pickDefault();
    // List results can be trimmed; fetch full details (seeds, description).
    YtsApi.details(_movie.id)
        .then((m) {
          if (!mounted) return;
          setState(() {
            _movie = m;
            _pickDefault();
          });
        })
        .catchError((_) {});
  }

  void _pickDefault() {
    if (_movie.torrents.isEmpty) return;
    final prev = _selected?.hash;
    _selected =
        _movie.torrents.where((t) => t.hash == prev).firstOrNull ??
        _movie.torrents.where((t) => t.quality == '1080p').firstOrNull ??
        _movie.torrents.first;
  }

  Future<void> _go(TorrentMode mode) async {
    final t = _selected;
    if (t == null || _busy) return;
    setState(() {
      _busy = true;
      _busyText = 'Finding peers…';
    });
    try {
      final url = await TorrentService.start(
        movie: _movie,
        torrent: t,
        mode: mode,
      );
      if (!mounted) return;
      if (mode == TorrentMode.stream) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PlayerScreen(
              url: url,
              hash: t.hash,
              title: _movie.title,
              imdb: _movie.imdb,
              deleteOnClose: true,
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Downloading ${_movie.title} (${t.quality}). You can watch it from Downloads while it downloads.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _actions({required bool tv}) {
    if (_busy) {
      return SizedBox(
        height: tv ? 52 : null,
        child: Row(
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Text(_busyText),
          ],
        ),
      );
    }
    final big = tv
        ? const EdgeInsets.symmetric(horizontal: 28, vertical: 18)
        : null;
    final stream = FilledButton.icon(
      autofocus: tv,
      style: FilledButton.styleFrom(padding: big),
      onPressed: _selected == null ? null : () => _go(TorrentMode.stream),
      icon: const Icon(Icons.play_arrow),
      label: const Text('Stream now'),
    );
    final download = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(padding: big),
      onPressed: _selected == null ? null : () => _go(TorrentMode.download),
      icon: const Icon(Icons.download),
      label: const Text('Download'),
    );
    if (tv) {
      return Row(children: [stream, const SizedBox(width: 16), download]);
    }
    return Row(
      children: [
        Expanded(child: stream),
        const SizedBox(width: 12),
        Expanded(child: download),
      ],
    );
  }

  Color _seedColor(int seeds) =>
      seeds >= 50 ? Colors.green : (seeds >= 10 ? Colors.orange : Colors.red);

  Widget _qualityCard(YtsTorrent t) {
    final scheme = Theme.of(context).colorScheme;
    final sel = _selected?.hash == t.hash;
    return TvFocusable(
      selected: sel,
      onTap: () => setState(() => _selected = t),
      child: Container(
        width: 170,
        padding: const EdgeInsets.all(12),
        color: sel
            ? scheme.primaryContainer.withValues(alpha: 0.7)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.85),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    t.label,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (sel) const Icon(Icons.check_circle, size: 18),
              ],
            ),
            const SizedBox(height: 4),
            Text(t.size, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(Icons.circle, size: 10, color: _seedColor(t.seeds)),
                const SizedBox(width: 6),
                Text(
                  '${t.seeds} seeds · ${t.peers} peers',
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Landscape TV layout: backdrop behind, poster left, everything else right.
  Widget _tvLayout(BuildContext context) {
    final m = _movie;
    final muted = TextStyle(color: Colors.white.withValues(alpha: 0.75));
    return Stack(
      fit: StackFit.expand,
      children: [
        if (m.background.isNotEmpty)
          CachedNetworkImage(imageUrl: m.background, fit: BoxFit.cover),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xF2000000), Color(0xCC000000), Color(0x66000000)],
            ),
          ),
        ),
        SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(40, 32, 40, 32),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Hero(
                  tag: 'poster-${m.id}',
                  child: CachedNetworkImage(
                    imageUrl: m.largePoster,
                    width: 190,
                    height: 285,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              const SizedBox(width: 36),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.title,
                      style: Theme.of(context).textTheme.headlineMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${m.year} · ${m.runtime} min · ★ ${m.rating}'
                      '${m.genres.isEmpty ? '' : ' · ${m.genres.join(', ')}'}',
                      style: muted,
                    ),
                    const SizedBox(height: 20),
                    if (m.torrents.isEmpty)
                      const Text('No torrents available.')
                    else
                      Wrap(
                        spacing: 14,
                        runSpacing: 14,
                        children: [for (final t in m.torrents) _qualityCard(t)],
                      ),
                    const SizedBox(height: 24),
                    _actions(tv: true),
                    const SizedBox(height: 10),
                    Text(
                      'Stream: starts in about a minute, not kept. Download: saved for offline watching.',
                      style: muted.copyWith(fontSize: 12),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      m.summary,
                      maxLines: 6,
                      overflow: TextOverflow.ellipsis,
                      style: muted.copyWith(height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (TorrentService.isTv) return Scaffold(body: _tvLayout(context));
    final m = _movie;
    final muted = TextStyle(color: Colors.white.withValues(alpha: 0.7));
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            expandedHeight: 220,
            flexibleSpace: FlexibleSpaceBar(
              background: m.background.isEmpty
                  ? null
                  : Stack(
                      fit: StackFit.expand,
                      children: [
                        CachedNetworkImage(
                          imageUrl: m.background,
                          fit: BoxFit.cover,
                        ),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Colors.black],
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Hero(
                          tag: 'poster-${m.id}',
                          child: CachedNetworkImage(
                            imageUrl: m.largePoster,
                            width: 110,
                            height: 165,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              m.title,
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${m.year} · ${m.runtime} min · ★ ${m.rating}',
                              style: muted,
                            ),
                            const SizedBox(height: 6),
                            Text(m.genres.join(', '), style: muted),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Quality',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  if (m.torrents.isEmpty) const Text('No torrents available.'),
                  RadioGroup<String>(
                    groupValue: _selected?.hash,
                    onChanged: (h) => setState(
                      () =>
                          _selected = m.torrents.firstWhere((t) => t.hash == h),
                    ),
                    child: Column(
                      children: [
                        for (final t in m.torrents)
                          RadioListTile<String>(
                            value: t.hash,
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: Text(t.label),
                            subtitle: Text(
                              '${t.size} · ${t.seeds} seeds · ${t.peers} peers',
                            ),
                            secondary: Icon(
                              Icons.circle,
                              size: 12,
                              color: _seedColor(t.seeds),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _actions(tv: false),
                  const SizedBox(height: 8),
                  Text(
                    'Stream: starts in about a minute, not kept. Download: saved for offline watching.',
                    style: muted.copyWith(fontSize: 12),
                  ),
                  const SizedBox(height: 20),
                  Text(m.summary, style: const TextStyle(height: 1.4)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
