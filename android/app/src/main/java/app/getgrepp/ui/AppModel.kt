package app.getgrepp.ui

import android.app.Application
import android.content.Context
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.getgrepp.BuildConfig
import app.getgrepp.core.CommitOutcome
import app.getgrepp.core.Day
import app.getgrepp.core.ExerciseEntry
import app.getgrepp.core.FileDestination
import app.getgrepp.core.LineRef
import app.getgrepp.core.LogBackend
import app.getgrepp.core.LogSync
import app.getgrepp.core.Operation
import app.getgrepp.core.PendingWrite
import app.getgrepp.core.Session
import app.getgrepp.core.WorkoutParser
import app.getgrepp.data.DriveBackend
import app.getgrepp.data.GitHubBackend
import app.getgrepp.data.GoogleOAuth
import app.getgrepp.data.GoogleTokens
import app.getgrepp.data.HttpRequest
import app.getgrepp.data.HttpStatusException
import app.getgrepp.data.LocalBackend
import app.getgrepp.data.OkHttpTransport
import app.getgrepp.data.PrefsStore
import app.getgrepp.data.SecretStore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.File
import java.time.LocalDate

enum class Storage(val raw: String, val label: String) {
    DRIVE("drive", "Google Drive"), GITHUB("github", "GitHub"), LOCAL("local", "This phone only");

    companion object {
        fun of(raw: String?) = entries.firstOrNull { it.raw == raw }
    }
}

data class UiState(
    val storage: Storage? = null,
    val path: String = "training.md",
    val owner: String = "",
    val repo: String = "",
    val branch: String = "main",
    val hasGitHubToken: Boolean = false,
    val driveAccountId: String? = null,
    val driveEmail: String? = null,
    val driveName: String? = null,
    val sessions: List<Session> = emptyList(),
    val pending: Int = 0,
    val status: String = "",
    val busy: Boolean = false,
    val date: LocalDate = LocalDate.now(),
    val unreadable: List<WorkoutParser.Unreadable> = emptyList(),
) {
    val driveConfigured: Boolean get() = BuildConfig.GOOGLE_CLIENT_ID.isNotBlank()
    val needsSetup: Boolean
        get() = when (storage) {
            null -> true
            Storage.DRIVE -> driveAccountId == null
            Storage.GITHUB -> owner.isBlank() || repo.isBlank() || !hasGitHubToken
            Storage.LOCAL -> false
        }
    val place: String
        get() = when (storage) {
            Storage.DRIVE -> "Google Drive · Grepp/$path"
            Storage.GITHUB -> "$owner/$repo · $branch:$path"
            Storage.LOCAL -> "This phone · $path"
            null -> ""
        }
}

/**
 * The app's state and the one way into the log: every change goes through
 * [LogSync], which merges it onto a fresh read of the file.
 */
class AppModel(app: Application) : AndroidViewModel(app) {
    private val settings = app.getSharedPreferences("settings", Context.MODE_PRIVATE)
    private val secrets = SecretStore(app)
    private val http = OkHttpTransport()
    private val clientId = BuildConfig.GOOGLE_CLIENT_ID.trim()
    private val tokens = GoogleTokens(http, clientId, { secrets.get(REFRESH) })
    private val localRoot = File(app.filesDir, "local")

    private val sync = LogSync(PrefsStore(app.getSharedPreferences("sync", Context.MODE_PRIVATE)), ::backendFor)

    private val _state = MutableStateFlow(readSettings())
    val state: StateFlow<UiState> = _state

    companion object {
        private const val REFRESH = "google_refresh_token"
        private const val GITHUB_TOKEN = "github_token"
        private const val OAUTH_STATE = "oauth_state"
        private const val OAUTH_VERIFIER = "oauth_verifier"
    }

    init {
        showCached()
        refresh()
    }

    private fun readSettings() = UiState(
        storage = Storage.of(settings.getString("storage", null)),
        path = settings.getString("path", "training.md") ?: "training.md",
        owner = settings.getString("owner", "") ?: "",
        repo = settings.getString("repo", "") ?: "",
        branch = settings.getString("branch", "main") ?: "main",
        hasGitHubToken = secrets.get(GITHUB_TOKEN) != null,
        driveAccountId = settings.getString("drive_account", null),
        driveEmail = settings.getString("drive_email", null),
        driveName = settings.getString("drive_name", null),
    )

