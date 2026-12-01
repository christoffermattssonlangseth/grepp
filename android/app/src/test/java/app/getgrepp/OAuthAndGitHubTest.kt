package app.getgrepp

import app.getgrepp.core.ConflictException
import app.getgrepp.data.GitHubBackend
import app.getgrepp.data.GoogleOAuth
import app.getgrepp.data.GoogleTokens
import app.getgrepp.data.Http
import app.getgrepp.data.HttpRequest
import app.getgrepp.data.HttpResponse
import app.getgrepp.data.HttpStatusException
import app.getgrepp.data.NotTextException
import app.getgrepp.data.SignedOutException
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.URLDecoder
import java.util.Base64

class OAuthAndGitHubTest {
    private val client = "1234-abc.apps.googleusercontent.com"

    @Test fun redirectIsTheReversedClientId() {
        assertEquals("com.googleusercontent.apps.1234-abc", GoogleOAuth.redirectScheme(client))
        assertEquals("com.googleusercontent.apps.1234-abc:/oauth2redirect", GoogleOAuth.redirectUri(client))
        assertNull(GoogleOAuth.redirectScheme(""))
        assertNull(GoogleOAuth.redirectScheme("evil/x.apps.googleusercontent.com"))
    }

    @Test fun theConsentUrlAsksOnlyForDriveFileWithPKCE() {
        val url = GoogleOAuth.authorizeUrl(client, "st", "verifier")!!
        val q = url.substringAfter('?').split("&").associate { val (k, v) = it.split("="); k to URLDecoder.decode(v, "UTF-8") }
        assertEquals("https://www.googleapis.com/auth/drive.file", q["scope"])
        assertEquals("S256", q["code_challenge_method"])
        assertEquals(GoogleOAuth.challenge("verifier"), q["code_challenge"])
        assertEquals("st", q["state"])
        assertEquals("offline", q["access_type"])
        assertEquals("com.googleusercontent.apps.1234-abc:/oauth2redirect", q["redirect_uri"])
        // RFC 7636 appendix B.
        assertEquals("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", GoogleOAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"))
        assertEquals(43, GoogleOAuth.randomToken().length)
    }

    @Test fun theCallbackIsCheckedBeforeItsCodeIsUsed() {
        val base = "com.googleusercontent.apps.1234-abc:/oauth2redirect"
        assertEquals("c0de", GoogleOAuth.code("$base?state=s1&code=c0de&scope=https://www.googleapis.com/auth/drive.file", client, "s1"))
        fun fails(uri: String, state: String = "s1"): Exception? = try {
            GoogleOAuth.code(uri, client, state); null
        } catch (e: GoogleOAuth.CallbackError) {
            e
        }
        assertTrue(fails("$base?state=other&code=x") is GoogleOAuth.CallbackError.StateMismatch)
        assertTrue(fails("$base?code=x") is GoogleOAuth.CallbackError.StateMismatch)
        assertTrue(fails("$base?state=&code=x", "") is GoogleOAuth.CallbackError.StateMismatch)
        assertTrue(fails("com.evil:/oauth2redirect?state=s1&code=x") is GoogleOAuth.CallbackError.WrongDestination)
        assertTrue(fails("com.googleusercontent.apps.1234-abc://host/oauth2redirect?state=s1&code=x") is GoogleOAuth.CallbackError.WrongDestination)
        assertTrue(fails("$base?state=s1&error=access_denied") is GoogleOAuth.CallbackError.Denied)
        assertTrue(fails("$base?state=s1&code=x&scope=email") is GoogleOAuth.CallbackError.NoDriveScope)
    }

    @Test fun aRevokedRefreshTokenSignsOut() = runTest {
        val http = Http { HttpResponse(400, """{"error":"invalid_grant"}""".toByteArray()) }
        try {
            GoogleTokens(http, client, { "rt" }).refreshed(); fail()
        } catch (_: SignedOutException) {
        }
        try {
            GoogleTokens(http, client, { null }).current(); fail()
        } catch (_: SignedOutException) {
        }
    }

    @Test fun aRefreshSendsNoSecret() = runTest {
        var sent: HttpRequest? = null
        val http = Http { sent = it; HttpResponse(200, """{"access_token":"at","expires_in":3600,"scope":"https://www.googleapis.com/auth/drive.file"}""".toByteArray()) }
        val t = GoogleTokens(http, client, { "rt" })
        assertEquals("at", t.current())
        assertEquals("at", t.current())
        val body = String(sent!!.body!!)
        assertTrue(body, body.contains("grant_type=refresh_token") && !body.contains("secret"))
    }

    // ------------------------------------------------------------------ GitHub

    private fun gh(http: Http) = GitHubBackend(http, "me", "lifts", "main", "logs/training.md", "tok")

    @Test fun gitHubReadsBase64ContentWithItsSha() = runTest {
        val text = "2026-09-01 squat 100x5\n"
        val b64 = Base64.getEncoder().encodeToString(text.toByteArray()).chunked(10).joinToString("\n")
        var url = ""
        val r = gh { url = it.url; HttpResponse(200, """{"sha":"abc","size":${text.length},"content":"$b64"}""".toByteArray()) }.fetch()!!
        assertEquals(text, r.content)
        assertEquals("abc", r.version)
        assertEquals("https://api.github.com/repos/me/lifts/contents/logs/training.md?ref=main", url)
        assertNull(gh { HttpResponse(404, ByteArray(0)) }.fetch())
    }

    @Test fun gitHubRefusesBytesThatArentUTF8() = runTest {
        val b64 = Base64.getEncoder().encodeToString(byteArrayOf(0xFF.toByte(), 0x0A))
        try {
            gh { HttpResponse(200, """{"sha":"abc","size":2,"content":"$b64"}""".toByteArray()) }.fetch(); fail()
        } catch (_: NotTextException) {
        }
    }

    @Test fun gitHubConflictsAre409And422AboutTheSha() = runTest {
        for ((code, body) in listOf(409 to "conflict", 422 to """{"message":"sha wasn't supplied"}""")) {
            try {
                gh { HttpResponse(code, body.toByteArray()) }.put("x", null, "m"); fail()
            } catch (_: ConflictException) {
            }
        }
        try {
            gh { HttpResponse(422, """{"message":"path is invalid"}""".toByteArray()) }.put("x", "s", "m"); fail()
        } catch (e: HttpStatusException) {
            assertEquals(422, e.code)
        }
    }

    @Test fun gitHubWritesWithTheShaItRead() = runTest {
        var body = ""
        val v = gh { body = String(it.body!!); HttpResponse(200, """{"content":{"sha":"new"}}""".toByteArray()) }.put("hé\n", "old", "Log squat")
        assertEquals("new", v)
        assertTrue(body.contains("\"sha\":\"old\""))
        assertTrue(body.contains("\"branch\":\"main\""))
        assertTrue(body.contains(Base64.getEncoder().encodeToString("hé\n".toByteArray())))
    }
}
