package app.getgrepp

import app.getgrepp.core.ConflictException
import app.getgrepp.core.ExerciseEntry
import app.getgrepp.core.FileDestination
import app.getgrepp.core.LogSync
import app.getgrepp.core.MemoryStore
import app.getgrepp.core.PendingWrite
import app.getgrepp.core.WorkoutParser
import app.getgrepp.data.AccessTokens
import app.getgrepp.data.DriveBackend
import app.getgrepp.data.DriveLayout
import app.getgrepp.data.Http
import app.getgrepp.data.HttpRequest
import app.getgrepp.data.HttpResponse
import app.getgrepp.data.NotTextException
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.IOException
import java.net.URI
import java.net.URLDecoder

/**
 * A tiny Google Drive in memory: enough of files.list (the query forms the
 * app sends), files.get, alt=media, folder create, multipart create, media
 * PATCH and about, to run the backend against.
 */
class FakeDrive : Http {
    data class Item(
        val id: String, val name: String, val parent: String, val folder: Boolean,
        var bytes: ByteArray = ByteArray(0), var version: Long = 1, val createdTime: String, var trashed: Boolean = false,
        val mimeType: String = "",
    )

    val items = mutableListOf<Item>()
    val requests = mutableListOf<HttpRequest>()
    var token = "good"
    var offline = false
    private var clock = 0
    private var nextId = 0

    fun time() = "2026-01-01T00:00:%02d.000Z".format(clock++)

    fun add(name: String, parent: String, folder: Boolean, text: String = "", id: String? = null, createdTime: String? = null): Item =
        Item(id ?: "id${nextId++}", name, parent, folder, text.toByteArray(), 1, createdTime ?: time(),
            mimeType = if (folder) DriveLayout.FOLDER_TYPE else "text/markdown").also { items.add(it) }

    fun file(name: String) = items.single { !it.folder && it.name == name && !it.trashed }

    private fun ok(body: String) = HttpResponse(200, body.toByteArray())
    private fun meta(i: Item) = buildJsonObject { put("id", i.id); put("version", i.version.toString()) }.toString()

    private fun query(url: String): Map<String, String> =
        URI(url).rawQuery?.split("&")?.associate {
            val (k, v) = it.split("=", limit = 2)
            k to URLDecoder.decode(v, "UTF-8")
        } ?: emptyMap()

    /** Parses only the exact query text DriveLayout.query builds. */
    private val q = Regex("""^name = '((?:[^'\\]|\\.)*)' and '((?:[^'\\]|\\.)*)' in parents and mimeType (=|!=) '([^']*)' and trashed = false$""")
    private fun unescape(s: String) = s.replace("\\'", "'").replace("\\\\", "\\")

