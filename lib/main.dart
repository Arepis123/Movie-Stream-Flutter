import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'screens/browse_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/settings_screen.dart';
import 'services/torrent_service.dart';
import 'services/ui_scale.dart';
import 'widgets/tv_focus.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await TorrentService.detectTv();
  // A TV has no touchscreen; always draw focus highlights (Flutter otherwise
  // may decide it's in "touch" mode and hide them).
  if (TorrentService.isTv) {
    await UiScale.load();
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  }
  runApp(const MovieStreamApp());
}

class MovieStreamApp extends StatelessWidget {
  const MovieStreamApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF6AC045),
      brightness: Brightness.dark,
    );
    return MaterialApp(
      title: 'Movie Stream',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      // Wraps the Navigator, so dialogs and the player are scaled too.
      builder: TorrentService.isTv
          ? (context, child) => ValueListenableBuilder<double>(
              valueListenable: UiScale.value,
              builder: (_, scale, _) => ScaledApp(scale: scale, child: child!),
            )
          : null,
      // TV remotes send "select" / "enter" for the OK button; treat both as a tap.
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select):
            const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.enter): const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.numpadEnter):
            const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.gameButtonA):
            const ActivateIntent(),
      },
      darkTheme: withFocusStyles(
        ThemeData(
          colorScheme: scheme,
          useMaterial3: true,
          visualDensity: TorrentService.isTv ? VisualDensity.comfortable : null,
        ),
        tv: TorrentService.isTv,
      ),
      home: const HomeShell(),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  // One focus scope per tab, so ▶ from the side menu returns to the item
  // that was focused last on that tab.
  final _scopes = [for (var i = 0; i < 3; i++) FocusScopeNode()];
  final _rail = GlobalKey<_TvRailState>();

  /// Flutter only moves focus left to items that overlap vertically, so from
  /// a lower row ◀ would go nowhere (the menu sits at the top). When ◀ can't
  /// move any further inside the page, jump to the side menu instead.
  KeyEventResult _contentKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || e.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null) return KeyEventResult.ignored;
    if (!focused.focusInDirection(TraversalDirection.left)) {
      _rail.currentState?.focusSelected();
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    for (final s in _scopes) {
      s.dispose();
    }
    super.dispose();
  }

  static const _destinations = [
    (Icons.movie_outlined, Icons.movie, 'Browse'),
    (Icons.download_outlined, Icons.download, 'Downloads'),
    (Icons.settings_outlined, Icons.settings, 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final pages = IndexedStack(
      index: _index,
      children: [
        FocusScope(node: _scopes[0], child: const BrowseScreen()),
        FocusScope(
          node: _scopes[1],
          child: DownloadsScreen(visible: _index == 1),
        ),
        FocusScope(node: _scopes[2], child: const SettingsScreen()),
      ],
    );

    // TVs and wide screens: side rail (natural for D-pad left/right). Phones: bottom bar.
    final useRail =
        TorrentService.isTv || MediaQuery.sizeOf(context).width > 900;
    if (TorrentService.isTv) {
      return Scaffold(
        body: Row(
          children: [
            _TvRail(
              key: _rail,
              index: _index,
              destinations: _destinations,
              content: _scopes[_index],
              onSelect: (i) => setState(() => _index = i),
            ),
            Expanded(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: _contentKey,
                child: pages,
              ),
            ),
          ],
        ),
      );
    }
    if (useRail) {
      return Scaffold(
        body: Row(
          children: [
            NavigationRail(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              labelType: NavigationRailLabelType.all,
              destinations: [
                for (final d in _destinations)
                  NavigationRailDestination(
                    icon: Icon(d.$1),
                    selectedIcon: Icon(d.$2),
                    label: Text(d.$3),
                  ),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(child: pages),
          ],
        ),
      );
    }
    return Scaffold(
      body: pages,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          for (final d in _destinations)
            NavigationDestination(
              icon: Icon(d.$1),
              selectedIcon: Icon(d.$2),
              label: d.$3,
            ),
        ],
      ),
    );
  }
}

/// Side menu for TV. Each item zooms and gets a white ring when focused; the
/// open tab keeps an accent pill. Pressing ◀ from the content lands on the
/// open tab (not just the nearest item), and OK switches tabs.
class _TvRail extends StatefulWidget {
  final int index;
  final List<(IconData, IconData, String)> destinations;
  final ValueChanged<int> onSelect;
  final FocusScopeNode content;

  const _TvRail({
    super.key,
    required this.index,
    required this.destinations,
    required this.content,
    required this.onSelect,
  });

  @override
  State<_TvRail> createState() => _TvRailState();
}

class _TvRailState extends State<_TvRail> {
  late final _nodes = [
    for (final d in widget.destinations) FocusNode(debugLabel: 'rail ${d.$3}'),
  ];

  void focusSelected() {
    final n = _nodes[widget.index];
    n.requestFocus();
  }

  @override
  void dispose() {
    for (final n in _nodes) {
      n.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 112,
      color: scheme.surfaceContainerLow,
      child: FocusTraversalGroup(
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, e) {
            if (e is! KeyDownEvent ||
                e.logicalKey != LogicalKeyboardKey.arrowRight) {
              return KeyEventResult.ignored;
            }
            final last = widget.content.focusedChild;
            if (last == null || !last.canRequestFocus) {
              return KeyEventResult.ignored; // nearest item, as usual
            }
            last.requestFocus();
            return KeyEventResult.handled;
          },
          onFocusChange: (has) {
            if (has && !_nodes[widget.index].hasFocus) {
              _nodes[widget.index].requestFocus();
            }
          },
          child: Column(
            children: [
              const SizedBox(height: 24),
              Icon(Icons.play_circle_fill, size: 40, color: scheme.primary),
              const SizedBox(height: 28),
              for (var i = 0; i < widget.destinations.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: _item(context, i),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(BuildContext context, int i) {
    final scheme = Theme.of(context).colorScheme;
    final d = widget.destinations[i];
    final selected = i == widget.index;
    return TvFocusable(
      focusNode: _nodes[i],
      scale: 1.08,
      radius: 16,
      onTap: () => widget.onSelect(i),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected ? scheme.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          children: [
            Icon(
              selected ? d.$2 : d.$1,
              color: selected ? scheme.onPrimaryContainer : null,
            ),
            const SizedBox(height: 4),
            Text(
              d.$3,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                color: selected ? scheme.onPrimaryContainer : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
