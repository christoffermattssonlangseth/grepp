package app.getgrepp

import app.getgrepp.core.CommitOutcome
import app.getgrepp.core.ConflictException
import app.getgrepp.core.ExerciseEntry
import app.getgrepp.core.FileDestination
import app.getgrepp.core.LogBackend
import app.getgrepp.core.LogFile
import app.getgrepp.core.LogSync
import app.getgrepp.core.MemoryStore
import app.getgrepp.core.Operation
import app.getgrepp.core.PendingWrite
import app.getgrepp.core.WorkoutParser
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

/** The write path's safety rules (Store.push / perform / flushPending on iOS). */
class LogSyncTest {

    /** A file somewhere, with a version that moves on every write. */
    class FakeBackend(var content: String?) : LogBackend {
        var version = 1
        var offline = false
        var puts = 0
        var fetches = 0
        /** Runs between a fetch and the following put: another device writing meanwhile. */
        var meanwhile: (() -> Unit)? = null

        override suspend fun fetch(): LogFile? {
            fetches++
            if (offline) throw IOException("offline")
            return content?.let { LogFile(it, version.toString()) }
        }

        override suspend fun put(content: String, version: String?, message: String): String? {
            if (offline) throw IOException("offline")
            meanwhile?.let { meanwhile = null; it() }
            val current = this.content?.let { this.version.toString() }
            if (current != version) throw ConflictException("stale")
            puts++
            this.content = content
            this.version++
            return this.version.toString()
        }
    }

    private val dest = FileDestination.drive("acct", "training.md")
    private fun squat(w: Double) = ExerciseEntry("squat", listOf(WorkoutParser.parseSet("${w}x5")!!))
    private fun log(day: String, e: ExerciseEntry) = PendingWrite.upsert(e, day, "Log")

    private fun sync(backend: FakeBackend, store: MemoryStore = MemoryStore(), sleeps: MutableList<Long> = mutableListOf()) =
        LogSync(store, { backend }, { sleeps.add(it) })

    @Test fun aWriteMergesOntoTheFreshRemoteNotTheCache() = runTest {
        val remote = FakeBackend("2026-09-01 bench 60x8\n")
        val s = sync(remote)
        s.load(dest)
        // Another device adds a line after our load.
        remote.content = "2026-09-01 bench 60x8\n2026-09-01 row 50x8\n"; remote.version++
        val r = s.perform(log("2026-09-01", squat(100.0)), dest)
        assertEquals(CommitOutcome.PUSHED, r.outcome)
        assertEquals("2026-09-01 bench 60x8\n2026-09-01 row 50x8\n2026-09-01 squat 100x5\n", remote.content)
    }

    @Test fun aConflictRetriesWithBackoffAndKeepsTheOtherWrite() = runTest {
        val remote = FakeBackend("2026-09-01 bench 60x8\n")
        remote.meanwhile = { remote.content = remote.content + "2026-09-01 row 50x8\n"; remote.version++ }
        val sleeps = mutableListOf<Long>()
        val r = sync(remote, sleeps = sleeps).perform(log("2026-09-01", squat(100.0)), dest)
        assertEquals(CommitOutcome.PUSHED, r.outcome)
        assertEquals(listOf(700L), sleeps)
        assertEquals("2026-09-01 bench 60x8\n2026-09-01 row 50x8\n2026-09-01 squat 100x5\n", remote.content)
    }

    @Test fun conflictsGiveUpAfterFourAttempts() = runTest {
        val remote = object : LogBackend {
            var attempts = 0
            override suspend fun fetch() = LogFile("2026-09-01 bench 60x8\n", "v")
            override suspend fun put(content: String, version: String?, message: String): String? {
                attempts++; throw ConflictException("always stale")
            }
        }
        val sleeps = mutableListOf<Long>()
        val r = LogSync(MemoryStore(), { remote }, { sleeps.add(it) }).perform(log("2026-09-01", squat(100.0)), dest)
        assertEquals(CommitOutcome.FAILED, r.outcome)
        assertEquals(4, remote.attempts)
        assertEquals(3, sleeps.size)
    }

    @Test fun nothingIsWrittenOverUnreadableLines() = runTest {
        val remote = FakeBackend("2026-09-01 bench 60x8\n# my notes\n")
        val r = sync(remote).perform(log("2026-09-01", squat(100.0)), dest)
        assertEquals(CommitOutcome.FAILED, r.outcome)
        assertTrue(r.status, r.status.contains("line 2: # my notes"))
        assertEquals(0, remote.puts)
    }

