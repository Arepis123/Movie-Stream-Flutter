package com.personal.movie_stream

import android.content.Context
import android.util.Log
import org.json.JSONObject
import org.libtorrent4j.Priority
import org.libtorrent4j.SessionHandle
import org.libtorrent4j.SessionManager
import org.libtorrent4j.SessionParams
import org.libtorrent4j.SettingsPack
import org.libtorrent4j.TorrentFlags
import org.libtorrent4j.TorrentHandle
import org.libtorrent4j.TorrentInfo
import org.libtorrent4j.swig.torrent_flags_t
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/**
 * Owns the libtorrent session. Two job modes:
 *  - STREAM:   saved in cacheDir, sequential download, files deleted when stopped.
 *  - DOWNLOAD: saved in the app's external Movies dir, persisted across restarts.
 * Both can be played at any time through [StreamServer], which blocks on
 * pieces that aren't downloaded yet and bumps their priority.
 */
object TorrentEngine {
    private const val TAG = "TorrentEngine"
    private val VIDEO_EXT = setOf("mp4", "mkv", "avi", "webm", "m4v", "mov")

    enum class Mode { STREAM, DOWNLOAD }

    class Job(
        val hash: String,
        val title: String,
        val poster: String?,
        val quality: String?,
        val imdb: String,
        val mode: Mode,
        val dir: File,
        val ti: TorrentInfo,
        val fileIndex: Int,
        @Volatile var handle: TorrentHandle?,
    ) {
        val fileSize: Long get() = ti.files().fileSize(fileIndex)
        val fileOffset: Long get() = ti.files().fileOffset(fileIndex)
        val filePath: File get() = File(ti.files().filePath(fileIndex, dir.absolutePath))
        val fileName: String get() = ti.files().fileName(fileIndex)
    }

    private lateinit var appContext: Context
    private val session = SessionManager(false)
    val jobs = ConcurrentHashMap<String, Job>()
    private val pending = ConcurrentHashMap.newKeySet<String>()
    lateinit var server: StreamServer
        private set
    @Volatile private var started = false

    private fun streamRoot() = File(appContext.cacheDir, "stream")
    private fun downloadRoot() =
        File(appContext.getExternalFilesDir(null) ?: appContext.filesDir, "downloads")

    @Synchronized
    fun init(context: Context) {
        if (started) return
        appContext = context.applicationContext
        val sp = SettingsPack()
            .connectionsLimit(200)
            .activeDownloads(4)
            .activeSeeds(4)
        session.start(SessionParams(sp))
        server = StreamServer(this).also { it.start() }
        // A fresh start never needs leftovers from an old stream.
        streamRoot().deleteRecursively()
        restoreDownloads()
        started = true
    }

    /** Re-adds saved downloads; libtorrent re-checks what is already on disk. */
    private fun restoreDownloads() {
        downloadRoot().listFiles()?.forEach { dir ->
            try {
                val meta = JSONObject(File(dir, "meta.json").readText())
                val ti = TorrentInfo(File(dir, "meta.torrent"))
                addJob(
                    meta.getString("hash"), meta.getString("title"),
                    meta.optString("poster").ifEmpty { null },
                    meta.optString("quality").ifEmpty { null },
                    meta.optString("imdb"),
                    Mode.DOWNLOAD, dir, ti,
                    paused = meta.optBoolean("paused", false),
                )
            } catch (e: Exception) {
                Log.w(TAG, "Skipping broken download dir ${dir.name}", e)
            }
        }
    }

    /**
     * Blocking: fetches metadata (can take up to [timeoutSec]) then starts the job.
     * Returns the local playback URL.
     */
    fun start(
        magnet: String, hash: String, title: String, poster: String?,
        quality: String?, imdb: String, mode: Mode, timeoutSec: Int = 90,
    ): String {
        val key = hash.lowercase()
        jobs[key]?.let { existing ->
            // Same torrent requested again; upgrade a stream to a download if needed.
            if (mode == Mode.DOWNLOAD && existing.mode == Mode.STREAM) {
                stop(key, deleteFiles = true)
            } else {
                existing.handle?.resume()
                return server.urlFor(existing)
            }
        }
        if (!pending.add(key)) throw IllegalStateException("Already fetching this torrent")
        try {
            val bytes = session.fetchMagnet(magnet, timeoutSec, streamRoot().apply { mkdirs() })
                ?: throw IllegalStateException("No peers found for this torrent (metadata timeout)")
            val ti = TorrentInfo.bdecode(bytes)
            val dir = when (mode) {
                Mode.STREAM -> File(streamRoot(), key)
                Mode.DOWNLOAD -> File(downloadRoot(), key)
            }.apply { mkdirs() }
            if (mode == Mode.DOWNLOAD) {
                File(dir, "meta.torrent").writeBytes(bytes)
                writeMeta(dir, key, title, poster, quality, imdb, paused = false)
            }
            val job = addJob(key, title, poster, quality, imdb, mode, dir, ti, paused = false)
            return server.urlFor(job)
        } finally {
            pending.remove(key)
        }
    }

    private fun writeMeta(dir: File, hash: String, title: String, poster: String?, quality: String?, imdb: String, paused: Boolean) {
        File(dir, "meta.json").writeText(
            JSONObject()
                .put("hash", hash).put("title", title)
                .put("poster", poster ?: "").put("quality", quality ?: "").put("imdb", imdb)
                .put("paused", paused)
                .toString()
        )
    }

