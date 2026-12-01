package app.getgrepp.data

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/**
 * Google's OAuth sign-in for Drive, done by hand: authorization code with
 * PKCE in a Custom Tab, a fresh `state` per attempt, an installed-app client
 * with no secret. Port of `GoogleOAuth` in LiftLog/Core/GoogleDrive.swift.
 * The pure parts take strings so they run in unit tests.
 */
object GoogleOAuth {
    const val SCOPE = "https://www.googleapis.com/auth/drive.file"
    const val AUTHORIZE = "https://accounts.google.com/o/oauth2/v2/auth"
    const val TOKEN = "https://oauth2.googleapis.com/token"
    const val REVOKE = "https://oauth2.googleapis.com/revoke"

    sealed class CallbackError(message: String) : Exception(message) {
        class WrongDestination : CallbackError("That wasn't Google's answer to this sign-in.")
        class StateMismatch : CallbackError("That sign-in answer was for another attempt. Try again.")
        class Denied : CallbackError("Google sign-in was cancelled.")
        class NoDriveScope : CallbackError("Drive access was unticked, so Grepp can't keep your log there. Sign in again and allow it.")
    }

    /** `1234-abc.apps.googleusercontent.com` → `com.googleusercontent.apps.1234-abc`. */
    fun redirectScheme(clientId: String): String? {
        val suffix = ".apps.googleusercontent.com"
        val id = clientId.trim()
        if (!id.endsWith(suffix)) return null
        val name = id.removeSuffix(suffix)
        if (name.isEmpty() || !name.all { it.isLetterOrDigit() || it == '-' }) return null
        return "com.googleusercontent.apps.$name"
    }

    fun redirectUri(clientId: String): String? = redirectScheme(clientId)?.let { "$it:/oauth2redirect" }

    private val random = SecureRandom()

    /** 32 random bytes, URL-safe base64 without padding: a `state` or a PKCE verifier (43 chars). */
    fun randomToken(): String = ByteArray(32).also { random.nextBytes(it) }.let(::base64Url)

