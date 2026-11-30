import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class YtsTorrent {
  final String hash;
  final String quality; // 720p, 1080p, 2160p, 3D
  final String type; // web, bluray
  final String size;
  final int sizeBytes;
  final int seeds;
  final int peers;
  final String? codec;

  YtsTorrent.fromJson(Map<String, dynamic> j)
    : hash = (j['hash'] as String).toLowerCase(),
      quality = j['quality'] ?? '',
      type = j['type'] ?? '',
      size = j['size'] ?? '',
      sizeBytes = (j['size_bytes'] as num?)?.toInt() ?? 0,
      seeds = (j['seeds'] as num?)?.toInt() ?? 0,
      peers = (j['peers'] as num?)?.toInt() ?? 0,
      codec = j['video_codec'];

  String get label =>
      '$quality ${type.isEmpty ? '' : '· $type'}${codec == null ? '' : ' · $codec'}';

  String magnet(String title) {
    final tr = YtsApi.trackers
        .map((t) => '&tr=${Uri.encodeComponent(t)}')
        .join();
    return 'magnet:?xt=urn:btih:$hash&dn=${Uri.encodeComponent(title)}$tr';
  }
}

class Movie {
  final int id;
  final String imdb; // e.g. tt0133093, used for subtitle lookup
  final String title;
  final int year;
  final double rating;
  final int runtime;
  final List<String> genres;
  final String summary;
  final String poster;
  final String largePoster;
  final String background;
  final String? trailer;
  final List<YtsTorrent> torrents;

  Movie.fromJson(Map<String, dynamic> j)
    : id = j['id'],
      imdb = j['imdb_code'] ?? '',
      title = j['title_english'] ?? j['title'] ?? '',
      year = (j['year'] as num?)?.toInt() ?? 0,
      rating = (j['rating'] as num?)?.toDouble() ?? 0,
      runtime = (j['runtime'] as num?)?.toInt() ?? 0,
      genres = List<String>.from(j['genres'] ?? const []),
      summary = (j['description_full'] as String?)?.isNotEmpty == true
          ? j['description_full']
          : (j['summary'] ?? j['synopsis'] ?? ''),
      poster = j['medium_cover_image'] ?? '',
      largePoster = j['large_cover_image'] ?? j['medium_cover_image'] ?? '',
      background =
          j['background_image_original'] ?? j['background_image'] ?? '',
      trailer = (j['yt_trailer_code'] as String?)?.isNotEmpty == true
          ? j['yt_trailer_code']
          : null,
      torrents = ((j['torrents'] as List?) ?? const [])
          .map((t) => YtsTorrent.fromJson(t))
          .toList();
}

class MoviePage {
  final List<Movie> movies;
  final int total;
  MoviePage(this.movies, this.total);
}

class YtsApi {
  // YTS's own API notice: "Base URL moving to https://movies-api.accel.li/api/v2/".
  // Not DNS-blocked by Malaysian ISPs (yts.gg / yts.mx are).
  static const defaultBaseUrl = 'https://movies-api.accel.li';
  static const _deadDomains = {'https://yts.mx', 'https://www.yts.mx'};
  static const _prefKey = 'yts_base_url';

  static const trackers = [
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://open.demonii.com:1337/announce',
    'udp://open.stealth.si:80/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://exodus.desync.com:6969/announce',
    'udp://tracker.openbittorrent.com:6969/announce',
    'udp://p4p.arenabg.com:1337/announce',
    'udp://tracker.dler.org:6969/announce',
  ];

  static Future<String> baseUrl() async {
    final p = await SharedPreferences.getInstance();
    final saved = p.getString(_prefKey);
    if (saved == null || _deadDomains.contains(saved)) return defaultBaseUrl;
    return saved;
  }

  static Future<void> setBaseUrl(String url) async {
    final p = await SharedPreferences.getInstance();
    var u = url.trim();
    if (!u.startsWith('http')) u = 'https://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    await p.setString(_prefKey, u);
  }

  static Future<Map<String, dynamic>> _get(
    String path,
    Map<String, String> q, {
    String? base,
  }) async {
    final uri = Uri.parse('${base ?? await baseUrl()}/api/v2/$path')
        .replace(queryParameters: q);
    final http.Response res;
    try {
      res = await http
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw Exception(
        "Couldn't reach ${uri.host} (no reply in 20s). It may be blocked by your "
        'internet provider: turn on your VPN or Private DNS, or try another domain.',
      );
    }
    if (res.statusCode != 200) {
      throw Exception('YTS returned HTTP ${res.statusCode}');
    }
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (body['status'] != 'ok')
      throw Exception(body['status_message'] ?? 'YTS error');
    return body['data'] as Map<String, dynamic>;
  }

  static Future<MoviePage> list({
    int page = 1,
    String query = '',
    String sortBy = 'date_added',
    String? genre,
    String? quality,
  }) async {
    final data = await _get('list_movies.json', {
      'limit': '30',
      'page': '$page',
      'sort_by': sortBy,
      if (query.isNotEmpty) 'query_term': query,
      'genre': ?genre,
      'quality': ?quality,
    });
    final movies = ((data['movies'] as List?) ?? const [])
        .map((m) => Movie.fromJson(m))
        .toList();
    return MoviePage(movies, (data['movie_count'] as num?)?.toInt() ?? 0);
  }

  static Future<Movie> details(int id) async {
    final data = await _get('movie_details.json', {
      'movie_id': '$id',
      'with_images': 'true',
    });
    return Movie.fromJson(data['movie']);
  }

  /// Used by Settings to test a mirror before saving it.
  static Future<int> ping(String base) async {
    final data = await _get('list_movies.json', {'limit': '1'}, base: base);
    return (data['movie_count'] as num?)?.toInt() ?? 0;
  }
}
