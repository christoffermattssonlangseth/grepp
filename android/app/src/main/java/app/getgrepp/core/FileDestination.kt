package app.getgrepp.core

/**
 * One file, wherever it lives. Port of LiftLog/Core/FileDestination.swift.
 * Everything the phone keeps about a file — its cached content and the
 * writes queued for it — is keyed by this, so a change of repo, branch,
 * path, backend or Google account never replays one file's writes into
 * another.
 */
data class FileDestination private constructor(
    val backend: Backend,
    /** GitHub: the repo owner. Google Drive: the signed-in account's Drive id (permissionId). */
    val owner: String,
    val repo: String,
    val branch: String,
    val path: String,
) {
    /** Raw values match iOS. `local` is Android's own demo storage. */
    enum class Backend(val raw: String) { ICLOUD("icloud"), GITHUB("github"), DRIVE("drive"), LOCAL("local") }

    enum class Kind(val raw: String) { LOG("log"), PENDING("pending"), BRIEF("brief"), OUTBOX("outbox") }

    /** A file inside the folder or repo: set, and not climbing out. */
    val isValid: Boolean get() = path.isNotEmpty() && !path.split("/").contains("..")

    fun key(kind: Kind): String {
        val parts = listOf(backend.raw, owner.lowercase(), repo.lowercase(), branch, path).map(::escape)
        return "dest2|" + parts.joinToString("|") + "|" + kind.raw
    }

    val place: String
        get() = when (backend) {
            Backend.GITHUB -> "$owner/$repo · $branch:$path"
            Backend.ICLOUD -> "iCloud Drive · $path"
            Backend.DRIVE -> "Google Drive · $path"
            Backend.LOCAL -> "This phone · $path"
        }

    companion object {
        fun of(backend: Backend, owner: String = "", repo: String = "", branch: String = "", path: String): FileDestination {
            val trim = SwiftText::trimmingWhitespaceAndNewlines
            return when (backend) {
                Backend.GITHUB -> FileDestination(backend, trim(owner), trim(repo), trim(branch).ifEmpty { "main" }, normalize(path))
                Backend.DRIVE -> FileDestination(backend, trim(owner), "", "", normalize(path))
                else -> FileDestination(backend, "", "", "", normalize(path))
            }
        }

        fun github(owner: String, repo: String, branch: String, path: String) =
            of(Backend.GITHUB, owner, repo, branch, path)

        fun drive(account: String, path: String) = of(Backend.DRIVE, owner = account, path = path)

        fun local(path: String) = of(Backend.LOCAL, path = path)

        /** `./notes//goals.md ` → `notes/goals.md`; `notes/../training.md` → `training.md`. */
        fun normalize(path: String): String {
            val p = SwiftText.trimmingWhitespaceAndNewlines(path)
            val out = ArrayList<String>()
            for (part in p.split("/")) {
                if (part.isEmpty() || part == ".") continue
                if (part == ".." && out.isNotEmpty() && out.last() != "..") out.removeAt(out.size - 1) else out.add(part)
            }
            return out.joinToString("/")
        }

        private fun escape(s: String) = s.replace("%", "%25").replace("|", "%7C")
        private fun unescape(s: String) = s.replace("%7C", "|").replace("%25", "%")

        fun parse(key: String): Pair<FileDestination, Kind>? {
            val parts = key.split("|")
            if (parts.size != 7 || parts[0] != "dest2") return null
            val backend = Backend.entries.firstOrNull { it.raw == unescape(parts[1]) } ?: return null
            val kind = Kind.entries.firstOrNull { it.raw == parts[6] } ?: return null
            return of(backend, unescape(parts[2]), unescape(parts[3]), unescape(parts[4]), unescape(parts[5])) to kind
        }
    }
}
