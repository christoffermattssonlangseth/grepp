package app.getgrepp.core

import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.IOException

/** The file's content and the version it was read at. */
data class LogFile(val content: String, val version: String)

/**
 * Where a file lives. Two whole-file operations: read with a version token,
 * and write with the token from the last read so a stale write is refused
 * rather than clobbering. Port of LiftLog/LogBackend.swift.
 *
 * Contract for implementations:
 * - `fetch` returns null only when the file doesn't exist.
 * - A write over a newer version throws [ConflictException].
 * - Can't reach the network: throw an [IOException] (the write is queued).
 * - Anything else (bad token, not UTF-8, 403…) is any other exception, which
 *   is never an IOException — it must not be mistaken for "offline".
 */
interface LogBackend {
    suspend fun fetch(): LogFile?
    /** Create (null version) or replace (the version last read). Returns the new version when known. */
    suspend fun put(content: String, version: String?, message: String): String?
}

/** Written by someone else between the read and the write. Retried. */
class ConflictException(message: String) : Exception(message)

/** Not the network: a problem a person has to fix. */
open class SyncException(message: String) : Exception(message)

class UnsafeMergeException : SyncException("Aborted: couldn't parse the remote file safely.")

class MissingRemoteException(path: String, count: Int) : SyncException(
    "No file at $path, but this phone has $count ${if (count == 1) "session" else "sessions"} from it. " +
        "Check the path (and the account or branch) before saving.",
)

class UnreadableException(val lines: List<WorkoutParser.Unreadable>) : SyncException(
    "Not saved: the file has ${lines.size} ${if (lines.size == 1) "line" else "lines"} the app can't read and would lose — " +
        lines.take(3).joinToString("; ") { "line ${it.number}: ${it.text}" } + ". Fix them in the file first.",
)

/** Small key-value storage, so the engine runs in unit tests without Android. */
interface KeyValueStore {
    fun getString(key: String): String?
    fun putString(key: String, value: String?)
}

class MemoryStore : KeyValueStore {
    val map = HashMap<String, String>()
    override fun getString(key: String) = map[key]
    override fun putString(key: String, value: String?) {
        if (value == null) map.remove(key) else map[key] = value
    }
}

enum class CommitOutcome { PUSHED, QUEUED, FAILED }

data class CommitResult(val outcome: CommitOutcome, val status: String)

data class LoadResult(
    val sessions: List<Session>,
    val status: String,
    val unreadable: List<WorkoutParser.Unreadable> = emptyList(),
    val offline: Boolean = false,
)

/**
 * The write path, ported from `Store.perform`, `Store.push` and
 * `Store.flushPending` in LiftLog/Store.swift:
 *
 * - Every write re-reads the remote file, merges the one write onto it, and
 *   writes with the version it read. A conflict retries (4 attempts, 0.7 s apart).
 * - Nothing is written over a file with lines the parser can't read, over a
 *   non-trivial file that parsed to nothing, or in place of a missing file
 *   when this phone has history cached for it.
 * - Offline, a write is queued (persisted) and replayed oldest first; while
 *   anything is queued, a new write joins the back of the queue.
 * - The last content is cached per destination.
 *
 * One operation at a time (a mutex), where iOS refuses a second while busy.
 */