    /** The log's destination as Settings has it now; null until set up. Taken once per operation. */
    private fun destination(s: UiState = _state.value): FileDestination? = when (s.storage) {
        Storage.DRIVE -> s.driveAccountId?.let { FileDestination.drive(it, s.path) }
        Storage.GITHUB -> if (s.needsSetup) null else FileDestination.github(s.owner, s.repo, s.branch, s.path)
        Storage.LOCAL -> FileDestination.local(s.path)
        null -> null
    }

    private fun backendFor(dest: FileDestination): LogBackend = when (dest.backend) {
        FileDestination.Backend.DRIVE -> {
            // The tokens are the signed-in account's: never send another account's write with them.
            if (settings.getString("drive_account", null) != dest.owner) {
                throw IllegalStateException("Signed in to Google as another account; this write stays queued for its own.")
            }
            DriveBackend(http, tokens, dest.path)
        }
        FileDestination.Backend.GITHUB -> GitHubBackend(http, dest.owner, dest.repo, dest.branch, dest.path, secrets.get(GITHUB_TOKEN) ?: "")
        FileDestination.Backend.LOCAL -> LocalBackend(localRoot, dest.path)
        FileDestination.Backend.ICLOUD -> throw IllegalStateException("iCloud isn't available on Android.")
    }

    private fun showCached() {
        val dest = destination() ?: return _state.update { it.copy(sessions = emptyList(), pending = 0) }
        _state.update { it.copy(sessions = sync.visibleSessions(dest), pending = sync.pending(dest).size) }
    }

    fun refresh() {
        val dest = destination() ?: return
        viewModelScope.launch {
            _state.update { it.copy(busy = true, status = "Loading…") }
            val r = sync.load(dest)
            // Switched meanwhile: what came back is cached for its own file; the screen stays on the new one.
            if (destination() != dest) return@launch _state.update { it.copy(busy = false) }
            _state.update {
                it.copy(sessions = r.sessions, status = r.status, busy = false, unreadable = r.unreadable, pending = sync.pending(dest).size)
            }
        }
    }

    /** Back on screen: sync what's waiting. A clean load with nothing queued isn't repeated. */
    fun flushIfWaiting() {
        val s = _state.value
        if (!s.busy && s.pending > 0) refresh()
    }

    fun setDate(d: LocalDate) = _state.update { it.copy(date = d) }

    // ------------------------------------------------------------ writing

    private fun perform(write: PendingWrite, done: (Boolean) -> Unit = {}) {
        val dest = destination() ?: return done(false)
        viewModelScope.launch {
            _state.update { it.copy(busy = true, status = "Saving…") }
            val r = sync.perform(write, dest)
            _state.update {
                it.copy(busy = false, status = r.status, sessions = sync.visibleSessions(dest), pending = sync.pending(dest).size)
            }
            done(r.outcome != CommitOutcome.FAILED)
        }
    }

    /** Log or edit one exercise on a day. `replacing` is the line an edit came from. */
    fun commit(entry: ExerciseEntry, date: LocalDate, replacing: LineRef?, done: (Boolean) -> Unit = {}) {
        val day = Day.key(date)
        val verb = if (replacing != null) "Edit" else "Log"
        perform(PendingWrite.upsert(entry, day, "$verb ${entry.name} $day", replacing), done)
    }

    fun delete(entry: ExerciseEntry, session: Session, done: (Boolean) -> Unit = {}) {
        val day = session.dateString
        perform(PendingWrite(Operation.Delete(entry.name), day, "Delete ${entry.name} $day", LineRef.of(entry, session)), done)
    }

    fun lastEntry(name: String, before: LocalDate): ExerciseEntry? =
        WorkoutParser.lastEntry(name, _state.value.sessions, before)

    // ------------------------------------------------------------ settings

    private fun saveSetting(k: String, v: String?) {
        settings.edit().apply { if (v == null) remove(k) else putString(k, v) }.commit()
    }

    private fun reloadSettings() {
        val keep = _state.value
        _state.value = readSettings().copy(date = keep.date, status = keep.status)
        showCached()
        refresh()
    }

