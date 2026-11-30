package com.personal.movie_stream

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newCachedThreadPool()
    private val main = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "torrent").setMethodCallHandler { call, result ->
            // libtorrent calls can block (metadata fetch), so never run them on the UI thread.
            worker.execute {
                try {
                    TorrentEngine.init(applicationContext)
                    val value: Any? = when (call.method) {
                        "init" -> null
                        "isTv" -> packageManager.hasSystemFeature("android.software.leanback")
                        "start" -> {
                            val mode = if (call.argument<String>("mode") == "download")
                                TorrentEngine.Mode.DOWNLOAD else TorrentEngine.Mode.STREAM
                            val url = TorrentEngine.start(
                                magnet = call.argument<String>("magnet")!!,
                                hash = call.argument<String>("hash")!!,
                                title = call.argument<String>("title") ?: "Movie",
                                poster = call.argument<String>("poster"),
                                quality = call.argument<String>("quality"),
                                imdb = call.argument<String>("imdb") ?: "",
                                mode = mode,
                            )
                            if (mode == TorrentEngine.Mode.DOWNLOAD) DownloadService.ensureRunning(applicationContext)
                            url
                        }
                        "status" -> TorrentEngine.status(call.argument<String>("hash")!!.lowercase())
                        "list" -> TorrentEngine.list()
                        "pause" -> { TorrentEngine.pause(call.argument<String>("hash")!!); null }
                        "resume" -> {
                            TorrentEngine.resume(call.argument<String>("hash")!!)
                            DownloadService.ensureRunning(applicationContext)
                            null
                        }
                        "stop" -> {
                            TorrentEngine.stop(
                                call.argument<String>("hash")!!.lowercase(),
                                call.argument<Boolean>("deleteFiles") ?: true,
                            ); null
                        }
                        "stopAllStreams" -> { TorrentEngine.stopAllStreams(); null }
                        else -> { main.post { result.notImplemented() }; return@execute }
                    }
                    main.post { result.success(value) }
                } catch (e: Exception) {
                    main.post { result.error("TORRENT", e.message ?: e.toString(), null) }
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        worker.execute {
            TorrentEngine.init(applicationContext)
            if (TorrentEngine.hasActiveDownloads()) main.post { DownloadService.ensureRunning(applicationContext) }
        }
    }
}