    override suspend fun execute(request: HttpRequest): HttpResponse {
        if (offline) throw IOException("offline")
        requests.add(request)
        if (request.headers["Authorization"] != "Bearer $token") return HttpResponse(401, "{}".toByteArray())
        val uri = URI(request.url)
        val path = uri.path
        val params = query(request.url)
        return when {
            request.method == "GET" && path == "/drive/v3/about" ->
                ok("""{"user":{"permissionId":"perm-1","emailAddress":"lifter@example.com","displayName":"Lifter"}}""")
            request.method == "GET" && path == "/drive/v3/files" -> {
                val m = q.matchEntire(params["q"]!!) ?: error("unexpected query ${params["q"]}")
                val name = unescape(m.groupValues[1]); val parent = unescape(m.groupValues[2]); val folder = m.groupValues[3] == "="
                assertEquals(DriveLayout.FOLDER_TYPE, m.groupValues[4])
                val found = items.filter { it.name == name && it.parent == parent && it.folder == folder && !it.trashed }
                ok(buildJsonObject {
                    put("files", buildJsonArray { found.forEach { add(buildJsonObject { put("id", it.id); put("createdTime", it.createdTime) }) } })
                }.toString())
            }
            request.method == "GET" && path.startsWith("/drive/v3/files/") -> {
                val item = items.firstOrNull { it.id == path.removePrefix("/drive/v3/files/") } ?: return HttpResponse(404, "{}".toByteArray())
                if (params["alt"] == "media") HttpResponse(200, item.bytes) else ok(meta(item))
            }
            request.method == "POST" && path == "/drive/v3/files" -> {
                val o = Json.parseToJsonElement(String(request.body!!)).jsonObject
                assertEquals(DriveLayout.FOLDER_TYPE, o["mimeType"]!!.jsonPrimitive.content)
                val parent = (o["parents"] as JsonArray)[0].jsonPrimitive.content
                val made = add(o["name"]!!.jsonPrimitive.content, parent, folder = true)
                ok(buildJsonObject { put("id", made.id); put("createdTime", made.createdTime) }.toString())
            }
            request.method == "POST" && path == "/upload/drive/v3/files" -> {
                assertEquals("multipart", params["uploadType"])
                val boundary = request.contentType!!.substringAfter("boundary=")
                val parts = String(request.body!!, Charsets.UTF_8).split("--$boundary")
                val metaJson = parts[1].substringAfter("\r\n\r\n").removeSuffix("\r\n")
                val media = parts[2].substringAfter("\r\n\r\n").removeSuffix("\r\n")
                val o = Json.parseToJsonElement(metaJson).jsonObject
                assertEquals("text/markdown", o["mimeType"]!!.jsonPrimitive.content)
                val made = add(o["name"]!!.jsonPrimitive.content, (o["parents"] as JsonArray)[0].jsonPrimitive.content, folder = false, text = media)
                ok(meta(made))
            }
            request.method == "PATCH" && path.startsWith("/upload/drive/v3/files/") -> {
                assertEquals("media", params["uploadType"])
                val item = items.first { it.id == path.removePrefix("/upload/drive/v3/files/") }
                item.bytes = request.body!!
                item.version++
                ok(meta(item))
            }
            else -> error("unexpected ${request.method} ${request.url}")
        }
    }
}

class FakeTokens(private val drive: FakeDrive) : AccessTokens {
    var current = "stale"
    var refreshes = 0
    override suspend fun current() = current
    override suspend fun refreshed(): String { refreshes++; current = drive.token; return current }
}

class DriveBackendTest {

    @Test fun queriesMatchTheIOSLayout() {
        assertEquals(
            "name = 'Grepp' and 'root' in parents and mimeType = 'application/vnd.google-apps.folder' and trashed = false",
            DriveLayout.query("Grepp", "root", folder = true),
        )
        assertEquals(
            "name = 'it\\'s a \\\\ test.md' and 'abc' in parents and mimeType != 'application/vnd.google-apps.folder' and trashed = false",
            DriveLayout.query("it's a \\ test.md", "abc", folder = false),
        )
        assertEquals(listOf("notes", "goals.md"), DriveLayout.components("./notes//goals.md"))
        assertTrue(DriveLayout.components("../x.md").isEmpty())
    }

    @Test fun theOldestWinsAndTheSmallerIdBreaksATie() {
        val items = listOf(
            DriveLayout.Item("b", "2026-01-02T00:00:00.000Z"),
            DriveLayout.Item("z", "2026-01-01T00:00:00.000Z"),
            DriveLayout.Item("a", "2026-01-01T00:00:00.000Z"),
        )
        assertEquals("a", DriveLayout.pick(items)!!.id)
        assertNull(DriveLayout.pick(emptyList()))
    }

    @Test fun aFirstWriteCreatesTheFolderAndTheFile() = runTest {
        val drive = FakeDrive()
        val backend = DriveBackend(drive, FakeTokens(drive).apply { current = "good" }, "training.md")
        assertNull(backend.fetch())
        val v = backend.put("2026-09-01 squat 100x5\n", null, "Log")
        val folder = drive.items.single { it.folder }
        assertEquals("Grepp", folder.name)
        assertEquals("root", folder.parent)
        val f = drive.file("training.md")
        assertEquals(folder.id, f.parent)
        assertEquals("2026-09-01 squat 100x5\n", String(f.bytes))
        assertEquals(f.version.toString(), v)
        assertEquals("2026-09-01 squat 100x5\n", backend.fetch()!!.content)
    }

