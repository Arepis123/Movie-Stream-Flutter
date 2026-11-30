import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../services/subtitles.dart';
import '../widgets/tv_focus.dart';

/// Result of the Audio & Subtitles panel.
sealed class TrackChoice {}

class PickAudio extends TrackChoice {
  final AudioTrack track;
  PickAudio(this.track);
}

class PickSubtitleOff extends TrackChoice {}

class PickEmbeddedSubtitle extends TrackChoice {
  final SubtitleTrack track;
  PickEmbeddedSubtitle(this.track);
}

class PickOnlineSubtitle extends TrackChoice {
  final OnlineSubtitle sub;
  PickOnlineSubtitle(this.sub);
}

Future<TrackChoice?> showTracksPanel(
  BuildContext context, {
  required String imdb,
  required List<AudioTrack> audio,
  required String? currentAudioId,
  required List<SubtitleTrack> embedded,
  required String? currentSubtitle,
  required String? preferredLanguage,
}) {
  return showGeneralDialog<TrackChoice>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: 0.85),
    transitionDuration: const Duration(milliseconds: 180),
    transitionBuilder: (_, a, _, child) =>
        FadeTransition(opacity: a, child: child),
    pageBuilder: (_, _, _) => _TracksPanel(
      imdb: imdb,
      audio: audio,
      currentAudioId: currentAudioId,
      embedded: embedded,
      currentSubtitle: currentSubtitle,
      preferredLanguage: preferredLanguage,
    ),
  );
}

/// Full-screen "Audio & Subtitles" picker: audio on the left, subtitles on
/// the right (Off, tracks inside the file, then yifysubtitles.ch by language).
class _TracksPanel extends StatefulWidget {
  final String imdb;
  final List<AudioTrack> audio;
  final String? currentAudioId;
  final List<SubtitleTrack> embedded;
  final String? currentSubtitle;
  final String? preferredLanguage;

  const _TracksPanel({
    required this.imdb,
    required this.audio,
    required this.currentAudioId,
    required this.embedded,
    required this.currentSubtitle,
    required this.preferredLanguage,
  });

  @override
  State<_TracksPanel> createState() => _TracksPanelState();
}

class _TracksPanelState extends State<_TracksPanel> {
  List<OnlineSubtitle>? _online;
  String? _error;
  String? _expanded; // language whose other versions are listed

  @override
  void initState() {
    super.initState();
    if (widget.imdb.isEmpty) {
      _online = const [];
    } else {
      SubtitleService.list(widget.imdb).then(
        (l) => mounted ? setState(() => _online = l) : null,
        onError: (e) => mounted ? setState(() => _error = '$e') : null,
      );
    }
  }