    @Test fun aMissingFileIsNotRecreatedWhenThisPhoneHasHistory() = runTest {
        val remote = FakeBackend("2026-09-01 bench 60x8\n")
        val s = sync(remote)
        s.load(dest)
        remote.content = null
        val r = s.perform(log("2026-09-02", squat(100.0)), dest)
        assertEquals(CommitOutcome.FAILED, r.outcome)
        assertTrue(r.status, r.status.startsWith("No file at training.md"))
        assertEquals(0, remote.puts)
    }

    @Test fun aMissingFileIsCreatedWhenThereIsNoHistory() = runTest {
        val remote = FakeBackend(null)
        val r = sync(remote).perform(log("2026-09-02", squat(100.0)), dest)
        assertEquals(CommitOutcome.PUSHED, r.outcome)
        assertEquals("2026-09-02 squat 100x5\n", remote.content)
    }

    @Test fun offlineWritesQueueAndReplayOldestFirst() = runTest {
        val remote = FakeBackend("2026-09-01 bench 60x8\n")
        val store = MemoryStore()
        val s = sync(remote, store)
        s.load(dest)
        remote.offline = true
        assertEquals(CommitOutcome.QUEUED, s.perform(log("2026-09-02", squat(100.0)), dest).outcome)
        assertEquals(CommitOutcome.QUEUED, s.perform(log("2026-09-02", squat(105.0)), dest).outcome)
        assertEquals(2, s.pending(dest).size)
        // The screen shows them meanwhile.
        assertEquals(105.0, s.visibleSessions(dest).last().exercises.single().sets[0].weight!!, 0.0)
        // A fresh engine (the app was killed) reads the queue back.
        remote.offline = false
        val again = sync(remote, store)
        again.load(dest)
        assertEquals(0, again.pending(dest).size)
        assertEquals("2026-09-01 bench 60x8\n\n2026-09-02 squat 105x5\n", remote.content)
        assertEquals(2, remote.puts)
    }

    @Test fun aNewWriteWaitsBehindTheQueue() = runTest {
        val remote = FakeBackend("2026-09-01 bench 60x8\n")
        val s = sync(remote)
        remote.offline = true
        s.perform(log("2026-09-02", squat(100.0)), dest)
        remote.offline = false
        val r = s.perform(PendingWrite(Operation.Delete("squat"), "2026-09-02", "Delete"), dest)
        assertEquals(CommitOutcome.PUSHED, r.outcome)
        // The queued log landed first, then the delete: the squat is gone, not resurrected.
        assertEquals("2026-09-01 bench 60x8\n", remote.content)
    }

    @Test fun aRefusedWritePausesTheQueueWithoutLosingIt() = runTest {
        val remote = FakeBackend("2026-09-01 bench 60x8\n")
        val s = sync(remote)
        remote.offline = true
        s.perform(log("2026-09-02", squat(100.0)), dest)
        remote.offline = false
        remote.content = "2026-09-01 bench 60x8\nbroken line\n"
        val r = s.load(dest)
        assertTrue(r.status, r.status.startsWith("Sync paused"))
        assertEquals(1, s.pending(dest).size)
    }

    @Test fun aQueueBelongsToItsDestination() = runTest {
        val a = FakeBackend("2026-09-01 bench 60x8\n")
        val b = FakeBackend("2026-09-01 row 50x8\n")
        val other = FileDestination.drive("another-account", "training.md")
        val s = LogSync(MemoryStore(), { if (it == dest) a else b }, {})
        a.offline = true
        s.perform(log("2026-09-02", squat(100.0)), dest)
        s.load(other)
        assertEquals("2026-09-01 row 50x8\n", b.content)
        assertEquals(1, s.pending(dest).size)
        assertEquals(0, s.pending(other).size)
    }

    @Test fun aCRLFFileStaysCRLFAndUntouchedLinesStayByteForByte() = runTest {
        val file = "2026-08-30 bench press 60x5  60x5\r\n2026-08-30 Squat 100x5 belt\r\n"
        val remote = FakeBackend(file)
        sync(remote).perform(log("2026-08-31", squat(100.0)), dest)
        assertEquals(file + "\r\n2026-08-31 squat 100x5\r\n", remote.content)
    }

    @Test fun anUnreadableStoredQueueIsSetAsideNotOverwritten() = runTest {
        val store = MemoryStore()
        store.putString(dest.key(FileDestination.Kind.PENDING), "{garbage")
        val remote = FakeBackend("")
        val s = sync(remote, store)
        assertEquals(0, s.pending(dest).size)
        assertEquals("{garbage", store.getString(dest.key(FileDestination.Kind.PENDING) + "|unreadable"))
    }
}
