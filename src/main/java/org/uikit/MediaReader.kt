package org.uikit

import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.media3.common.C
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.FileDataSource
import androidx.media3.datasource.cache.CacheDataSink
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.datasource.okhttp.OkHttpDataSource
import okhttp3.Cache as OkHttpCache
import okhttp3.JavaNetCookieJar
import okhttp3.OkHttpClient
import okhttp3.Protocol
import org.libsdl.app.SDLActivity
import java.io.File
import java.io.IOException
import java.net.CookieHandler
import java.nio.ByteBuffer

/**
 * The bytes of a media file for the native demuxer, from the network through a disk cache.
 *
 * The file is at an http or https URL or a local path.
 * The native side keeps the blocks it reads, so a read that starts where the last one ended goes on with the open
 * connection, and only a jump reopens it.
 */
@Suppress("unused")
class MediaReader(sdlView: SDLActivity, url: String) {
    private val uri = Uri.parse(url)
    private val dataSource: DataSource = if (uri.scheme == "http" || uri.scheme == "https") {
        MediaCache.dataSource(sdlView.context)
    } else {
        DefaultDataSource.Factory(sdlView.context).createDataSource()
    }

    val buffer: ByteBuffer = ByteBuffer.allocateDirect(MAXIMUM_READ)

    /** Where the open data source reads next, or -1 when none is open. */
    private var openPosition = -1L
    private var size = C.LENGTH_UNSET.toLong()

    /** The file's size in bytes, or -1 while it is unknown. */
    @Synchronized
    fun getSize(): Long {
        if (size == C.LENGTH_UNSET.toLong() && openPosition < 0) {
            try {
                open(0)
            } catch (error: IOException) {
                Log.e(TAG, "opening $uri failed", error)
            }
        }

        return size
    }

    /**
     * Copies up to `byteCount` bytes at `position` into `buffer`, at most `MAXIMUM_READ`, and fewer at the end of the
     * file.
     *
     * Returns the number of bytes copied, 0 at the end of the file, or -2 on an error.
     * The demuxer takes a short read for an error.
     * The platform's data source takes any negative count for an error, which fails a read that reaches the end of the
     * file.
     */
    @Synchronized
    fun readAt(position: Long, byteCount: Int): Int {
        if (size != C.LENGTH_UNSET.toLong() && position >= size) {
            return 0
        }

        val bytes = readRetrying(position, minOf(byteCount, MAXIMUM_READ)) ?: return -2
        buffer.clear()
        buffer.put(bytes)
        return bytes.size
    }

    @Synchronized
    fun close() = closeSource()

    /**
     * Up to `byteCount` bytes at `position`, or null if no attempt to read them succeeds.
     *
     * A failed read, such as one on a dropped connection, is tried again a few times.
     */
    private fun readRetrying(position: Long, byteCount: Int): ByteArray? {
        for (attempt in 1..READ_ATTEMPTS) {
            try {
                return read(position, byteCount)
            } catch (error: IOException) {
                Log.e(TAG, "reading $uri at $position failed (attempt $attempt)", error)
                closeSource()
                if (attempt < READ_ATTEMPTS) {
                    Thread.sleep(1000L * attempt)
                }
            }
        }

        return null
    }

    /** Up to `byteCount` bytes at `position`, fewer only at the end, read on from the open position when it's there. */
    private fun read(position: Long, byteCount: Int): ByteArray {
        if (position != openPosition) {
            open(position)
        }

        val bytes = ByteArray(byteCount)
        var filled = 0
        while (filled < byteCount) {
            val bytesRead = dataSource.read(bytes, filled, byteCount - filled)
            if (bytesRead == C.RESULT_END_OF_INPUT) {
                break
            }

            filled += bytesRead
        }

        openPosition = position + filled
        return if (filled == byteCount) bytes else bytes.copyOf(filled)
    }

    private fun open(position: Long) {
        closeSource()

        val dataSpec = DataSpec.Builder().setUri(uri).setPosition(position).build()
        val length = dataSource.open(dataSpec)
        if (length != C.LENGTH_UNSET.toLong()) {
            size = position + length
        }

        openPosition = position
    }

    private fun closeSource() {
        try {
            dataSource.close()
        } catch (_: IOException) {
        }

        openPosition = -1
    }

    private companion object {
        const val TAG = "MediaReader"
        const val MAXIMUM_READ = 1024 * 1024
        const val READ_ATTEMPTS = 4
    }
}

/** The disk cache media is read through, shared by every reader, and the HTTP/2 client filling it. */
private object MediaCache {
    private const val HTTP_CACHE_SIZE = 20L * 1024 * 1024
    private const val MEDIA_CACHE_SIZE = 512L * 1024 * 1024

    private var cache: SimpleCache? = null
    private var okHttpClient: OkHttpClient? = null

    @Synchronized
    fun dataSource(context: Context): CacheDataSource {
        val cache = cache ?: makeCache(context).also { cache = it }
        val client = okHttpClient ?: makeOkHttpClient(context).also { okHttpClient = it }

        return CacheDataSource(
            cache,
            OkHttpDataSource.Factory(client).createDataSource(),
            FileDataSource(),
            CacheDataSink(cache, 256L * 1024 * 1024),
            CacheDataSource.FLAG_BLOCK_ON_CACHE or CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR,
            null
        )
    }

    private fun makeCache(context: Context) = SimpleCache(
        File(context.cacheDir, "media"),
        LeastRecentlyUsedCacheEvictor(MEDIA_CACHE_SIZE),
        StandaloneDatabaseProvider(context)
    )

    private fun makeOkHttpClient(context: Context): OkHttpClient {
        val httpCache = OkHttpCache(File(context.cacheDir, "http_http2_cache"), HTTP_CACHE_SIZE)
        val builder = OkHttpClient.Builder()
            .cache(httpCache)
            .protocols(listOf(Protocol.HTTP_2, Protocol.HTTP_1_1))

        val cookieHandler = CookieHandler.getDefault()
        if (cookieHandler != null) {
            builder.cookieJar(JavaNetCookieJar(cookieHandler))
        }

        return builder.build()
    }
}