  void _pick(TrackChoice c) => Navigator.pop(context, c);

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(56, 36, 56, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    'Audio & Subtitles',
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: _audioColumn()),
                    const SizedBox(width: 48),
                    Expanded(flex: 3, child: _subtitleColumn()),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _heading(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 10, left: 4),
    child: Text(
      t.toUpperCase(),
      style: TextStyle(
        fontSize: 13,
        letterSpacing: 1.5,
        fontWeight: FontWeight.bold,
        color: Colors.white.withValues(alpha: 0.6),
      ),
    ),
  );

  Widget _audioColumn() {
    final tracks = widget.audio;
    return FocusTraversalGroup(
      child: ListView(
        children: [
          _heading('Audio'),
          if (tracks.isEmpty)
            const _Item(label: 'Original', selected: true)
          else
            for (final t in tracks)
              _Item(
                label: t.title ?? _langName(t.language) ?? 'Track ${t.id}',
                detail: t.title != null ? _langName(t.language) : null,
                selected: t.id == widget.currentAudioId,
                onTap: () => _pick(PickAudio(t)),
              ),
        ],
      ),
    );
  }

  Widget _subtitleColumn() {
    final byLang = <String, List<OnlineSubtitle>>{};
    for (final s in _online ?? const <OnlineSubtitle>[]) {
      byLang.putIfAbsent(s.language, () => []).add(s);
    }
    final pref = widget.preferredLanguage;
    final langs = byLang.keys.toList()
      ..sort((a, b) {
        int rank(String l) => l == pref
            ? 0
            : l == 'English'
            ? 1
            : l == 'Malay'
            ? 2
            : 3;
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : a.compareTo(b);
      });
    final cur = widget.currentSubtitle;

    return FocusTraversalGroup(
      child: ListView(
        children: [
          _heading('Subtitles'),
          _Item(
            label: 'Off',
            selected: cur == null,
            autofocus: true,
            onTap: () => _pick(PickSubtitleOff()),
          ),
          for (final t in widget.embedded)
            _Item(
              label: t.title ?? _langName(t.language) ?? 'Track ${t.id}',
              detail: 'In video file',
              selected: cur != null && cur == (t.title ?? t.language),
              onTap: () => _pick(PickEmbeddedSubtitle(t)),
            ),
          const SizedBox(height: 12),
          _heading('Online · yifysubtitles.ch'),
          if (_error != null)
            _Item(label: 'Could not load online subtitles', detail: _error)
          else if (_online == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (langs.isEmpty)
            const _Item(label: 'None found for this movie')
          else
            for (final lang in langs) ...[
              Row(
                children: [
                  Expanded(
                    child: _Item(
                      label: lang,
                      detail:
                          '★${byLang[lang]!.first.rating} · ${byLang[lang]!.first.uploader}',
                      selected: cur == lang,
                      onTap: () =>
                          _pick(PickOnlineSubtitle(byLang[lang]!.first)),
                    ),
                  ),
                  if (byLang[lang]!.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(left: 8, bottom: 6),
                      child: TvFocusable(
                        radius: 8,
                        onTap: () => setState(
                          () => _expanded = _expanded == lang ? null : lang,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${byLang[lang]!.length} versions',
                                style: const TextStyle(fontSize: 13),
                              ),
                              Icon(
                                _expanded == lang
                                    ? Icons.expand_less
                                    : Icons.expand_more,
                                size: 20,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (_expanded == lang)
                for (final s in byLang[lang]!.skip(1))
                  Padding(
                    padding: const EdgeInsets.only(left: 28),
                    child: _Item(
                      label: '★${s.rating} · ${s.uploader}',
                      detail: s.slug,
                      dense: true,
                      onTap: () => _pick(PickOnlineSubtitle(s)),
                    ),
                  ),
            ],
        ],
      ),
    );
  }

  static String? _langName(String? code) {
    if (code == null || code.isEmpty || code == 'und') return null;
    const names = {
      'en': 'English',
      'eng': 'English',
      'ms': 'Malay',
      'may': 'Malay',
      'msa': 'Malay',
      'id': 'Indonesian',
      'ind': 'Indonesian',
      'ja': 'Japanese',
      'jpn': 'Japanese',
      'ko': 'Korean',
      'kor': 'Korean',
      'zh': 'Chinese',
      'chi': 'Chinese',
      'zho': 'Chinese',
      'hi': 'Hindi',
      'hin': 'Hindi',
      'ta': 'Tamil',
      'tam': 'Tamil',
      'fr': 'French',
      'fre': 'French',
      'fra': 'French',
      'es': 'Spanish',
      'spa': 'Spanish',
      'de': 'German',
      'ger': 'German',
      'deu': 'German',
    };
    return names[code.toLowerCase()] ?? code;
  }
}

/// One row: check mark when selected, white ring when focused.
class _Item extends StatelessWidget {
  final String label;
  final String? detail;
  final bool selected;
  final bool autofocus;
  final bool dense;
  final VoidCallback? onTap;

  const _Item({
    required this.label,
    this.detail,
    this.selected = false,
    this.autofocus = false,
    this.dense = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final row = Padding(
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: dense ? 8 : 10),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: selected ? Icon(Icons.check, color: primary) : null,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: dense ? 14 : 17,
                    fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                    color: selected ? Colors.white : Colors.white70,
                  ),
                ),
                if (detail != null)
                  Text(
                    detail!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white38),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: onTap == null
          ? row
          : TvFocusable(
              radius: 8,
              scale: 1.02,
              autofocus: autofocus,
              onTap: onTap,
              child: row,
            ),
    );
  }
}
