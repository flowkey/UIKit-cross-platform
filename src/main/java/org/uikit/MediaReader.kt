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
 * The bytes of a media file (http, https or a local path) for the native demuxer, from the network through a disk cache.
 * Reads go through aligned blocks kept in memory: the demuxer alternates between the file's index and its samples, and
 * each of those jumps would otherwise reopen the connection.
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

    /** Recently read blocks by index, least recently used first; the last block of the file may be shorter. */
    private val blocks = object : LinkedHashMap<Long, ByteArray>(MAXIMUM_BLOCKS, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, ByteArray>) = size > MAXIMUM_BLOCKS
    }

    /** Where the open data source reads next; -1 when none is open. */
    private var openPosition = -1L
    private var size = C.LENGTH_UNSET.toLong()

    /** The file's size in bytes, or -1 while unknown. */
    @Synchronized
    fun getSize(): Long {
        if (size == C.LENGTH_UNSET.toLong() && openPosition < 0) {
            try { open(0) } catch (error: IOException) { Log.e(TAG, "opening $uri failed", error) }
        }
        return size
    }

    /**
     * Copies `byteCount` bytes at `position` into `buffer`, fewer only at the end of the file, since the demuxer takes a
     * short read for an error: the count copied, 0 at the end, -2 on an error. The platform's data source takes any
     * negative count for an error, which fails a read that reaches the end of the file.
     */
    @Synchronized
    fun readAt(position: Long, byteCount: Int): Int {
        if (size != C.LENGTH_UNSET.toLong() && position >= size) return 0
        buffer.clear()
        var copied = 0
        val wanted = minOf(byteCount, MAXIMUM_READ)
        while (copied < wanted) {
            val index = (position + copied) / BLOCK_SIZE
            val block = blocks[index] ?: readBlockRetrying(index)?.also { blocks[index] = it } ?: return -2
            val offset = (position + copied - index * BLOCK_SIZE).toInt()
            if (offset >= block.size) break
            val count = minOf(wanted - copied, block.size - offset)
            buffer.put(block, offset, count)
            copied += count
            if (block.size < BLOCK_SIZE) break
        }
        return copied
    }

    @Synchronized
    fun close() = closeSource()

    /** The block at `index`, trying again after a failed read (a dropped connection) a few times; null if none succeeds. */
    private fun readBlockRetrying(index: Long): ByteArray? {
        for (attempt in 1..READ_ATTEMPTS) {
            try {
                return readBlock(index)
            } catch (error: IOException) {
                Log.e(TAG, "reading $uri at ${index * BLOCK_SIZE} failed (attempt $attempt)", error)
                closeSource()
                if (attempt < READ_ATTEMPTS) Thread.sleep(1000L * attempt)
            }
        }
        return null
    }

    /** The block at `index`, read on from the open position when it starts there. */
    private fun readBlock(index: Long): ByteArray {
        val start = index * BLOCK_SIZE
        if (start != openPosition) open(start)
        val bytes = ByteArray(BLOCK_SIZE)
        var filled = 0
        while (filled < BLOCK_SIZE) {
            val read = dataSource.read(bytes, filled, BLOCK_SIZE - filled)
            if (read == C.RESULT_END_OF_INPUT) break
            filled += read
        }
        openPosition = start + filled
        return if (filled == BLOCK_SIZE) bytes else bytes.copyOf(filled)
    }

    private fun open(position: Long) {
        closeSource()
        val length = dataSource.open(DataSpec.Builder().setUri(uri).setPosition(position).build())
        if (length != C.LENGTH_UNSET.toLong()) size = position + length
        openPosition = position
    }

    private fun closeSource() {
        try { dataSource.close() } catch (_: IOException) {}
        openPosition = -1
    }

    private companion object {
        const val TAG = "MediaReader"
        const val BLOCK_SIZE = 64 * 1024
        const val MAXIMUM_READ = 1024 * 1024
        const val MAXIMUM_BLOCKS = 64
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
        val cache = cache ?: SimpleCache(
            File(context.cacheDir, "media"), LeastRecentlyUsedCacheEvictor(MEDIA_CACHE_SIZE), StandaloneDatabaseProvider(context)
        ).also { cache = it }
        val client = okHttpClient ?: OkHttpClient.Builder()
            .cache(OkHttpCache(File(context.cacheDir, "http_http2_cache"), HTTP_CACHE_SIZE))
            .protocols(listOf(Protocol.HTTP_2, Protocol.HTTP_1_1))
            .apply { CookieHandler.getDefault()?.let { cookieJar(JavaNetCookieJar(it)) } }
            .build()
            .also { okHttpClient = it }
        return CacheDataSource(
            cache,
            OkHttpDataSource.Factory(client).createDataSource(),
            FileDataSource(),
            CacheDataSink(cache, 256L * 1024 * 1024),
            CacheDataSource.FLAG_BLOCK_ON_CACHE or CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR,
            null
        )
    }
}