    fun chooseStorage(storage: Storage) {
        saveSetting("storage", storage.raw)
        reloadSettings()
    }

    fun setPath(path: String) {
        val normalized = FileDestination.normalize(path)
        saveSetting("path", normalized.ifEmpty { "training.md" })
        reloadSettings()
    }

    fun saveGitHub(owner: String, repo: String, branch: String, path: String, token: String?) {
        saveSetting("owner", owner.trim())
        saveSetting("repo", repo.trim())
        saveSetting("branch", branch.trim().ifEmpty { "main" })
        saveSetting("path", FileDestination.normalize(path).ifEmpty { "training.md" })
        if (!token.isNullOrBlank()) secrets.put(GITHUB_TOKEN, token.trim())
        saveSetting("storage", Storage.GITHUB.raw)
        reloadSettings()
    }

    fun forgetGitHubToken() {
        secrets.put(GITHUB_TOKEN, null)
        reloadSettings()
    }

    /** Sample data on this phone, for trying the app (and for screenshots). */
    fun useDemo() {
        val f = File(localRoot, "training.md")
        if (!f.exists()) {
            f.parentFile?.mkdirs()
            f.writeText(DemoData.log(LocalDate.now()))
        }
        saveSetting("path", "training.md")
        chooseStorage(Storage.LOCAL)
    }

    // ------------------------------------------------------------ Google sign-in

    /** The consent page to open in a Custom Tab, with a fresh state and PKCE verifier; null when unconfigured. */
    fun startDriveSignIn(): String? {
        if (clientId.isEmpty()) return null
        val state = GoogleOAuth.randomToken()
        val verifier = GoogleOAuth.randomToken()
        secrets.put(OAUTH_STATE, state)
        secrets.put(OAUTH_VERIFIER, verifier)
        return GoogleOAuth.authorizeUrl(clientId, state, verifier)
    }

    /** Google's redirect came back to the app. */
    fun finishDriveSignIn(callback: String) {
        val expected = secrets.get(OAUTH_STATE) ?: ""
        val verifier = secrets.get(OAUTH_VERIFIER) ?: ""
        // One answer per attempt: a replayed redirect finds nothing to match.
        secrets.put(OAUTH_STATE, null)
        secrets.put(OAUTH_VERIFIER, null)
        viewModelScope.launch {
            _state.update { it.copy(busy = true, status = "Signing in to Google…") }
            try {
                val code = GoogleOAuth.code(callback, clientId, expected)
                val r = http.execute(GoogleOAuth.exchangeRequest(clientId, code, verifier))
                if (!r.ok) throw HttpStatusException("Google sign-in", r.code, r.text)
                val t = GoogleOAuth.parseTokenResponse(r.text)
                if (!GoogleOAuth.grantsDrive(t.scope)) throw GoogleOAuth.CallbackError.NoDriveScope()
                val refresh = t.refreshToken ?: throw IllegalStateException("Google sent no refresh token. Sign in again.")
                secrets.put(REFRESH, refresh)
                tokens.seed(t.accessToken, t.expiresIn)
                val account = DriveBackend.about(http, tokens)
                saveSetting("drive_account", account.permissionId)
                saveSetting("drive_email", account.email)
                saveSetting("drive_name", account.displayName)
                saveSetting("storage", Storage.DRIVE.raw)
                _state.update { it.copy(busy = false, status = "Signed in${account.email?.let { e -> " as $e" } ?: ""}.") }
                reloadSettings()
            } catch (e: Exception) {
                _state.update { it.copy(busy = false, status = e.message ?: e.toString()) }
            }
        }
    }

    fun signOutDrive() {
        val refresh = secrets.get(REFRESH)
        secrets.put(REFRESH, null)
        tokens.forget()
        // The cache and queue stay, keyed by the account: they are that
        // account's, and are only ever sent to it if it signs in again.
        saveSetting("drive_account", null)
        saveSetting("drive_email", null)
        saveSetting("drive_name", null)
        if (refresh != null) {
            viewModelScope.launch {
                try {
                    http.execute(HttpRequest("POST", GoogleOAuth.REVOKE, body = GoogleOAuth.form("token" to refresh), contentType = "application/x-www-form-urlencoded"))
                } catch (_: Exception) {
                }
            }
        }
        reloadSettings()
    }
}
