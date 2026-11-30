import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:b_encode_decode/b_encode_decode.dart' as bencode;
import 'package:dtorrent_task_v2/dtorrent_task_v2.dart';
import 'package:path_provider/path_provider.dart';

import 'yts_api.dart';

/// Pure-Dart torrent engine used on iOS (Android uses native libtorrent; see
/// TorrentEngine.kt). Exposes the same operations and status map shape as the
/// Android method channel, so the UI does not care which one is running.
///
/// Playback goes through a tiny HTTP server on 127.0.0.1 that reads the video
/// file from disk and waits for pieces that aren't downloaded yet, bumping
/// their priority so the player gets them first.
class DartTorrentEngine {
  DartTorrentEngine._();
  static final instance = DartTorrentEngine._();

  static const _videoExt = {'mp4', 'mkv', 'avi', 'webm', 'm4v', 'mov'};
  static const _readahead = 12; // pieces prioritized ahead of the read position
  static const _startPieces = 4; // head pieces needed before playback starts

  final _jobs = <String, _Job>{};
  final _pending = <String>{};
  HttpServer? _server;
  Future<void>? _initFuture;
  late Directory _streamRoot;
  late Directory _downloadRoot;

  Future<void> init() => _initFuture ??= _init();

  Future<void> _init() async {
    final docs = await getApplicationDocumentsDirectory();
    final tmp = await getTemporaryDirectory();
    _streamRoot = Directory('${tmp.path}/stream');
    _downloadRoot = Directory('${docs.path}/downloads');
    if (await _streamRoot.exists()) await _streamRoot.delete(recursive: true);
    await _downloadRoot.create(recursive: true);

    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
    await _restoreDownloads();
  }

  Future<void> _restoreDownloads() async {
    await for (final dir in _downloadRoot.list()) {
      if (dir is! Directory) continue;
      try {
        final meta = jsonDecode(
          await File('${dir.path}/meta.json').readAsString(),
        ) as Map;
        final info = await File('${dir.path}/info.bin').readAsBytes();
        await _addJob(
          hash: meta['hash'],
          title: meta['title'],
          poster: meta['poster'],
          quality: meta['quality'],
          imdb: meta['imdb'] ?? '',
          mode: 'download',
          dir: dir,
          infoBytes: info,
          paused: meta['paused'] == true,
        );
      } catch (_) {
        // Broken folder: ignore rather than crash startup.
      }
    }
  }

  // ------------------------------------------------------------------ API

  Future<String> start({
    required String magnet,
    required String hash,
    required String title,
    String? poster,
    String? quality,
    required String imdb,
    required String mode,
  }) async {
    await init();
    final key = hash.toLowerCase();
    final existing = _jobs[key];
    if (existing != null) {
      if (mode == 'download' && existing.mode == 'stream') {
        await stop(key, deleteFiles: true);
      } else {
        existing.task.resume();
        return _urlFor(existing);
      }
    }
    if (!_pending.add(key)) throw StateError('Already fetching this torrent');
    try {
      final info = await _fetchMetadata(magnet);
      final dir = Directory(
        '${(mode == 'download' ? _downloadRoot : _streamRoot).path}/$key',
      );
      await dir.create(recursive: true);
      if (mode == 'download') {
        await File('${dir.path}/info.bin').writeAsBytes(info);
        await _writeMeta(dir, key, title, poster, quality, imdb, false);
      }
      final job = await _addJob(
        hash: key,
        title: title,
        poster: poster,
        quality: quality,
        imdb: imdb,
        mode: mode,
        dir: dir,
        infoBytes: info,
        paused: false,
      );
      return _urlFor(job);
    } finally {
      _pending.remove(key);
    }
  }

  Map<String, dynamic>? status(String hash) {
    final j = _jobs[hash.toLowerCase()];
    return j == null ? null : _status(j);
  }

  List<Map<String, dynamic>> list() => _jobs.values.map(_status).toList();

  Future<void> pause(String hash) async {
    final j = _jobs[hash];
    if (j == null) return;
    j.task.pause();
    j.paused = true;
    if (j.mode == 'download') {
      await _writeMeta(
        j.dir,
        j.hash,
        j.title,
        j.poster,
        j.quality,
        j.imdb,
        true,
      );
    }
  }

