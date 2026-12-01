package app.getgrepp.data

import app.getgrepp.core.ConflictException
import app.getgrepp.core.LogBackend
import app.getgrepp.core.LogFile
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.net.URLEncoder
import java.util.Base64

/**
 * The log in a GitHub repo, through the Contents API, with a fine-grained
 * personal access token (Contents: read and write, on the one repo).
 * Port of LiftLog/GitHubService.swift; the blob sha is the version.
 */
class GitHubBackend(
    private val http: Http,
    private val owner: String,
    private val repo: String,
    private val branch: String,
    private val path: String,
    private val token: String,
) : LogBackend {

    companion object {
        private val json = Json { ignoreUnknownKeys = true }
        private fun seg(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

        /** A 409, or a 422 about the sha: written by someone else between the read and the write. */
        fun isConflict(code: Int, body: String) = code == 409 || (code == 422 && body.lowercase().contains("sha"))
    }

    private val contentsUrl: String
        get() = "https://api.github.com/repos/${seg(owner)}/${seg(repo)}/contents/" +
            path.split("/").joinToString("/") { seg(it) }

    private fun headers(accept: String = "application/vnd.github+json") = mapOf(
        "Authorization" to "Bearer $token",
        "Accept" to accept,
        "X-GitHub-Api-Version" to "2022-11-28",
    )

    private fun validated() {
        if (owner.isEmpty() || repo.isEmpty() || path.isEmpty() || token.isEmpty()) {
            throw IllegalStateException("Fill in owner, repo, path and token in Settings.")
        }
    }

    override suspend fun fetch(): LogFile? {
        validated()
        val r = http.execute(HttpRequest("GET", "$contentsUrl?ref=${seg(branch)}", headers()))
        if (r.code == 404) return null
        if (!r.ok) throw HttpStatusException("GitHub", r.code, r.text)
        val o = try {
            json.parseToJsonElement(r.text).jsonObject
        } catch (_: Exception) {
            throw IllegalStateException("Couldn't read GitHub's response.")
        }
        val sha = (o["sha"] as? JsonPrimitive)?.contentOrNull ?: throw IllegalStateException("Couldn't read GitHub's response.")
        val size = (o["size"] as? JsonPrimitive)?.longOrNull ?: 0
        val b64 = ((o["content"] as? JsonPrimitive)?.contentOrNull ?: "").replace("\n", "")
        val bytes: ByteArray = if (b64.isEmpty() && size > 0) {
            // Over 1 MB the contents API sends no content; the blob has it.
            blob(sha)
        } else {
            try {
                Base64.getDecoder().decode(b64)
            } catch (_: IllegalArgumentException) {
                throw IllegalStateException("Couldn't read GitHub's response.")
            }
        }
        if (size != 0L && bytes.size.toLong() != size) throw IllegalStateException("Couldn't read GitHub's response.")
        val text = Utf8.decode(bytes) ?: throw NotTextException(path, "GitHub")
        return LogFile(text, sha)
    }

    private suspend fun blob(sha: String): ByteArray {
        val r = http.execute(
            HttpRequest("GET", "https://api.github.com/repos/${seg(owner)}/${seg(repo)}/git/blobs/$sha", headers("application/vnd.github.raw+json")),
        )
        if (!r.ok) throw HttpStatusException("GitHub", r.code, r.text)
        return r.body
    }

    override suspend fun put(content: String, version: String?, message: String): String? {
        validated()
        val body = buildJsonObject {
            put("message", message)
            put("content", Base64.getEncoder().encodeToString(content.toByteArray(Charsets.UTF_8)))
            put("branch", branch)
            if (version != null) put("sha", version)
        }.toString().toByteArray()
        val r = http.execute(HttpRequest("PUT", contentsUrl, headers(), body, "application/json"))
        if (!r.ok) {
            if (isConflict(r.code, r.text)) throw ConflictException("GitHub ${r.code}: ${r.text.take(200)}")
            throw HttpStatusException("GitHub", r.code, r.text)
        }
        return try {
            (json.parseToJsonElement(r.text).jsonObject["content"]?.jsonObject?.get("sha") as? JsonPrimitive)?.contentOrNull
        } catch (_: Exception) {
            null
        }
    }
}
