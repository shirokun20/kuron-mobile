package id.nhasix.kuron_native.kuron_native.download

import android.content.Context
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import java.io.File

/**
 * Process-wide progressive-video cache: 100 MiB LRU in
 * `<cacheDir>/video_cache`.
 *
 * Single [SimpleCache] (and single [StandaloneDatabaseProvider]) per process —
 * creating more than one against the same directory corrupts the cache index.
 * The [LeastRecentlyUsedCacheEvictor] bounds growth; entries are keyed by URL
 * so seeks and replays reuse bytes. Never released on activity destroy; the
 * OS reclaims [Context.getCacheDir] under storage pressure.
 */
@UnstableApi
internal object VideoCache {

    private const val DIR_NAME = "video_cache"
    private const val MAX_BYTES: Long = 100L * 1024L * 1024L

    @Volatile
    private var cache: SimpleCache? = null

    /** Returns the shared cache, creating it once under [lock]. */
    fun get(context: Context): SimpleCache {
        cache?.let { return it }
        synchronized(this) {
            cache?.let { return it }
            val dir = File(context.cacheDir, DIR_NAME).apply { mkdirs() }
            val created = SimpleCache(
                dir,
                LeastRecentlyUsedCacheEvictor(MAX_BYTES),
                StandaloneDatabaseProvider(context.applicationContext),
            )
            cache = created
            return created
        }
    }

    /**
     * Drops the shared instance. Call only when no player can be reading
     * (e.g. tests); activities must NOT call this in `onDestroy`.
     */
    fun release() {
        synchronized(this) {
            runCatching { cache?.release() }
            cache = null
        }
    }
}