class LogSync(
    private val store: KeyValueStore,
    private val backendFor: (FileDestination) -> LogBackend,
    private val sleep: suspend (Long) -> Unit = { delay(it) },
) {
    private val mutex = Mutex()

    companion object {
        const val MAX_ATTEMPTS = 4
        const val BACKOFF_MS = 700L

        fun isOffline(e: Throwable): Boolean = e is IOException
    }

    // ------------------------------------------------------------ local state

    fun cachedContent(dest: FileDestination): String? = store.getString(dest.key(FileDestination.Kind.LOG))
    fun cachedSessions(dest: FileDestination): List<Session> = WorkoutParser.parse(cachedContent(dest) ?: "")
    private fun cache(content: String, dest: FileDestination) = store.putString(dest.key(FileDestination.Kind.LOG), content)

    fun pending(dest: FileDestination): List<PendingWrite> {
        val raw = store.getString(dest.key(FileDestination.Kind.PENDING)) ?: return emptyList()
        return PendingCodec.decode(raw) ?: run {
            // Unreadable queue: kept aside rather than overwritten by the next enqueue.
            store.putString(dest.key(FileDestination.Kind.PENDING) + "|unreadable", raw)
            store.putString(dest.key(FileDestination.Kind.PENDING), null)
            emptyList()
        }
    }

    private fun savePending(queue: List<PendingWrite>, dest: FileDestination) =
        store.putString(dest.key(FileDestination.Kind.PENDING), if (queue.isEmpty()) null else PendingCodec.encode(queue))

    private fun enqueue(write: PendingWrite, dest: FileDestination) = savePending(pending(dest) + write, dest)

    /** What the screen shows: the cache with the queue layered on. */
    fun visibleSessions(dest: FileDestination): List<Session> = WorkoutParser.applying(pending(dest), cachedSessions(dest))

    private fun queuedSuffix(dest: FileDestination): String {
        val n = pending(dest).size
        return if (n == 0) "" else " · $n queued offline"
    }

    // ------------------------------------------------------------------ load

    suspend fun load(dest: FileDestination): LoadResult = mutex.withLock {
        try {
            val state = backendFor(dest).fetch()
            if (state != null) cache(state.content, dest)
            else if (cachedSessions(dest).isEmpty()) cache("", dest)
            val queued = queuedSuffix(dest)
            var status: String
            var bad = emptyList<WorkoutParser.Unreadable>()
            if (state != null) {
                status = "Loaded ${WorkoutParser.parse(state.content).size} sessions.$queued"
                bad = WorkoutParser.unreadableLines(state.content)
                if (bad.isNotEmpty()) {
                    status += " ${bad.size} ${if (bad.size == 1) "line" else "lines"} couldn't be read; saving is held until they're fixed."
                }
            } else if (cachedSessions(dest).isNotEmpty()) {
                status = "No file at ${dest.path} — showing this phone's copy. Check the path before saving.$queued"
            } else {
                status = "No file yet — the first save will create it.$queued"
            }
            val paused = flushLocked(dest)
            if (paused != null) status = paused
            LoadResult(visibleSessions(dest), status, bad)
        } catch (e: Exception) {
            if (isOffline(e)) LoadResult(visibleSessions(dest), "Offline — showing cached data.${queuedSuffix(dest)}", offline = true)
            else LoadResult(visibleSessions(dest), e.message ?: e.toString())
        }
    }

    // ----------------------------------------------------------------- write

    suspend fun perform(write: PendingWrite, dest: FileDestination): CommitResult = mutex.withLock {
        if (!dest.isValid) return@withLock CommitResult(CommitOutcome.FAILED, "Not saved: set a file path inside the folder in Settings.")
        // Queued writes go first, in the order they were made: this one joins the back.
        if (pending(dest).isNotEmpty()) {
            enqueue(write, dest)
            val paused = flushLocked(dest)
            val left = pending(dest).size
            return@withLock when {
                left == 0 -> CommitResult(CommitOutcome.PUSHED, "Saved ✓")
                paused != null -> CommitResult(CommitOutcome.QUEUED, paused)
                else -> CommitResult(CommitOutcome.QUEUED, "Offline — saved on this phone, will sync ($left queued)")
            }
        }
        try {
            val base = push(write, dest)
            cache(WorkoutParser.serialize(base), dest)
            CommitResult(CommitOutcome.PUSHED, "Saved ✓")
        } catch (e: Exception) {
            if (isOffline(e)) {
                enqueue(write, dest)
                CommitResult(CommitOutcome.QUEUED, "Offline — saved on this phone, will sync (${pending(dest).size} queued)")
            } else {
                CommitResult(CommitOutcome.FAILED, e.message ?: e.toString())
            }
        }
    }

    /** Replay the queue now. Null when it drained or stopped offline; the reason when it paused on an error. */
    suspend fun flush(dest: FileDestination): String? = mutex.withLock { flushLocked(dest) }

    private suspend fun flushLocked(dest: FileDestination): String? {
        while (true) {
            val write = pending(dest).firstOrNull() ?: return null
            try {
                val base = push(write, dest)
                cache(WorkoutParser.serialize(base), dest)
                savePending(pending(dest).filter { it.id != write.id }, dest)
            } catch (e: Exception) {
                if (isOffline(e)) return null
                return "Sync paused — ${e.message ?: e}"
            }
        }
    }

    /**
     * Read the remote file, apply one write to it, and write it back with the
     * version read. Returns the sessions written.
     */
    internal suspend fun push(write: PendingWrite, dest: FileDestination): List<Session> {
        val backend = backendFor(dest)
        var last: Exception? = null
        for (attempt in 1..MAX_ATTEMPTS) {
            try {
                val remote = backend.fetch()
                val cached = cachedSessions(dest)
                if (remote == null && cached.isNotEmpty()) throw MissingRemoteException(dest.path, cached.size)
                if (remote != null) {
                    val bad = WorkoutParser.unreadableLines(remote.content)
                    if (bad.isNotEmpty()) throw UnreadableException(bad)
                }
                val base = (remote?.let { WorkoutParser.parse(it.content) } ?: emptyList()).toMutableList()

                // Refuse to act on a non-trivial file that parsed to nothing.
                val existingLines = remote?.content?.let { c ->
                    WorkoutParser.lines(c).count { SwiftText.trimmingWhitespace(it).isNotEmpty() }
                } ?: 0
                if (existingLines > 1 && base.isEmpty()) throw UnsafeMergeException()

                WorkoutParser.apply(write, base)
                val content = WorkoutParser.serialize(base, WorkoutParser.lineEnding(remote?.content ?: ""))
                backend.put(content, remote?.version, write.message)
                return base
            } catch (e: ConflictException) {
                last = e
                if (attempt < MAX_ATTEMPTS) {
                    sleep(BACKOFF_MS)
                    continue
                }
                throw e
            }
        }
        throw last ?: UnsafeMergeException()
    }
}