    private fun addJob(
        hash: String, title: String, poster: String?, quality: String?, imdb: String,
        mode: Mode, dir: File, ti: TorrentInfo, paused: Boolean,
    ): Job {
        val fs = ti.files()
        // Pick the largest video file (YTS torrents also include a .jpg/.txt).
        var best = 0
        var bestSize = -1L
        for (i in 0 until fs.numFiles()) {
            val ext = fs.fileName(i).substringAfterLast('.', "").lowercase()
            val size = fs.fileSize(i)
            val score = if (ext in VIDEO_EXT) size else size / 1000
            if (score > bestSize) { best = i; bestSize = score }
        }
        val priorities = Array(fs.numFiles()) { if (it == best) Priority.DEFAULT else Priority.IGNORE }
        var flags = torrent_flags_t()
        if (mode == Mode.STREAM) flags = flags.or_(TorrentFlags.SEQUENTIAL_DOWNLOAD)
        if (paused) flags = flags.or_(TorrentFlags.PAUSED)

        val job = Job(hash, title, poster, quality, imdb, mode, dir, ti, best, null)
        jobs[hash] = job
        session.download(ti, dir, null, priorities, null, flags)

        // download() adds asynchronously; wait briefly for the handle.
        val deadline = System.currentTimeMillis() + 10_000
        while (job.handle == null && System.currentTimeMillis() < deadline) {
            session.find(ti.infoHash())?.takeIf { it.isValid }?.let { job.handle = it }
                ?: Thread.sleep(50)
        }
        val h = job.handle ?: throw IllegalStateException("Torrent failed to start")
        if (paused) {
            // Torrents added with PAUSED would otherwise be resumed by auto-management.
            h.unsetFlags(TorrentFlags.AUTO_MANAGED)
            h.pause()
        }
        if (mode == Mode.STREAM) primeForPlayback(job)
        return job
    }

    /** Players read the file head first and often the tail (MP4 moov / MKV cues). */
    private fun primeForPlayback(job: Job) {
        val h = job.handle ?: return
        val pl = job.ti.pieceLength().toLong()
        val first = (job.fileOffset / pl).toInt()
        val last = ((job.fileOffset + job.fileSize - 1) / pl).toInt()
        for (i in 0 until 6) if (first + i <= last) h.setPieceDeadline(first + i, i * 300)
        h.setPieceDeadline(last, 500)
        if (last - 1 > first) h.setPieceDeadline(last - 1, 800)
    }

    fun pause(hash: String) {
        val job = jobs[hash] ?: return
        job.handle?.let { it.unsetFlags(TorrentFlags.AUTO_MANAGED); it.pause() }
        if (job.mode == Mode.DOWNLOAD) writeMeta(job.dir, job.hash, job.title, job.poster, job.quality, job.imdb, true)
    }

    fun resume(hash: String) {
        val job = jobs[hash] ?: return
        job.handle?.let { it.setFlags(TorrentFlags.AUTO_MANAGED); it.resume() }
        if (job.mode == Mode.DOWNLOAD) writeMeta(job.dir, job.hash, job.title, job.poster, job.quality, job.imdb, false)
    }

    fun stop(hash: String, deleteFiles: Boolean) {
        val job = jobs.remove(hash) ?: return
        job.handle?.let { h ->
            if (h.isValid) {
                if (deleteFiles) session.remove(h, SessionHandle.DELETE_FILES) else session.remove(h)
            }
        }
        if (deleteFiles) {
            // Give libtorrent a moment to release file handles, then wipe our metadata too.
            Thread { Thread.sleep(1500); job.dir.deleteRecursively() }.start()
        }
    }

    /** Stops every streaming (temporary) job; called when the player closes. */
    fun stopAllStreams() {
        jobs.values.filter { it.mode == Mode.STREAM }.forEach { stop(it.hash, deleteFiles = true) }
    }

    fun hasActiveDownloads(): Boolean = jobs.values.any { j ->
        j.mode == Mode.DOWNLOAD && j.handle?.status()?.let { !it.isFinished && !isPaused(j) } == true
    }

    private fun isPaused(job: Job): Boolean =
        job.handle?.status()?.flags()?.and_(TorrentFlags.PAUSED)?.non_zero() == true

    fun status(job: Job): Map<String, Any?> {
        val h = job.handle
        val st = h?.takeIf { it.isValid }?.status()
        val fileDone = h?.takeIf { it.isValid }?.fileProgress()?.getOrNull(job.fileIndex) ?: 0L
        return mapOf(
            "hash" to job.hash,
            "title" to job.title,
            "poster" to job.poster,
            "quality" to job.quality,
            "imdb" to job.imdb,
            "mode" to job.mode.name.lowercase(),
            "fileName" to job.fileName,
            "size" to job.fileSize,
            "done" to fileDone,
            "progress" to if (job.fileSize > 0) fileDone.toDouble() / job.fileSize else 0.0,
            "downRate" to (st?.downloadPayloadRate() ?: 0),
            "upRate" to (st?.uploadPayloadRate() ?: 0),
            "peers" to (st?.numPeers() ?: 0),
            "seeds" to (st?.numSeeds() ?: 0),
            "state" to (st?.state()?.name?.lowercase() ?: "unknown"),
            "paused" to isPaused(job),
            "finished" to (fileDone >= job.fileSize),
            "url" to server.urlFor(job),
            "path" to job.filePath.absolutePath,
        )
    }

    fun status(hash: String): Map<String, Any?>? = jobs[hash]?.let { status(it) }

    fun list(): List<Map<String, Any?>> = jobs.values.map { status(it) }
}
