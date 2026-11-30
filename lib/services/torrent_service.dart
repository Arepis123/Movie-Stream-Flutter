import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'dart_engine.dart';

import 'yts_api.dart';

enum TorrentMode { stream, download }

class TorrentStatus {
  final String hash;
  final String title;
  final String? poster;
  final String? quality;
  final String imdb;
  final TorrentMode mode;
  final int size;
  final int done;
  final double progress;
  final int downRate;
  final int upRate;
  final int peers;
  final int seeds;
  final String state;
  final bool paused;
  final bool finished;
  final String url;
  final String path;

  /// iOS engine only: pieces needed before playback can start, and how many are ready.
  final int? startNeeded;
  final int? startReady;

  TorrentStatus.fromMap(Map m)
    : hash = m['hash'],
      title = m['title'] ?? '',
      poster = (m['poster'] as String?)?.isEmpty == true ? null : m['poster'],
      quality = m['quality'],
      imdb = m['imdb'] ?? '',
      mode = m['mode'] == 'download'
          ? TorrentMode.download
          : TorrentMode.stream,
      size = (m['size'] as num).toInt(),
      done = (m['done'] as num).toInt(),
      progress = (m['progress'] as num).toDouble(),
      downRate = (m['downRate'] as num).toInt(),
      upRate = (m['upRate'] as num).toInt(),
      peers = (m['peers'] as num).toInt(),
      seeds = (m['seeds'] as num).toInt(),
      state = m['state'] ?? '',
      paused = m['paused'] == true,
      finished = m['finished'] == true,
      url = m['url'],
      path = m['path'],
      startNeeded = (m['startNeeded'] as num?)?.toInt(),
      startReady = (m['startReady'] as num?)?.toInt();
}

/// Torrent engine facade. Android: native libtorrent via the "torrent" method
/// channel (android/.../TorrentEngine.kt). iOS: pure-Dart engine (dart_engine.dart).
class TorrentService {
  static const _ch = MethodChannel('torrent');
  static final bool _dart = Platform.isIOS;
  static DartTorrentEngine get _engine => DartTorrentEngine.instance;

  /// True on Android TV / Google TV (set once at startup in main()).
  static bool isTv = false;

  static Future<void> detectTv() async {
    if (_dart) {
      unawaited(_engine.init()); // restore saved downloads in the background
      return;
    }
    try {
      isTv = await _ch.invokeMethod<bool>('isTv') ?? false;
    } catch (_) {
      isTv = false;
    }
  }

  /// Fetches metadata and starts the torrent. Returns a local http:// URL the
  /// player can open immediately (it buffers as pieces arrive).
  static Future<String> start({
    required Movie movie,
    required YtsTorrent torrent,
    required TorrentMode mode,
  }) async {
    final args = {
      'magnet': torrent.magnet(movie.title),
      'hash': torrent.hash,
      'title': '${movie.title} (${movie.year})',
      'poster': movie.poster,
      'quality': torrent.quality,
      'imdb': movie.imdb,
      'mode': mode.name,
    };
    if (_dart) {
      return _engine.start(
        magnet: args['magnet']!,
        hash: args['hash']!,
        title: args['title']!,
        poster: args['poster'],
        quality: args['quality'],
        imdb: args['imdb']!,
        mode: args['mode']!,
      );
    }
    return (await _ch.invokeMethod<String>('start', args))!;
  }

  static Future<TorrentStatus?> status(String hash) async {
    final m = _dart
        ? _engine.status(hash)
        : await _ch.invokeMethod<Map>('status', {'hash': hash});
    return m == null ? null : TorrentStatus.fromMap(m);
  }

  static Future<List<TorrentStatus>> list() async {
    if (_dart) {
      await _engine.init();
      return _engine.list().map(TorrentStatus.fromMap).toList();
    }
    final l = await _ch.invokeMethod<List>('list') ?? const [];
    return l.map((m) => TorrentStatus.fromMap(m as Map)).toList();
  }

  static Future<void> pause(String hash) =>
      _dart ? _engine.pause(hash) : _ch.invokeMethod('pause', {'hash': hash});
  static Future<void> resume(String hash) =>
      _dart ? _engine.resume(hash) : _ch.invokeMethod('resume', {'hash': hash});
  static Future<void> stop(String hash, {bool deleteFiles = true}) => _dart
      ? _engine.stop(hash, deleteFiles: deleteFiles)
      : _ch.invokeMethod('stop', {'hash': hash, 'deleteFiles': deleteFiles});
  static Future<void> stopAllStreams() =>
      _dart ? _engine.stopAllStreams() : _ch.invokeMethod('stopAllStreams');
}

String formatBytes(num b) {
  if (b < 1024) return '${b.toInt()} B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
  if (b < 1024 * 1024 * 1024)
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}
