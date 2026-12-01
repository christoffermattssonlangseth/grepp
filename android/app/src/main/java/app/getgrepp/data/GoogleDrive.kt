package app.getgrepp.data

import app.getgrepp.core.ConflictException
import app.getgrepp.core.FileDestination
import app.getgrepp.core.LogBackend
import app.getgrepp.core.LogFile
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import java.io.ByteArrayOutputStream
import java.net.URLEncoder
import java.security.SecureRandom

/**
 * Where Grepp's files are in Google Drive — the same on iPhone and Android
 * (LiftLog/Core/GoogleDrive.swift, `DriveLayout`): a folder named `Grepp` at
 * the top of My Drive, and each file at its path inside it. Drive allows two
 * items with one name in a folder; when there are, the oldest is the one
 * (and by id when two were made in the same instant), so every device
 * settles on the same file.
 */
object DriveLayout {
    const val ROOT_FOLDER = "Grepp"
    const val FOLDER_TYPE = "application/vnd.google-apps.folder"
    const val FILE_TYPE = "text/markdown"

    /** A path's parts: folders, then the file's name. Empty for an unusable path. */
    fun components(path: String): List<String> {
        val dest = FileDestination.of(FileDestination.Backend.DRIVE, path = path)
        if (!dest.isValid) return emptyList()
        return dest.path.split("/")
    }

    /** A Drive search for `name` in `parent` (`root` for the top of My Drive). Same text as iOS. */
    fun query(name: String, parent: String, folder: Boolean): String {
        val type = if (folder) "mimeType = '$FOLDER_TYPE'" else "mimeType != '$FOLDER_TYPE'"
        return "name = '${escape(name)}' and '${escape(parent)}' in parents and $type and trashed = false"
    }

    /** Drive's query strings quote with `'` and escape with `\`. */
    fun escape(s: String): String = s.replace("\\", "\\\\").replace("'", "\\'")

    data class Item(val id: String, val createdTime: String?)

    /** The oldest; by id when two share a createdTime. */
    fun pick(items: List<Item>): Item? = items.minWithOrNull { a, b ->
        val x = a.createdTime ?: ""
        val y = b.createdTime ?: ""
        if (x == y) a.id.compareTo(b.id) else x.compareTo(y)
    }
}

/** Access tokens for Drive. `refreshed` forces a new one (after a 401). */
interface AccessTokens {
    suspend fun current(): String
    suspend fun refreshed(): String
}

data class DriveAccount(val permissionId: String, val email: String?, val displayName: String?)

/**
 * The log in Google Drive, read and written through the Drive v3 REST API
 * with the `drive.file` scope. The version token is the file's `version`.
 */
