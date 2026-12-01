package app.getgrepp.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.util.concurrent.TimeUnit

/** One HTTP exchange, small enough to fake in a unit test. */
data class HttpRequest(
    val method: String,
    val url: String,
    val headers: Map<String, String> = emptyMap(),
    val body: ByteArray? = null,
    val contentType: String? = null,
)

class HttpResponse(val code: Int, val body: ByteArray, val headers: Map<String, String> = emptyMap()) {
    val text: String get() = String(body, Charsets.UTF_8)
    val ok: Boolean get() = code in 200..299
}

/** Throws [IOException] when the network can't be reached; any status code is a response. */
fun interface Http {
    suspend fun execute(request: HttpRequest): HttpResponse
}

class OkHttpTransport(
    private val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .build(),
) : Http {
    override suspend fun execute(request: HttpRequest): HttpResponse = withContext(Dispatchers.IO) {
        val body = request.body?.toRequestBody(request.contentType?.toMediaTypeOrNull())
        val builder = Request.Builder().url(request.url).method(request.method, body)
        // Never a cached copy: a stale version is a conflict waiting to happen.
        builder.header("Cache-Control", "no-cache")
        request.headers.forEach { (k, v) -> builder.header(k, v) }
        client.newCall(builder.build()).execute().use { r ->
            HttpResponse(r.code, r.body?.bytes() ?: ByteArray(0), r.headers.associate { it.first.lowercase() to it.second })
        }
    }
}

/** A server answered with an error the user may need to act on. Not an IOException: not "offline". */
class HttpStatusException(val service: String, val code: Int, val body: String) :
    Exception("$service $code: ${body.take(300)}")

/** The bytes aren't UTF-8. Never decoded lossily: a save would write the damage back. */
class NotTextException(path: String, where: String) :
    Exception("$path in $where isn't UTF-8 text, so it wasn't read and nothing will be saved over it. Re-save it as UTF-8.")

object Utf8 {
    /** Strict UTF-8 decoding: null when the bytes aren't valid UTF-8. */
    fun decode(bytes: ByteArray): String? = try {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes))
            .toString()
    } catch (_: CharacterCodingException) {
        null
    }
}