  Future<void> resume(String hash) async {
    final j = _jobs[hash];
    if (j == null) return;
    j.task.resume();
    j.paused = false;
    if (j.mode == 'download') {
      await _writeMeta(
        j.dir,
        j.hash,
        j.title,
        j.poster,
        j.quality,
        j.imdb,
        false,
      );
    }
  }

  Future<void> stop(String hash, {required bool deleteFiles}) async {
    final j = _jobs.remove(hash.toLowerCase());
    if (j == null) return;
    try {
      await j.task.stop();
      await j.task.dispose();
    } catch (_) {}
    if (deleteFiles) {
      try {
        await j.dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  Future<void> stopAllStreams() async {
    for (final j in _jobs.values.where((j) => j.mode == 'stream').toList()) {
      await stop(j.hash, deleteFiles: true);
    }
  }

  // ------------------------------------------------------------ internals

  /// Fetches the torrent's info dictionary from peers (magnet → metadata).
  Future<Uint8List> _fetchMetadata(String magnet) async {
    final dl = MetadataDownloader.fromMagnet(magnet);
    final listener = dl.createListener();
    final done = Completer<Uint8List>();
    listener
      ..on<MetaDataDownloadComplete>((e) {
        if (!done.isCompleted) done.complete(Uint8List.fromList(e.data));
      })
      ..on<MetaDataDownloadFailed>((e) {
        if (!done.isCompleted) done.completeError(StateError(e.error));
      });
    unawaited(dl.startDownload());
    try {
      return await done.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () => throw TimeoutException(
          'No peers found for this torrent (metadata timeout)',
        ),
      );
    } finally {
      listener.dispose();
      unawaited(dl.stop());
    }
  }

  Future<_Job> _addJob({
    required String hash,
    required String title,
    String? poster,
    String? quality,
    required String imdb,
    required String mode,
    required Directory dir,
    required Uint8List infoBytes,
    required bool paused,
  }) async {
    // Wrap the raw info dict in a .torrent and parse the bytes, so the info
    // hash is computed from the original bytes. (parseFromMap re-encodes the
    // decoded dict, which changes the bytes and therefore the hash.)
    final torrentBytes =
        (BytesBuilder()
              ..add('d13:announce-list'.codeUnits)
              ..add(
                bencode.encode([
                  for (final t in YtsApi.trackers) [t],
                ]),
              )
              ..add('4:info'.codeUnits)
              ..add(infoBytes)
              ..add('e'.codeUnits))
            .toBytes();
    final model = TorrentParser.parseBytes(torrentBytes);
    if (model.infoHash.toLowerCase() != hash.toLowerCase()) {
      throw StateError(
        'Torrent metadata does not match ${hash.substring(0, 8)}…',
      );
    }

    // Largest video file (YTS torrents also contain a .jpg and .txt).
    var best = 0;
    var bestScore = -1;
    for (var i = 0; i < model.files.length; i++) {
      final f = model.files[i];
      final ext = f.name.split('.').last.toLowerCase();
      final score = _videoExt.contains(ext) ? f.length : f.length ~/ 1000;
      if (score > bestScore) {
        best = i;
        bestScore = score;
      }
    }

    final task = mode == 'stream'
        ? TorrentTask.newTask(
            model,
            dir.path,
            true,
            null,
            null,
            SequentialConfig.forVideoStreaming(),
          )
        : TorrentTask.newTask(model, dir.path);
    final job = _Job(
      hash,
      title,
      poster,
      quality,
      imdb,
      mode,
      dir,
      model,
      best,
      task,
    );
    _jobs[hash] = job;

    await task.start();
    task.applySelectedFiles([best]);
    if (paused) {
      task.pause();
      job.paused = true;
    }
    if (mode == 'stream') _prime(job);
    return job;
  }

  /// Players read the head and often the tail (MP4 moov atom / MKV cues)
  /// before playing, so both are wanted up front until downloaded.
  void _prime(_Job j) {
    final first = j.firstPiece;
    final last = j.lastPiece;
    j.bootPieces
      ..clear()
      ..addAll({
        for (var i = first; i <= last && i < first + _startPieces; i++) i,
        last,
        if (last - 1 > first) last - 1,
      });
    _updatePriority(j);
  }

  /// The library's setPriorityPieces *replaces* the set, and treats its
  /// lowest piece as the playback position. With several concurrent reads
  /// (head + tail), the last caller used to win and the other read starved.
  /// So we always hand it the union of every active read's window, and point
  /// the sequential cursor at the earliest active read.
  void _updatePriority(_Job j) {
    final wanted = <int>{
      for (final p in j.bootPieces)
        if (!_have(j, p)) p,
    };
    for (final from in j.readers.values) {
      for (var p = from; p <= j.lastPiece && p < from + _readahead; p++) {
        if (!_have(j, p)) wanted.add(p);
      }
    }
    try {
      j.task.pieceManager?.pieceSelector.setPriorityPieces(wanted);
    } catch (_) {}
    final cursor = j.readers.isEmpty
        ? j.firstPiece
        : j.readers.values.reduce((a, b) => a < b ? a : b);
    try {
      j.task.setPlaybackPosition(cursor * j.pieceLength);
    } catch (_) {}
  }

  /// Piece verified and written to disk (safe to read for playback).
  /// Note: task.stateFile is always null in this library version.
  bool _have(_Job j, int piece) =>
      j.task.pieceManager?[piece]?.isCompletelyWritten ?? false;

  int _doneBytes(_Job j) {
    final first = j.fileOffset ~/ j.pieceLength;
    final last = (j.fileOffset + j.fileLength - 1) ~/ j.pieceLength;
    var done = 0;
    for (var p = first; p <= last; p++) {
      if (!_have(j, p)) continue;
      final start = (p * j.pieceLength).clamp(
        j.fileOffset,
        j.fileOffset + j.fileLength,
      );
      final end = ((p + 1) * j.pieceLength).clamp(
        j.fileOffset,
        j.fileOffset + j.fileLength,
      );
      done += end - start;
    }
    return done;
  }

  Map<String, dynamic> _status(_Job j) {
    final done = _doneBytes(j);
    return {
      'hash': j.hash,
      'title': j.title,
      'poster': j.poster,
      'quality': j.quality,
      'imdb': j.imdb,
      'mode': j.mode,
      'fileName': j.fileName,
      'size': j.fileLength,
      'done': done,
      'progress': j.fileLength > 0 ? done / j.fileLength : 0.0,
      // Pieces the player needs before it can start (head + tail).
      'startNeeded': j.bootPieces.length,
      'startReady': j.bootPieces.where((p) => _have(j, p)).length,
      // The library reports bytes per millisecond.
      'downRate': (j.task.currentDownloadSpeed * 1000).round(),
      'upRate': (j.task.uploadSpeed * 1000).round(),
      'peers': j.task.connectedPeersNumber,
      'seeds': j.task.seederNumber,
      'state': j.paused ? 'paused' : 'downloading',
      'paused': j.paused,
      'finished': done >= j.fileLength,
      'url': _urlFor(j),
      'path': j.filePath,
    };
  }

  String _urlFor(_Job j) {
    final ext = j.fileName.contains('.') ? j.fileName.split('.').last : 'mp4';
    return 'http://127.0.0.1:${_server!.port}/${j.hash}/video.$ext';
  }

  Future<void> _writeMeta(
    Directory dir,
    String hash,
    String title,
    String? poster,
    String? quality,
    String imdb,
    bool paused,
  ) {
    return File('${dir.path}/meta.json').writeAsString(
      jsonEncode({
        'hash': hash,
        'title': title,
        'poster': poster ?? '',
        'quality': quality ?? '',
        'imdb': imdb,
        'paused': paused,
      }),
    );
  }

  // --------------------------------------------------------- HTTP server

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final hash = req.uri.pathSegments.isEmpty
          ? ''
          : req.uri.pathSegments.first;
      final j = _jobs[hash];
      if (j == null) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final size = j.fileLength;
      var start = 0;
      var end = size - 1;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final partial = range != null && range.startsWith('bytes=');
      if (partial) {
        final spec = range.substring(6).split(',').first;
        final dash = spec.indexOf('-');
        final a = spec.substring(0, dash);
        final b = spec.substring(dash + 1);
        if (a.isEmpty) {
          start = size - (int.tryParse(b) ?? 0);
          if (start < 0) start = 0;
        } else {
          start = int.parse(a);
          if (b.isNotEmpty) end = (int.parse(b)).clamp(0, size - 1);
        }
        if (start >= size) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
          await res.close();
          return;
        }
      }
      final ext = j.fileName.split('.').last.toLowerCase();
      res.statusCode = partial ? HttpStatus.partialContent : HttpStatus.ok;
      res.headers
        ..contentType = ContentType.parse(
          ext == 'mkv'
              ? 'video/x-matroska'
              : ext == 'webm'
              ? 'video/webm'
              : 'video/mp4',
        )
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..contentLength = end - start + 1;
      if (partial)
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$size',
        );
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }
      await _pipe(j, start, end, res);
      await res.close();
    } catch (_) {
      // Client went away (normal when the player seeks).
      try {
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> _pipe(_Job j, int start, int end, HttpResponse res) async {
    final reader = j.nextReaderId++;
    RandomAccessFile? raf;
    var pos = start;
    try {
      while (pos <= end) {
        if (!_jobs.containsKey(j.hash)) return;
        final piece = (j.fileOffset + pos) ~/ j.pieceLength;
        if (j.readers[reader] != piece) {
          j.readers[reader] = piece;
          _updatePriority(j);
        }
        // Slow swarms (few peers) can take a while; keep re-asserting the
        // priority set while waiting in case another read changed it.
        final deadline = DateTime.now().add(const Duration(minutes: 10));
        var lastAssert = DateTime.now();
        while (!_have(j, piece)) {
          if (!_jobs.containsKey(j.hash) || DateTime.now().isAfter(deadline)) {
            return;
          }
          if (DateTime.now().difference(lastAssert) >
              const Duration(seconds: 2)) {
            _updatePriority(j);
            lastAssert = DateTime.now();
          }
          await Future.delayed(const Duration(milliseconds: 150));
        }
        raf ??= await File(j.filePath).open();
        final pieceEndInFile = (piece + 1) * j.pieceLength - j.fileOffset;
        final chunk = [
          64 * 1024,
          pieceEndInFile - pos,
          end - pos + 1,
        ].reduce((a, b) => a < b ? a : b);
        await raf.setPosition(pos);
        final data = await raf.read(chunk);
        if (data.isEmpty) {
          await Future.delayed(const Duration(milliseconds: 50));
          continue;
        }
        res.add(data);
        await res.flush();
        pos += data.length;
      }
    } finally {
      j.readers.remove(reader);
      await raf?.close();
    }
  }
}

class _Job {
  final String hash;
  final String title;
  final String? poster;
  final String? quality;
  final String imdb;
  final String mode; // 'stream' | 'download'
  final Directory dir;
  final TorrentModel model;
  final int fileIndex;
  final TorrentTask task;
  bool paused = false;

  /// Active HTTP reads: reader id -> piece it currently needs.
  final Map<int, int> readers = {};
  int nextReaderId = 0;

  /// Head/tail pieces wanted before playback can start.
  final Set<int> bootPieces = {};

  int get firstPiece => fileOffset ~/ pieceLength;
  int get lastPiece => (fileOffset + fileLength - 1) ~/ pieceLength;

  _Job(
    this.hash,
    this.title,
    this.poster,
    this.quality,
    this.imdb,
    this.mode,
    this.dir,
    this.model,
    this.fileIndex,
    this.task,
  );

  TorrentFileModel get _file => model.files[fileIndex];
  int get fileLength => _file.length;
  int get fileOffset => _file.offset;
  int get pieceLength => model.pieceLength;
  String get fileName => _file.name;

  /// On-disk path of the selected file as the library writes it.
  String get filePath {
    final files = task.fileManager?.files;
    if (files != null) {
      for (final f in files) {
        if (f.offset == fileOffset && f.length == fileLength) return f.filePath;
      }
    }
    return '${dir.path}/${_file.path}';
  }
}
