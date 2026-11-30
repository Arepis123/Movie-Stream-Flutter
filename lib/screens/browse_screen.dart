import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../services/torrent_service.dart';
import '../services/yts_api.dart';
import 'details_screen.dart';

class BrowseScreen extends StatefulWidget {
  const BrowseScreen({super.key});

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  static const _sorts = {
    'date_added': 'Latest',
    'download_count': 'Popular',
    'rating': 'Top rated',
    'year': 'Year',
    'seeds': 'Most seeded',
  };
  static const _genres = [
    'All',
    'Action',
    'Adventure',
    'Animation',
    'Comedy',
    'Crime',
    'Documentary',
    'Drama',
    'Family',
    'Fantasy',
    'Horror',
    'Mystery',
    'Romance',
    'Sci-Fi',
    'Thriller',
    'War',
  ];

  final _movies = <Movie>[];
  final _scroll = ScrollController();
  final _search = TextEditingController();
  Timer? _debounce;
  String _sort = 'date_added';
  String _genre = 'All';
  int _page = 1;
  int _total = 0;
  bool _loading = false;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600)
        _load();
    });
    _reload();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  void _reload() {
    _generation++;
    setState(() {
      _movies.clear();
      _page = 1;
      _total = 0;
      _error = null;
      _loading = false;
    });
    _load();
  }

  Future<void> _load() async {
    if (_loading || (_total > 0 && _movies.length >= _total)) return;
    final gen = _generation;
    setState(() => _loading = true);
    try {
      final res = await YtsApi.list(
        page: _page,
        query: _search.text.trim(),
        sortBy: _sort,
        genre: _genre == 'All' ? null : _genre,
      );
      if (gen != _generation || !mounted) return;
      setState(() {
        _movies.addAll(res.movies);
        _total = res.total;
        _page++;
        if (res.movies.isEmpty) _total = _movies.length;
      });
    } catch (e) {
      if (gen == _generation && mounted) setState(() => _error = '$e');
    } finally {
      if (gen == _generation && mounted) setState(() => _loading = false);
    }
  }

  /// On TV a TextField traps the D-pad, so search happens in a dialog instead.
  Future<void> _openTvSearch() async {
    final ctrl = TextEditingController(text: _search.text);
    final q = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Search movies'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(hintText: 'Movie title'),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ctrl.text),
            child: const Text('Search'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (q == null) return;
    _search.text = q.trim();
    _reload();
  }

  /// Dropdowns are awkward with a remote; show a simple list instead.
  Future<void> _pickSortTv() async {
    final v = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Sort by'),
        children: [
          for (final e in _sorts.entries)
            ListTile(
              autofocus: e.key == _sort,
              selected: e.key == _sort,
              leading: Icon(
                e.key == _sort ? Icons.check_circle : Icons.circle_outlined,
              ),
              title: Text(e.value),
              onTap: () => Navigator.pop(c, e.key),
            ),
        ],
      ),
    );
    if (v == null || v == _sort) return;
    _sort = v;
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          if (TorrentService.isTv)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: Row(
                children: [
                  FilledButton.tonalIcon(
                    autofocus: true,
                    onPressed: _openTvSearch,
                    icon: const Icon(Icons.search),
                    label: Text(
                      _search.text.isEmpty
                          ? 'Search'
                          : 'Search: ${_search.text}',
                    ),
                  ),
                  if (_search.text.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: () {
                        _search.clear();
                        _reload();
                      },
                      icon: const Icon(Icons.clear),
                      label: const Text('Clear'),
                    ),
                  ],
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: SearchBar(
                controller: _search,
                hintText: 'Search movies',
                leading: const Icon(Icons.search),
                trailing: [
                  if (_search.text.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _search.clear();
                        _reload();
                      },
                    ),
                ],
                onChanged: (_) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 500), _reload);
                },
                onSubmitted: (_) => _reload(),
              ),
            ),
          SizedBox(
            height: TorrentService.isTv ? 56 : 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                if (TorrentService.isTv)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: OutlinedButton.icon(
                      onPressed: _pickSortTv,
                      icon: const Icon(Icons.sort),
                      label: Text('Sort: ${_sorts[_sort]}'),
                    ),
                  )
                else
                  DropdownButton<String>(
                    value: _sort,
                    underline: const SizedBox(),
                    items: _sorts.entries
                        .map(
                          (e) => DropdownMenuItem(
                            value: e.key,
                            child: Text(e.value),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      _sort = v!;
                      _reload();
                    },
                  ),
                const SizedBox(width: 8),
                for (final g in _genres)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(g),
                      selected: _genre == g,
                      onSelected: (_) {
                        _genre = g;
                        _reload();
                      },
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_error != null && _movies.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: 48),
              const SizedBox(height: 12),
              const Text(
                "Couldn't reach YTS.",
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                'Check that your VPN is connected, or set a working mirror in Settings.\n\n$_error',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: _reload, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }
    if (_movies.isEmpty && _loading)
      return const Center(child: CircularProgressIndicator());
    if (_movies.isEmpty) return const Center(child: Text('No movies found'));

    return RefreshIndicator(
      onRefresh: () async => _reload(),
      child: GridView.builder(
        controller: _scroll,
        // Extra room on TV so a zoomed, glowing card isn't clipped.
        padding: EdgeInsets.all(TorrentService.isTv ? 20 : 12),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 160,
          childAspectRatio: 0.52,
          crossAxisSpacing: TorrentService.isTv ? 18 : 10,
          mainAxisSpacing: TorrentService.isTv ? 18 : 10,
        ),
        itemCount: _movies.length + (_loading ? 1 : 0),
        itemBuilder: (context, i) {
          if (i >= _movies.length)
            return const Center(child: CircularProgressIndicator());
          return MovieCard(movie: _movies[i]);
        },
      ),
    );
  }
}

class MovieCard extends StatefulWidget {
  final Movie movie;
  const MovieCard({super.key, required this.movie});

  @override
  State<MovieCard> createState() => _MovieCardState();
}

class _MovieCardState extends State<MovieCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final movie = widget.movie;
    final primary = Theme.of(context).colorScheme.primary;
    final r = BorderRadius.circular(10);
    return InkWell(
      borderRadius: r,
      // The poster carries the focus look; no grey wash over the whole card.
      focusColor: Colors.transparent,
      onFocusChange: (f) => setState(() => _focused = f),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => DetailsScreen(movie: movie)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: AnimatedScale(
              scale: _focused ? 1.08 : 1.0,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                decoration: BoxDecoration(
                  borderRadius: r,
                  boxShadow: [
                    if (_focused)
                      BoxShadow(
                        color: primary.withValues(alpha: 0.6),
                        blurRadius: 22,
                        spreadRadius: 2,
                      ),
                  ],
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: r,
                  border: Border.all(
                    color: _focused ? Colors.white : Colors.transparent,
                    width: 3,
                  ),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: r,
                      child: Hero(
                        tag: 'poster-${movie.id}',
                        child: CachedNetworkImage(
                          imageUrl: movie.poster,
                          fit: BoxFit.cover,
                          placeholder: (_, _) =>
                              Container(color: Colors.white10),
                          errorWidget: (_, _, _) => Container(
                            color: Colors.white10,
                            child: const Icon(Icons.movie),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '★ ${movie.rating}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(height: _focused ? 10 : 6),
          Text(
            movie.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: _focused ? FontWeight.bold : FontWeight.w600,
              color: _focused ? primary : null,
            ),
          ),
          Text(
            '${movie.year}',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.6),
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}