class DriveBackend(
    private val http: Http,
    private val tokens: AccessTokens,
    private val path: String,
) : LogBackend {

    companion object {
        const val API = "https://www.googleapis.com/drive/v3"
        const val UPLOAD = "https://www.googleapis.com/upload/drive/v3"
        private val json = Json { ignoreUnknownKeys = true }

        fun enc(s: String): String = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

        /** The signed-in account: its Drive id keys the cache and queue. Works with drive.file. */
        suspend fun about(http: Http, tokens: AccessTokens): DriveAccount {
            val r = authorized(http, tokens, HttpRequest("GET", "$API/about?fields=${enc("user(permissionId,emailAddress,displayName)")}"))
            if (!r.ok) throw HttpStatusException("Google Drive", r.code, r.text)
            val user = json.parseToJsonElement(r.text).jsonObject["user"]?.jsonObject
                ?: throw IllegalStateException("Google Drive didn't say who is signed in.")
            val id = user.str("permissionId") ?: throw IllegalStateException("Google Drive didn't say who is signed in.")
            return DriveAccount(id, user.str("emailAddress"), user.str("displayName"))
        }

        /** With the bearer token; on a 401, one refresh and one retry. */
        suspend fun authorized(http: Http, tokens: AccessTokens, req: HttpRequest): HttpResponse {
            fun with(token: String) = req.copy(headers = req.headers + ("Authorization" to "Bearer $token"))
            val first = http.execute(with(tokens.current()))
            if (first.code != 401) return first
            return http.execute(with(tokens.refreshed()))
        }

        private fun JsonObject.str(k: String): String? = (this[k] as? JsonPrimitive)?.contentOrNull
    }

    private val name get() = DriveLayout.components(path)

    private suspend fun call(req: HttpRequest): HttpResponse = authorized(http, tokens, req)

    private fun fail(r: HttpResponse): Nothing = throw HttpStatusException("Google Drive", r.code, r.text)

    private suspend fun list(query: String): List<DriveLayout.Item> {
        val out = mutableListOf<DriveLayout.Item>()
        var page: String? = null
        do {
            var url = "$API/files?q=${enc(query)}&spaces=drive&pageSize=100&fields=${enc("nextPageToken,files(id,createdTime)")}"
            if (page != null) url += "&pageToken=${enc(page)}"
            val r = call(HttpRequest("GET", url))
            if (!r.ok) fail(r)
            val o = json.parseToJsonElement(r.text).jsonObject
            o["files"]?.jsonArray?.forEach { f ->
                val fo = f.jsonObject
                fo.str("id")?.let { out.add(DriveLayout.Item(it, fo.str("createdTime"))) }
            }
            page = o.str("nextPageToken")
        } while (page != null)
        return out
    }

    private suspend fun find(name: String, parent: String, folder: Boolean): DriveLayout.Item? =
        DriveLayout.pick(list(DriveLayout.query(name, parent, folder)))

    private suspend fun createFolder(name: String, parent: String): String {
        val body = buildJsonObject {
            put("name", name)
            put("mimeType", DriveLayout.FOLDER_TYPE)
            put("parents", buildJsonArray { add(JsonPrimitive(parent)) })
        }.toString().toByteArray()
        val r = call(HttpRequest("POST", "$API/files?fields=${enc("id,createdTime")}", body = body, contentType = "application/json; charset=UTF-8"))
        if (!r.ok) fail(r)
        return json.parseToJsonElement(r.text).jsonObject.str("id") ?: fail(r)
    }

    /**
     * The folder the file lives in: `Grepp`, then each folder of the path.
     * Null when one is missing and `create` is false. A folder made here is
     * looked up again, so two devices that made one each at once both settle
     * on the older.
     */
    private suspend fun parentFolder(create: Boolean): String? {
        val parts = name
        if (parts.isEmpty()) throw IllegalArgumentException("Set a file path inside the Grepp folder in Settings.")
        var parent = "root"
        for (folder in listOf(DriveLayout.ROOT_FOLDER) + parts.dropLast(1)) {
            val found = find(folder, parent, folder = true)
            parent = when {
                found != null -> found.id
                !create -> return null
                else -> {
                    val made = createFolder(folder, parent)
                    find(folder, parent, folder = true)?.id ?: made
                }
            }
        }
        return parent
    }

    private suspend fun version(id: String): String? {
        val r = call(HttpRequest("GET", "$API/files/$id?fields=${enc("id,version")}"))
        if (r.code == 404) return null
        if (!r.ok) fail(r)
        return json.parseToJsonElement(r.text).jsonObject.str("version")
    }

    override suspend fun fetch(): LogFile? {
        val parent = parentFolder(create = false) ?: return null
        val file = find(name.last(), parent, folder = false) ?: return null
        // The version before the content: a write in between then reads as a
        // conflict on our next write, never as the version of content we lack.
        val version = version(file.id) ?: return null
        val r = call(HttpRequest("GET", "$API/files/${file.id}?alt=media"))
        if (r.code == 404) return null
        if (!r.ok) fail(r)
        val text = Utf8.decode(r.body) ?: throw NotTextException(path, "Google Drive")
        return LogFile(text, version)
    }

    override suspend fun put(content: String, version: String?, message: String): String? {
        val parent = parentFolder(create = true)!!
        val fileName = name.last()
        val existing = find(fileName, parent, folder = false)
        val bytes = content.toByteArray(Charsets.UTF_8)
        if (version == null) {
            // A create: someone made the file since our read.
            if (existing != null) throw ConflictException("Google Drive: $path was created on another device meanwhile.")
            return create(fileName, parent, bytes)
        }
        if (existing == null) throw ConflictException("Google Drive: $path is gone since it was read.")
        val current = version(existing.id) ?: throw ConflictException("Google Drive: $path is gone since it was read.")
        if (current != version) throw ConflictException("Google Drive: $path changed since it was read.")
        val r = call(
            HttpRequest(
                "PATCH", "$UPLOAD/files/${existing.id}?uploadType=media&fields=${enc("id,version")}",
                body = bytes, contentType = DriveLayout.FILE_TYPE,
            ),
        )
        if (!r.ok) fail(r)
        return json.parseToJsonElement(r.text).jsonObject.str("version")
    }

    private suspend fun create(fileName: String, parent: String, bytes: ByteArray): String? {
        val boundary = "grepp" + ByteArray(16).also { SecureRandom().nextBytes(it) }.joinToString("") { "%02x".format(it) }
        val meta = buildJsonObject {
            put("name", fileName)
            put("mimeType", DriveLayout.FILE_TYPE)
            put("parents", buildJsonArray { add(JsonPrimitive(parent)) })
        }.toString()
        val body = ByteArrayOutputStream().apply {
            write("--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n$meta\r\n".toByteArray())
            write("--$boundary\r\nContent-Type: ${DriveLayout.FILE_TYPE}; charset=UTF-8\r\n\r\n".toByteArray())
            write(bytes)
            write("\r\n--$boundary--\r\n".toByteArray())
        }.toByteArray()
        val r = call(
            HttpRequest(
                "POST", "$UPLOAD/files?uploadType=multipart&fields=${enc("id,version")}",
                body = body, contentType = "multipart/related; boundary=$boundary",
            ),
        )
        if (!r.ok) fail(r)
        val made = json.parseToJsonElement(r.text).jsonObject
        // Another device created the file in the same moment and theirs is
        // older: theirs is the log. Retry, which merges this write onto it.
        val winner = find(fileName, parent, folder = false)
        if (winner != null && winner.id != made.str("id")) {
            throw ConflictException("Google Drive: $path was created on another device at the same time.")
        }
        return made.str("version")
    }
}
