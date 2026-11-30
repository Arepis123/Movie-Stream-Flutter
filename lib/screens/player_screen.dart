import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../services/subtitles.dart';
import '../services/torrent_service.dart';
import 'tracks_panel.dart';

class PlayerScreen extends StatefulWidget {
  final String url;
  final String hash;
  final String title;

  /// IMDb id (tt1234567) used to find subtitles; may be empty.
  final String imdb;

  /// True for "Stream now": the temporary data is removed when the player closes.
  final bool deleteOnClose;

  const PlayerScreen({
    super.key,
    required this.url,
    required this.hash,
    required this.title,
    required this.imdb,
    required this.deleteOnClose,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

/// Bottom-row buttons on TV, in D-pad order.
enum _Btn { playPause, back10, fwd10, tracks }

/// Full-screen player in the style of streaming apps:
///  - Controls stay hidden while playing; any key (or a tap) brings them up.
///  - TV: ◀/▶ scrub the timeline with a time preview (hold to go faster) and
///    seek when you stop; ▼ moves to the button row; OK plays/pauses.
///  - Audio & Subtitles opens a full-screen two-column panel.
class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player = Player(
    configuration: const PlayerConfiguration(bufferSize: 64 * 1024 * 1024),
  );
  late final VideoController _controller = VideoController(_player);
  final _focus = FocusNode();
  final _subs = <StreamSubscription>[];
  Timer? _poll;
  Timer? _hideTimer;
  Timer? _scrubCommit;
  Timer? _flashTimer;

  TorrentStatus? _status;
  bool _buffering = true;
  bool _started = false;
  bool _playing = false;
  Duration _pos = Duration.zero;
  Duration _dur = Duration.zero;
  String? _subLabel; // subtitle on screen, null = off

  bool _controls = false;
  bool _onButtons = false; // TV: focus on the button row instead of the bar
  _Btn _btn = _Btn.playPause;
  Duration? _scrubTo; // pending seek target while scrubbing
  int _repeat = 0; // how long ◀/▶ has been held, for acceleration
  int? _flash; // phone double-tap / FF-RW feedback: seconds, ± = side
  bool _panelOpen = false;

  bool get _tv => TorrentService.isTv;

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (!_tv) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }

    _subs.addAll([
      _player.stream.buffering.listen((b) => setState(() => _buffering = b)),
      _player.stream.playing.listen((p) {
        setState(() => _playing = p);
        p ? _scheduleHide() : _hideTimer?.cancel();
      }),
      _player.stream.duration.listen((d) => setState(() => _dur = d)),
      _player.stream.position.listen((p) {
        setState(() {
          _pos = p;
          if (!_started && p > Duration.zero) {
            _started = true;
            _showControls();
            _autoLoadSubtitles();
          }
        });
      }),
    ]);
    _player.open(Media(widget.url));

    _poll = Timer.periodic(const Duration(seconds: 1), (_) async {
      final s = await TorrentService.status(widget.hash);
      if (mounted) setState(() => _status = s);
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _hideTimer?.cancel();
    _scrubCommit?.cancel();
    _flashTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _focus.dispose();
    _player.dispose();
    WakelockPlus.disable();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([]);
    if (widget.deleteOnClose) {
      TorrentService.stop(widget.hash, deleteFiles: true);
    }
    super.dispose();
  }

  // ----------------------------------------------------------------- controls

  void _showControls() {
    if (!_controls) setState(() => _controls = true);
    _scheduleHide();
  }

  void _hideControls() {
    _hideTimer?.cancel();
    if (_controls) {
      setState(() {
        _controls = false;
        _onButtons = false;
        _btn = _Btn.playPause;
      });
    }
  }

  /// Controls fade out after a few idle seconds, but only while playing.
  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _playing && _scrubTo == null && !_panelOpen) {
        _hideControls();
      }
    });
  }

  void _togglePlay() {
    _player.playOrPause();
    _showControls();
  }

  Duration _clamp(Duration t) {
    if (t < Duration.zero) return Duration.zero;
    if (_dur > Duration.zero && t > _dur)
      return _dur - const Duration(seconds: 1);
    return t;
  }

  /// Moves the preview marker; the real seek happens once the user stops.
  void _scrub(int dir, {required bool repeat}) {
    _repeat = repeat ? _repeat + 1 : 0;
    final step = _repeat < 6 ? 10 : (_repeat < 20 ? 30 : 60);
    setState(() {
      _scrubTo = _clamp((_scrubTo ?? _pos) + Duration(seconds: dir * step));
    });
    _showControls();
    _scrubCommit?.cancel();
    _scrubCommit = Timer(const Duration(milliseconds: 900), _commitScrub);
  }

  void _commitScrub() {
    _scrubCommit?.cancel();
    final t = _scrubTo;
    if (t == null) return;
    _player.seek(t);
    setState(() {
      _pos = t;
      _scrubTo = null;
    });
    _scheduleHide();
  }

  void _seekBy(int seconds) {
    final t = _clamp(_pos + Duration(seconds: seconds));
    _player.seek(t);
    setState(() {
      _pos = t;
      _flash = seconds;
    });
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _flash = null);
    });
  }

  void _activate(_Btn b) {
    switch (b) {
      case _Btn.playPause:
        _togglePlay();
      case _Btn.back10:
        _seekBy(-10);
        _showControls();
      case _Btn.fwd10:
        _seekBy(10);
        _showControls();
      case _Btn.tracks:
        _openTracks();
    }
  }

  /// D-pad / TV remote handling.
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final repeat = e is KeyRepeatEvent;
    final ok =
        k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA;

    // Media keys work the same whether or not the controls are visible.
    if (k == LogicalKeyboardKey.mediaPlayPause ||
        k == LogicalKeyboardKey.space) {
      if (!repeat) _togglePlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPlay) {
      _player.play();
      _showControls();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPause) {
      _player.pause();
      _showControls();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaFastForward) {
      _seekBy(30);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaRewind) {
      _seekBy(-30);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.closedCaptionToggle ||
        k == LogicalKeyboardKey.contextMenu ||
        k == LogicalKeyboardKey.info) {
      if (!repeat) _openTracks();
      return KeyEventResult.handled;
    }

    final left = k == LogicalKeyboardKey.arrowLeft;
    final right = k == LogicalKeyboardKey.arrowRight;
    final up = k == LogicalKeyboardKey.arrowUp;
    final down = k == LogicalKeyboardKey.arrowDown;
    if (!(ok || left || right || up || down)) {
      return KeyEventResult.ignored; // Back etc. go to the navigator.
    }

    // Hidden: the first press only wakes the controls (◀/▶ also scrub).
    if (!_controls) {
      if (ok) {
        if (!repeat) _togglePlay();
      } else if (left || right) {
        setState(() => _onButtons = false);
        _scrub(left ? -1 : 1, repeat: repeat);
      } else {
        setState(() => _onButtons = down);
        _showControls();
      }
      return KeyEventResult.handled;
    }

    _showControls();
    if (!_onButtons) {
      if (left || right) {
        _scrub(left ? -1 : 1, repeat: repeat);
      } else if (ok && !repeat) {
        _scrubTo != null ? _commitScrub() : _togglePlay();
      } else if (down) {
        if (_scrubTo != null) _commitScrub();
        setState(() => _onButtons = true);
      }
    } else {
      final i = _btn.index;
      if (left && i > 0) {
        setState(() => _btn = _Btn.values[i - 1]);
      } else if (right && i < _Btn.values.length - 1) {
        setState(() => _btn = _Btn.values[i + 1]);
      } else if (up) {
        setState(() => _onButtons = false);
      } else if (ok && !repeat) {
        _activate(_btn);
      }
    }
    return KeyEventResult.handled;
  }

  // ---------------------------------------------------------------- subtitles

  /// If the user picked a language before, quietly load the best-rated one.
  Future<void> _autoLoadSubtitles() async {
    final lang = await SubtitleService.preferredLanguage();
    if (lang == null || widget.imdb.isEmpty) return;
    try {
      final all = await SubtitleService.list(widget.imdb);
      final best = all.where((x) => x.language == lang).firstOrNull;
      if (best != null && mounted && _subLabel == null) {
        await _applyOnline(best, remember: false, quiet: true);
      }
    } catch (_) {
      // Auto-load is best effort; the user can still pick manually.
    }
  }

  Future<void> _applyOnline(
    OnlineSubtitle sub, {
    bool remember = true,
    bool quiet = false,
  }) async {
    try {
      if (!quiet) _toast('Loading ${sub.language} subtitles…');
      final text = await SubtitleService.download(sub);
      await _player.setSubtitleTrack(
        SubtitleTrack.data(text, title: sub.language, language: sub.language),
      );
      if (remember) await SubtitleService.setPreferredLanguage(sub.language);
      if (mounted) setState(() => _subLabel = sub.language);
    } catch (e) {
      if (!quiet) _toast('$e');
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
      );
  }

  Future<void> _openTracks() async {
    if (_panelOpen) return;
    final tracks = _player.state.tracks;
    final audio = tracks.audio
        .where((t) => t.id != 'no' && t.id != 'auto')
        .toList();
    final embedded = tracks.subtitle
        .where((t) => t.id != 'no' && t.id != 'auto')
        .toList();
    final preferred = await SubtitleService.preferredLanguage();
    if (!mounted) return;

    _panelOpen = true;
    _hideTimer?.cancel();
    final picked = await showTracksPanel(
      context,
      imdb: widget.imdb,
      audio: audio,
      currentAudioId: _player.state.track.audio.id,
      embedded: embedded,
      currentSubtitle: _subLabel,
      preferredLanguage: preferred,
    );
    _panelOpen = false;
    if (!mounted) return;
    switch (picked) {
      case PickAudio(:final track):
        await _player.setAudioTrack(track);
      case PickSubtitleOff():
        await _player.setSubtitleTrack(SubtitleTrack.no());
        await SubtitleService.setPreferredLanguage(null);
        setState(() => _subLabel = null);
      case PickEmbeddedSubtitle(:final track):
        await _player.setSubtitleTrack(track);
        setState(() => _subLabel = track.title ?? track.language);
      case PickOnlineSubtitle(:final sub):
        await _applyOnline(sub);
      case null:
        break;
    }
    _focus.requestFocus();
    _showControls();
  }

  // ----------------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final showUi = _controls || !_playing;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _controls ? _hideControls() : _showControls(),
          onDoubleTapDown: _tv
              ? null
              : (d) {
                  final w = MediaQuery.sizeOf(context).width;
                  _seekBy(d.localPosition.dx < w / 2 ? -10 : 10);
                },
          onDoubleTap: _tv ? null : () {},
          child: Stack(
            fit: StackFit.expand,
            children: [
              Video(
                controller: _controller,
                controls: NoVideoControls,
                subtitleViewConfiguration: SubtitleViewConfiguration(
                  style: TextStyle(
                    fontSize: _tv ? 40 : 30,
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                    shadows: const [
                      Shadow(blurRadius: 6),
                      Shadow(blurRadius: 2, offset: Offset(1, 1)),
                    ],
                  ),
                  // Lift subtitles above the controls when they're showing.
                  padding: EdgeInsets.fromLTRB(
                    48,
                    0,
                    48,
                    showUi && _started ? (_tv ? 170 : 120) : 40,
                  ),
                ),
              ),
              if (!_started) _startingScreen(_status),
              if (_started && _buffering && _scrubTo == null)
                const Center(
                  child: SizedBox(
                    width: 64,
                    height: 64,
                    child: CircularProgressIndicator(strokeWidth: 5),
                  ),
                ),
              if (_flash != null) _seekFlash(_flash!),
              IgnorePointer(
                ignoring: !showUi || !_started,
                child: AnimatedOpacity(
                  opacity: showUi && _started ? 1 : 0,
                  duration: const Duration(milliseconds: 250),
                  child: _overlay(),
                ),
              ),
              // Back is always reachable on phones, even before playback starts.
              if (!_tv && !_started)
                SafeArea(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: IconButton(
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _overlay() {
    final s = _status;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Top and bottom shading so white text reads on any frame.
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0, 0.22, 0.6, 1],
              colors: [
                Color(0xCC000000),
                Color(0x00000000),
                Color(0x00000000),
                Color(0xE6000000),
              ],
            ),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: _tv ? 48 : 16,
              vertical: _tv ? 28 : 8,
            ),
            child: Column(
              children: [
                _topBar(s),
                const Spacer(),
                if (!_tv) _phoneCenter(),
                if (!_tv) const Spacer(),
                _timeline(s),
                SizedBox(height: _tv ? 18 : 4),
                if (_tv) _tvButtons(),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _topBar(TorrentStatus? s) {
    return Row(
      children: [
        if (_tv)
          const Padding(
            padding: EdgeInsets.only(right: 14),
            child: Icon(Icons.arrow_back, size: 26, color: Colors.white70),
          )
        else
          IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.pop(context),
          ),
        Expanded(
          child: Text(
            widget.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: _tv ? 24 : 18,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (s != null && !s.finished)
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Text(
              '↓ ${formatBytes(s.downRate)}/s · ${s.peers} peers · ${(s.progress * 100).toStringAsFixed(0)}% downloaded',
              style: const TextStyle(fontSize: 12, color: Colors.white60),
            ),
          ),
        if (!_tv)
          IconButton(
            tooltip: 'Audio & Subtitles',
            icon: Icon(
              _subLabel == null
                  ? Icons.closed_caption_off_outlined
                  : Icons.closed_caption,
            ),
            onPressed: _openTracks,
          ),
      ],
    );
  }

  /// Phone: big rewind / play / forward buttons in the middle.
  Widget _phoneCenter() {
    Widget round(IconData icon, double size, VoidCallback onTap) => IconButton(
      iconSize: size,
      color: Colors.white,
      onPressed: () {
        onTap();
        _showControls();
      },
      icon: Icon(icon),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        round(Icons.replay_10, 44, () => _seekBy(-10)),
        const SizedBox(width: 48),
        round(
          _playing ? Icons.pause_circle_filled : Icons.play_circle_filled,
          76,
          _player.playOrPause,
        ),
        const SizedBox(width: 48),
        round(Icons.forward_10, 44, () => _seekBy(10)),
      ],
    );
  }

  /// Seek bar: watched (accent) over downloaded (grey) over the track, with a
  /// thumb and, while scrubbing, a time bubble above the target.
  Widget _timeline(TorrentStatus? s) {
    final primary = Theme.of(context).colorScheme.primary;
    final shown = _scrubTo ?? _pos;
    final total = _dur.inMilliseconds;
    final frac = total > 0
        ? (shown.inMilliseconds / total).clamp(0.0, 1.0)
        : 0.0;
    final watched = total > 0
        ? (_pos.inMilliseconds / total).clamp(0.0, 1.0)
        : 0.0;
    final dl = (s?.progress ?? 1).clamp(0.0, 1.0);
    final focused = _tv && !_onButtons;
    final barH = focused ? 6.0 : 4.0;
    final thumb = focused ? 20.0 : 14.0;
    final remaining = _dur - shown;

    return Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) {
              final w = c.maxWidth;
              void seekTo(double dx) {
                if (total <= 0) return;
                setState(
                  () => _scrubTo = Duration(
                    milliseconds: (dx / w).clamp(0.0, 1.0) * total ~/ 1,
                  ),
                );
                _showControls();
              }

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => seekTo(d.localPosition.dx),
                onTapUp: (_) => _commitScrub(),
                onHorizontalDragUpdate: (d) => seekTo(d.localPosition.dx),
                onHorizontalDragEnd: (_) => _commitScrub(),
                child: SizedBox(
                  height: 56,
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.centerLeft,
                    children: [
                      _bar(w, barH, Colors.white24),
                      _bar(w * dl, barH, Colors.white38),
                      _bar(w * watched, barH, primary),
                      if (_scrubTo != null)
                        _bar(w * frac, barH, primary.withValues(alpha: 0.5)),
                      Positioned(
                        left: w * frac - thumb / 2,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 120),
                          width: thumb,
                          height: thumb,
                          decoration: BoxDecoration(
                            color: primary,
                            shape: BoxShape.circle,
                            border: focused
                                ? Border.all(color: Colors.white, width: 3)
                                : null,
                          ),
                        ),
                      ),
                      if (_scrubTo != null)
                        Positioned(
                          left: (w * frac - 45).clamp(0.0, w - 90),
                          bottom: 40,
                          child: Container(
                            width: 90,
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.black87,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Text(
                              _fmt(_scrubTo!),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(width: 18),
        Text(
          _dur > Duration.zero ? _fmt(remaining) : '--:--',
          style: TextStyle(fontSize: _tv ? 18 : 14),
        ),
      ],
    );
  }

  Widget _bar(double width, double h, Color color) => AnimatedContainer(
    duration: const Duration(milliseconds: 120),
    width: width < 0 ? 0 : width,
    height: h,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(h),
    ),
  );

  /// TV button row. Focus is drawn by us (not Flutter focus) so the D-pad
  /// logic stays in one place.
  Widget _tvButtons() {
    Widget b(_Btn id, IconData icon, String label) {
      final focused = _onButtons && _btn == id;
      return Padding(
        padding: const EdgeInsets.only(right: 14),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: focused ? Colors.white : Colors.white10,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                color: focused ? Colors.black : Colors.white,
                size: 26,
              ),
              // Labels only on the focused button, to keep the row quiet.
              AnimatedSize(
                duration: const Duration(milliseconds: 150),
                child: focused
                    ? Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: Text(
                          label,
                          style: const TextStyle(
                            color: Colors.black,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        b(
          _Btn.playPause,
          _playing ? Icons.pause : Icons.play_arrow,
          _playing ? 'Pause' : 'Play',
        ),
        b(_Btn.back10, Icons.replay_10, 'Back 10s'),
        b(_Btn.fwd10, Icons.forward_10, 'Forward 10s'),
        b(
          _Btn.tracks,
          _subLabel == null
              ? Icons.closed_caption_off_outlined
              : Icons.closed_caption,
          'Audio & Subtitles',
        ),
        const Spacer(),
        if (_subLabel != null)
          Text(
            'Subtitles: $_subLabel',
            style: const TextStyle(fontSize: 13, color: Colors.white60),
          ),
      ],
    );
  }

  Widget _seekFlash(int seconds) {
    final back = seconds < 0;
    return IgnorePointer(
      child: Align(
        alignment: back ? const Alignment(-0.6, 0) : const Alignment(0.6, 0),
        child: Container(
          width: 120,
          height: 120,
          decoration: const BoxDecoration(
            color: Colors.black45,
            shape: BoxShape.circle,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(back ? Icons.fast_rewind : Icons.fast_forward, size: 36),
              Text(
                '${seconds.abs()}s',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Before the first frame: title, spinner and torrent progress.
  Widget _startingScreen(TorrentStatus? s) {
    final primary = Theme.of(context).colorScheme.primary;
    final needed = s?.startNeeded ?? 0;
    final ready = s?.startReady ?? 0;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: _tv ? 30 : 22,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 28),
            SizedBox(
              width: 56,
              height: 56,
              child: CircularProgressIndicator(
                strokeWidth: 5,
                color: primary,
                value: needed > 0 ? (ready / needed).clamp(0.0, 1.0) : null,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              s == null || s.peers == 0
                  ? 'Connecting to peers…'
                  : 'Getting the start of the movie ready…',
              style: const TextStyle(fontSize: 16),
            ),
            if (s != null) ...[
              const SizedBox(height: 8),
              Text(
                '${formatBytes(s.downRate)}/s · ${s.peers} peers · ${(s.progress * 100).toStringAsFixed(1)}% downloaded',
                style: const TextStyle(fontSize: 13, color: Colors.white60),
              ),
            ],
            const SizedBox(height: 24),
            Text(
              _tv ? 'Press Back to cancel' : '',
              style: const TextStyle(fontSize: 12, color: Colors.white38),
            ),
          ],
        ),
      ),
    );
  }

  String _fmt(Duration d) {
    if (d.isNegative) d = Duration.zero;
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