    @Test fun subfoldersAreFoldersInsideGrepp() = runTest {
        val drive = FakeDrive()
        val backend = DriveBackend(drive, FakeTokens(drive).apply { current = "good" }, "logs/2026/training.md")
        backend.put("x\n", null, "m")
        val grepp = drive.items.single { it.name == "Grepp" }
        val logs = drive.items.single { it.name == "logs" }
        val y = drive.items.single { it.name == "2026" }
        assertEquals(grepp.id, logs.parent)
        assertEquals(logs.id, y.parent)
        assertEquals(y.id, drive.file("training.md").parent)
    }

    @Test fun anUpdateWritesWithTheVersionItRead() = runTest {
        val drive = FakeDrive()
        val folder = drive.add("Grepp", "root", folder = true)
        drive.add("training.md", folder.id, folder = false, text = "2026-09-01 squat 100x5\n")
        val backend = DriveBackend(drive, FakeTokens(drive).apply { current = "good" }, "training.md")
        val read = backend.fetch()!!
        assertEquals("1", read.version)
        assertEquals("2", backend.put("new\n", read.version, "m"))
        val patch = drive.requests.last()
        assertEquals("PATCH", patch.method)
        assertTrue(patch.url, patch.url.startsWith("https://www.googleapis.com/upload/drive/v3/files/"))
        assertTrue(patch.url.contains("uploadType=media"))
        assertEquals("text/markdown", patch.contentType)
    }

    @Test fun aChangedVersionIsAConflictAndNothingIsWritten() = runTest {
        val drive = FakeDrive()
        val folder = drive.add("Grepp", "root", folder = true)
        val f = drive.add("training.md", folder.id, folder = false, text = "a\n")
        val backend = DriveBackend(drive, FakeTokens(drive).apply { current = "good" }, "training.md")
        val read = backend.fetch()!!
        f.version = 7
        try {
            backend.put("b\n", read.version, "m"); fail("expected a conflict")
        } catch (_: ConflictException) {
        }
        assertEquals("a\n", String(f.bytes))
        assertTrue(drive.requests.none { it.method == "PATCH" })
    }

    @Test fun aCreateOverAFileMadeMeanwhileIsAConflict() = runTest {
        val drive = FakeDrive()
        val backend = DriveBackend(drive, FakeTokens(drive).apply { current = "good" }, "training.md")
        assertNull(backend.fetch())
        val folder = drive.add("Grepp", "root", folder = true)
        drive.add("training.md", folder.id, folder = false, text = "theirs\n")
        try {
            backend.put("mine\n", null, "m"); fail("expected a conflict")
        } catch (_: ConflictException) {
        }
        assertEquals("theirs\n", String(drive.file("training.md").bytes))
    }

    @Test fun theOldestOfTwoFoldersAndTwoFilesIsUsed() = runTest {
        val drive = FakeDrive()
        val newer = drive.add("Grepp", "root", folder = true, createdTime = "2026-03-01T00:00:00.000Z")
        val older = drive.add("Grepp", "root", folder = true, createdTime = "2026-02-01T00:00:00.000Z")
        drive.add("training.md", newer.id, folder = false, text = "wrong folder\n")
        drive.add("training.md", older.id, folder = false, text = "newer file\n", createdTime = "2026-02-03T00:00:00.000Z")
        drive.add("training.md", older.id, folder = false, text = "the log\n", createdTime = "2026-02-02T00:00:00.000Z")
        assertEquals("the log\n", DriveBackend(drive, FakeTokens(drive).apply { current = "good" }, "training.md").fetch()!!.content)
    }

    @Test fun a401RefreshesOnceAndRetries() = runTest {
        val drive = FakeDrive()
        val tokens = FakeTokens(drive)
        assertNull(DriveBackend(drive, tokens, "training.md").fetch())
        assertEquals(1, tokens.refreshes)
    }