    fun challenge(verifier: String): String =
        base64Url(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.US_ASCII)))

    private fun base64Url(b: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(b)

    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

    fun authorizeUrl(clientId: String, state: String, verifier: String): String? {
        val redirect = redirectUri(clientId) ?: return null
        val q = listOf(
            "client_id" to clientId.trim(),
            "redirect_uri" to redirect,
            "response_type" to "code",
            "scope" to SCOPE,
            "state" to state,
            "code_challenge" to challenge(verifier),
            "code_challenge_method" to "S256",
            "access_type" to "offline",
            "prompt" to "consent",
        ).joinToString("&") { (k, v) -> "$k=${enc(v)}" }
        return "$AUTHORIZE?$q"
    }

    /** The parts of a redirect URI, without android.net.Uri, so the checks run on the JVM. */
    data class Callback(val scheme: String?, val host: String?, val path: String?, val query: Map<String, String>)

    fun parseCallback(uri: String): Callback {
        val schemeEnd = uri.indexOf(':')
        val scheme = if (schemeEnd > 0) uri.substring(0, schemeEnd) else null
        var rest = if (schemeEnd > 0) uri.substring(schemeEnd + 1) else uri
        val fragment = rest.indexOf('#')
        if (fragment >= 0) rest = rest.substring(0, fragment)
        val qi = rest.indexOf('?')
        val beforeQuery = if (qi >= 0) rest.substring(0, qi) else rest
        val query = if (qi >= 0) rest.substring(qi + 1) else ""
        var host: String? = null
        var path = beforeQuery
        if (beforeQuery.startsWith("//")) {
            val slash = beforeQuery.indexOf('/', 2)
            host = if (slash >= 0) beforeQuery.substring(2, slash) else beforeQuery.substring(2)
            path = if (slash >= 0) beforeQuery.substring(slash) else ""
        }
        val params = LinkedHashMap<String, String>()
        for (pair in query.split("&")) {
            if (pair.isEmpty()) continue
            val eq = pair.indexOf('=')
            val k = java.net.URLDecoder.decode(if (eq >= 0) pair.substring(0, eq) else pair, "UTF-8")
            val v = if (eq >= 0) java.net.URLDecoder.decode(pair.substring(eq + 1), "UTF-8") else ""
            if (k !in params) params[k] = v
        }
        return Callback(scheme, host, path, params)
    }

    /** The code from Google's redirect, once it's this app's redirect, answers this attempt and grants Drive. */
    fun code(callback: String, clientId: String, expectedState: String): String {
        val redirect = redirectUri(clientId) ?: throw CallbackError.WrongDestination()
        val expected = parseCallback(redirect)
        val got = parseCallback(callback)
        if (got.scheme?.lowercase() != expected.scheme?.lowercase() || !got.host.isNullOrEmpty() || got.path != expected.path) {
            throw CallbackError.WrongDestination()
        }
        val state = got.query["state"]
        if (state == null || expectedState.isEmpty() || !MessageDigest.isEqual(state.toByteArray(), expectedState.toByteArray())) {
            throw CallbackError.StateMismatch()
        }
        if (got.query["error"] != null) throw CallbackError.Denied()
        val code = got.query["code"]
        if (code.isNullOrEmpty()) throw CallbackError.Denied()
        val granted = got.query["scope"]
        if (granted != null && SCOPE !in granted.split(" ")) throw CallbackError.NoDriveScope()
        return code
    }

    fun grantsDrive(scopes: String?): Boolean = scopes == null || SCOPE in scopes.split(" ")

    data class TokenResponse(val accessToken: String, val expiresIn: Long, val refreshToken: String?, val scope: String?)

    private val json = Json { ignoreUnknownKeys = true }

    fun parseTokenResponse(text: String): TokenResponse {
        val o = json.parseToJsonElement(text).jsonObject
        fun s(k: String) = (o[k] as? JsonPrimitive)?.contentOrNull
        return TokenResponse(
            accessToken = s("access_token") ?: throw IllegalStateException("Google sent no access token."),
            expiresIn = (o["expires_in"] as? JsonPrimitive)?.longOrNull ?: 3600,
            refreshToken = s("refresh_token"),
            scope = s("scope"),
        )
    }

    fun form(vararg pairs: Pair<String, String>): ByteArray =
        pairs.joinToString("&") { (k, v) -> "${enc(k)}=${enc(v)}" }.toByteArray()

    fun exchangeRequest(clientId: String, code: String, verifier: String) = HttpRequest(
        "POST", TOKEN,
        body = form(
            "client_id" to clientId.trim(), "code" to code, "code_verifier" to verifier,
            "grant_type" to "authorization_code", "redirect_uri" to (redirectUri(clientId) ?: ""),
        ),
        contentType = "application/x-www-form-urlencoded",
    )

    fun refreshRequest(clientId: String, refreshToken: String) = HttpRequest(
        "POST", TOKEN,
        body = form("client_id" to clientId.trim(), "refresh_token" to refreshToken, "grant_type" to "refresh_token"),
        contentType = "application/x-www-form-urlencoded",
    )
}

/** The refresh token was revoked or expired: sign in again. Not an IOException. */
class SignedOutException : Exception("Google Drive needs you to sign in again (Settings).")

/**
 * Access tokens from a stored refresh token. The access token lives in
 * memory only; the refresh token is kept encrypted by [SecretStore].
 */
class GoogleTokens(
    private val http: Http,
    private val clientId: String,
    private val refreshToken: () -> String?,
    private val now: () -> Long = System::currentTimeMillis,
) : AccessTokens {
    @Volatile private var access: String? = null
    @Volatile private var expiresAt = 0L

    fun seed(token: String, expiresInSeconds: Long) {
        access = token
        expiresAt = now() + (expiresInSeconds - 60) * 1000
    }

    override suspend fun current(): String {
        val a = access
        if (a != null && now() < expiresAt) return a
        return refreshed()
    }

    override suspend fun refreshed(): String {
        val rt = refreshToken() ?: throw SignedOutException()
        val r = http.execute(GoogleOAuth.refreshRequest(clientId, rt))
        if (r.code == 400 || r.code == 401) throw SignedOutException()
        if (!r.ok) throw HttpStatusException("Google sign-in", r.code, r.text)
        val t = GoogleOAuth.parseTokenResponse(r.text)
        if (!GoogleOAuth.grantsDrive(t.scope)) throw SignedOutException()
        seed(t.accessToken, t.expiresIn)
        return t.accessToken
    }

    fun forget() {
        access = null
        expiresAt = 0
    }
}
