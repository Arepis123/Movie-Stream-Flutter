package com.personal.movie_stream

import android.util.Log
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException
import java.util.concurrent.Executors

/**
 * Minimal HTTP/1.1 server on 127.0.0.1 that serves a torrent's video file
 * with Range support. Reads block until the needed piece is downloaded,
 * and every read pushes deadlines onto the next pieces so libtorrent
 * fetches what the player is about to need.
 */
class StreamServer(private val engine: TorrentEngine) {
    private val socket = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    private val pool = Executors.newCachedThreadPool()
    val port: Int get() = socket.localPort

    companion object {
        private const val TAG = "StreamServer"
        private const val READAHEAD_PIECES = 12
        private const val PIECE_WAIT_TIMEOUT_MS = 120_000L
    }

    fun urlFor(job: TorrentEngine.Job): String {
        val ext = job.fileName.substringAfterLast('.', "mp4")
        return "http://127.0.0.1:$port/${job.hash}/video.$ext"
    }

    fun start() {
        Thread({
            while (!socket.isClosed) {
                try {
                    val client = socket.accept()
                    pool.execute { handle(client) }
                } catch (e: Exception) {
                    if (!socket.isClosed) Log.w(TAG, "accept failed", e)
                }
            }
        }, "stream-server").apply { isDaemon = true }.start()
    }

    private fun handle(client: Socket) {
        client.use { s ->
            try {
                val reader = BufferedReader(InputStreamReader(s.getInputStream()))
                val requestLine = reader.readLine() ?: return
                val headers = mutableMapOf<String, String>()
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    val idx = line.indexOf(':')
                    if (idx > 0) headers[line.substring(0, idx).trim().lowercase()] = line.substring(idx + 1).trim()
                }
                val parts = requestLine.split(" ")
                val method = parts.getOrNull(0) ?: "GET"
                val hash = parts.getOrNull(1)?.trimStart('/')?.substringBefore('/') ?: ""
                val out = s.getOutputStream()
                val job = engine.jobs[hash]
                if (job == null) {
                    out.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray())
                    return
                }
                serve(job, method, headers["range"], out)
            } catch (_: SocketException) {
                // Player closed the connection (normal on seek).
            } catch (e: Exception) {
                Log.w(TAG, "request failed", e)
            }
        }
    }

    private fun serve(job: TorrentEngine.Job, method: String, range: String?, out: OutputStream) {
        val size = job.fileSize
        var start = 0L
        var end = size - 1
        val partial = range != null && range.startsWith("bytes=")
        if (partial) {
            val spec = range!!.removePrefix("bytes=").substringBefore(',')
            val a = spec.substringBefore('-')
            val b = spec.substringAfter('-', "")
            if (a.isEmpty()) {
                start = maxOf(0, size - (b.toLongOrNull() ?: 0))   // suffix range: last N bytes
            } else {
                start = a.toLong()
                if (b.isNotEmpty()) end = minOf(b.toLong(), size - 1)
            }
            if (start >= size) {
                out.write("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */$size\r\nConnection: close\r\n\r\n".toByteArray())
                return
            }
        }
        val length = end - start + 1
        val mime = when (job.fileName.substringAfterLast('.').lowercase()) {
            "mkv" -> "video/x-matroska"
            "webm" -> "video/webm"
            "avi" -> "video/x-msvideo"
            else -> "video/mp4"
        }
        val head = buildString {
            append(if (partial) "HTTP/1.1 206 Partial Content\r\n" else "HTTP/1.1 200 OK\r\n")
            append("Content-Type: $mime\r\n")
            append("Accept-Ranges: bytes\r\n")
            append("Content-Length: $length\r\n")
            if (partial) append("Content-Range: bytes $start-$end/$size\r\n")
            append("Connection: close\r\n\r\n")
        }
        out.write(head.toByteArray())
        if (method == "HEAD") return

        val h = job.handle ?: return
        val pieceLen = job.ti.pieceLength().toLong()
        val lastPiece = ((job.fileOffset + size - 1) / pieceLen).toInt()
        var pos = start
        var raf: RandomAccessFile? = null
        val buf = ByteArray(64 * 1024)
        var deadlinesFrom = -1
        try {
            while (pos <= end) {
                if (!engine.jobs.containsKey(job.hash)) return  // job stopped
                val piece = ((job.fileOffset + pos) / pieceLen).toInt()

                if (piece != deadlinesFrom) {
                    deadlinesFrom = piece
                    if (!h.havePiece(piece)) h.resume()
                    for (i in 0 until READAHEAD_PIECES) {
                        val p = piece + i
                        if (p > lastPiece) break
                        if (!h.havePiece(p)) h.setPieceDeadline(p, i * 250)
                    }
                }
                waitForPiece(job, piece)

                if (raf == null) raf = RandomAccessFile(job.filePath, "r")
                // Bytes left in this piece (relative to the file).
                val pieceEndInFile = (piece + 1) * pieceLen - job.fileOffset
                val chunk = minOf(buf.size.toLong(), pieceEndInFile - pos, end - pos + 1).toInt()
                raf.seek(pos)
                val n = raf.read(buf, 0, chunk)
                if (n <= 0) { Thread.sleep(50); raf.close(); raf = null; continue }
                out.write(buf, 0, n)
                pos += n
            }
            out.flush()
        } finally {
            raf?.close()
        }
    }

    private fun waitForPiece(job: TorrentEngine.Job, piece: Int) {
        val h = job.handle ?: throw SocketException("no handle")
        val until = System.currentTimeMillis() + PIECE_WAIT_TIMEOUT_MS
        while (!h.havePiece(piece)) {
            if (!engine.jobs.containsKey(job.hash)) throw SocketException("job stopped")
            if (System.currentTimeMillis() > until) throw SocketException("piece $piece timed out")
            Thread.sleep(100)
        }
    }
}
