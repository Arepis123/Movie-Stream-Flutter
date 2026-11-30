import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class OnlineSubtitle {
  final String id;
  final String language;
  final int rating;
  final String uploader;
  final String slug; // e.g. the-matrix-1999-english-yify-119099

  OnlineSubtitle(this.id, this.language, this.rating, this.uploader, this.slug);
}

class SubtitleDownloadException implements Exception {
  final String message;
  SubtitleDownloadException(this.message);
  @override
  String toString() => message;
}

/// Subtitles from yifysubtitles.ch, looked up by IMDb id.
/// The site has no API; the movie page lists subtitles in a table, and each
/// subtitle is a zip at `/subtitle/<slug>.zip`.
class SubtitleService {
  static const defaultBaseUrl = 'https://yifysubtitles.ch';
  static const _baseKey = 'subs_base_url';
  static const _langKey = 'subs_lang';
  static const _headers = {
    'User-Agent': 'MovieStream/1.0 (personal Android app)',
  };

  static final _cache = <String, List<OnlineSubtitle>>{};

  static Future<String> baseUrl() async =>
      (await SharedPreferences.getInstance()).getString(_baseKey) ??
      defaultBaseUrl;

  static Future<void> setBaseUrl(String url) async {
    var u = url.trim();
    if (!u.startsWith('http')) u = 'https://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    await (await SharedPreferences.getInstance()).setString(_baseKey, u);
  }

  /// Last language the user picked; used to auto-load subtitles next time.
  static Future<String?> preferredLanguage() async =>
      (await SharedPreferences.getInstance()).getString(_langKey);

  static Future<void> setPreferredLanguage(String? lang) async {
    final p = await SharedPreferences.getInstance();
    lang == null ? await p.remove(_langKey) : await p.setString(_langKey, lang);
  }

  static final _row = RegExp(
    r'<tr data-id="(\d+)">.*?<td class="rating-cell">\s*<span class="label[^"]*">(-?\d+)</span>'
    r'.*?<span class="sub-lang">([^<]+)</span>'
    r'.*?href="/subtitles/([^"]+)"'
    r'.*?<td class="uploader-cell">(?:<a[^>]*>)?([^<]*)',
    dotAll: true,
  );

  /// All subtitles for a movie, best rated first within each language.
  static Future<List<OnlineSubtitle>> list(String imdb) async {
    if (imdb.isEmpty) return const [];
    if (_cache.containsKey(imdb)) return _cache[imdb]!;
    final base = await baseUrl();
    final res = await http
        .get(Uri.parse('$base/movie-imdb/$imdb'), headers: _headers)
        .timeout(const Duration(seconds: 20));
    if (res.statusCode == 404) return const [];
    if (res.statusCode != 200) {
      throw SubtitleDownloadException(
        'Subtitle site returned HTTP ${res.statusCode}',
      );
    }
    final html = utf8.decode(res.bodyBytes, allowMalformed: true);
    final subs =
        _row
            .allMatches(html)
            .map(
              (m) => OnlineSubtitle(
                m.group(1)!,
                _unescape(m.group(3)!.trim()),
                int.tryParse(m.group(2)!) ?? 0,
                _unescape(m.group(5)!.trim()),
                m.group(4)!,
              ),
            )
            .toList()
          ..sort((a, b) {
            final l = a.language.compareTo(b.language);
            return l != 0 ? l : b.rating.compareTo(a.rating);
          });
    _cache[imdb] = subs;
    return subs;
  }

  /// Downloads the zip and returns the subtitle text (SRT/ASS/VTT).
  static Future<String> download(OnlineSubtitle sub) async {
    final base = await baseUrl();
    final res = await http
        .get(Uri.parse('$base/subtitle/${sub.slug}.zip'), headers: _headers)
        .timeout(const Duration(seconds: 30));
    if (res.statusCode == 403) {
      throw SubtitleDownloadException(
        'The subtitle site blocked the download (HTTP 403). Try another version of the subtitle.',
      );
    }
    if (res.statusCode != 200) {
      throw SubtitleDownloadException(
        'Subtitle download failed (HTTP ${res.statusCode})',
      );
    }
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(res.bodyBytes);
    } catch (_) {
      throw SubtitleDownloadException(
        'The subtitle site did not return a zip file.',
      );
    }
    const exts = ['.srt', '.ass', '.ssa', '.vtt'];
    final file = zip.files
        .where((f) => f.isFile)
        .firstWhere(
          (f) => exts.any((e) => f.name.toLowerCase().endsWith(e)),
          orElse: () => throw SubtitleDownloadException(
            'No subtitle file inside the zip.',
          ),
        );
    return decodeText(file.content as List<int>);
  }

  /// Subtitles come in mixed encodings: try UTF-8, fall back to Latin-1 (Windows-1252-ish).
  static String decodeText(List<int> bytes) {
    var start = 0;
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF)
      start = 3;
    final body = bytes.sublist(start);
    try {
      return utf8.decode(body);
    } catch (_) {
      return latin1.decode(body, allowInvalid: true);
    }
  }

  static String _unescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&#039;', "'")
      .replaceAll('&quot;', '"')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
}