    @Test fun bytesThatArentUTF8AreAnErrorNotALossyRead() = runTest {
        val drive = FakeDrive()
        val folder = drive.add("Grepp", "root", folder = true)
        drive.add("training.md", folder.id, folder = false).bytes = byteArrayOf(0x32, 0x30, 0xC3.toByte(), 0x28)
        try {
            DriveBackend(drive, FakeTokens(drive).apply { current = "good" }, "training.md").fetch(); fail("expected an error")
        } catch (_: NotTextException) {
        }
    }

    @Test fun theVersionIsReadBeforeTheContent() = runTest {
        val drive = FakeDrive()
        val folder = drive.add("Grepp", "root", folder = true)
        drive.add("training.md", folder.id, folder = false, text = "x\n")
        DriveBackend(drive, FakeTokens(drive).apply { current = "good" }, "training.md").fetch()
        val gets = drive.requests.filter { it.url.contains("/files/id") }.map { it.url }
        assertTrue(gets.toString(), gets[0].contains("fields=") && gets[1].contains("alt=media"))
    }

    @Test fun aboutGivesTheAccountId() = runTest {
        val drive = FakeDrive()
        val a = DriveBackend.about(drive, FakeTokens(drive).apply { current = "good" })
        assertEquals("perm-1", a.permissionId)
        assertEquals("lifter@example.com", a.email)
        assertTrue(java.net.URLDecoder.decode(drive.requests.last().url, "UTF-8").endsWith("/about?fields=user(permissionId,emailAddress,displayName)"))
    }

    @Test fun offlineIsAnIOExceptionSoTheWriteQueues() = runTest {
        val drive = FakeDrive()
        val tokens = FakeTokens(drive).apply { current = "good" }
        val dest = FileDestination.drive("perm-1", "training.md")
        val sync = LogSync(MemoryStore(), { DriveBackend(drive, tokens, it.path) }, {})
        drive.offline = true
        val e = ExerciseEntry("squat", listOf(WorkoutParser.parseSet("100x5")!!))
        val r = sync.perform(PendingWrite.upsert(e, "2026-09-01", "Log"), dest)
        assertEquals(app.getgrepp.core.CommitOutcome.QUEUED, r.outcome)
        drive.offline = false
        sync.load(dest)
        assertEquals("2026-09-01 squat 100x5\n", String(drive.file("training.md").bytes))
        assertEquals(0, sync.pending(dest).size)
    }

    @Test fun endToEndAConflictingWriteFromTheIPhoneIsKept() = runTest {
        val drive = FakeDrive()
        val folder = drive.add("Grepp", "root", folder = true)
        val f = drive.add("training.md", folder.id, folder = false, text = "2026-09-01 bench 60x8\n")
        val tokens = FakeTokens(drive).apply { current = "good" }
        var interfered = false
        // The iPhone writes between our read and our write, once.
        val http = Http { req ->
            if (!interfered && req.method == "GET" && req.url.contains("in%20parents") && drive.requests.count { it.url.contains("alt=media") } == 1) {
                interfered = true
                f.bytes = "2026-09-01 bench 60x8\n2026-09-01 row 50x8\n".toByteArray(); f.version++
            }
            drive.execute(req)
        }
        val dest = FileDestination.drive("perm-1", "training.md")
        val sync = LogSync(MemoryStore(), { DriveBackend(http, tokens, it.path) }, {})
        val e = ExerciseEntry("squat", listOf(WorkoutParser.parseSet("100x5")!!))
        val r = sync.perform(PendingWrite.upsert(e, "2026-09-01", "Log"), dest)
        assertEquals(r.status, app.getgrepp.core.CommitOutcome.PUSHED, r.outcome)
        assertTrue(interfered)
        assertEquals("2026-09-01 bench 60x8\n2026-09-01 row 50x8\n2026-09-01 squat 100x5\n", String(f.bytes))
    }
}
