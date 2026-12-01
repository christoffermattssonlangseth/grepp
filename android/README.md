# Grepp for Android

A first version of Grepp on Android: Kotlin, Jetpack Compose, Material 3,
one activity, minSdk 26, package and applicationId `app.getgrepp`.

The log is the same plain-text `training.md` the iPhone app reads and
writes, kept in Google Drive (a `Grepp` folder in My Drive), in a GitHub
repo, or — to try the app — on the phone only.

## Build

Needs a JDK (17 or newer) and the Android SDK (platform 36, build-tools).

```sh
export JAVA_HOME=$(brew --prefix openjdk@21)    # or openjdk@17
echo "sdk.dir=$HOME/Library/Android/sdk" > local.properties
./gradlew assembleDebug    # app/build/outputs/apk/debug/app-debug.apk
./gradlew test             # unit tests (JVM, no device)
```

`./gradlew installDebug` puts it on a connected phone or emulator.

## What's where

| | |
|---|---|
| `core/WorkoutParser.kt`, `core/Models.kt` | Port of `LiftLog/Core/WorkoutParser.swift`, `Models.swift` and the merge half of `PendingWrites.swift`: parse, serialise, `unreadableLines`, `apply(write)`, line endings, raw lines kept byte for byte. |
| `core/SwiftText.kt` | Where Kotlin's strings differ from Swift's (whitespace sets, grapheme-aware splitting, canonical equality, `Double(String)`, `%.2f`). |
| `core/LogSync.kt` | Port of `Store.push` / `perform` / `flushPending`: fresh read, merge one write, write with the version read, 4 attempts 0.7 s apart on conflict, the refusals, the persisted offline queue, the cache per destination. |
| `core/FileDestination.kt` | Port of `FileDestination.swift`; same key format (`dest2|backend|owner|repo|branch|path|kind`). Drive's owner is the account's `permissionId`. |
| `core/Analytics.kt` | Epley e1RM, trend series and record flags, from `Analytics.swift`. |
| `data/GoogleDrive.kt`, `data/GoogleOAuth.kt` | Drive v3 backend (layout shared with iOS) and the hand-rolled OAuth (PKCE, Custom Tabs). |
| `data/GitHubBackend.kt` | Contents API, as `GitHubService.swift`. |
| `data/Stores.kt` | Keystore-encrypted secrets, prefs-backed sync store, the on-phone demo backend. |
| `ui/` | Log, History, Trends, Settings, first-run. |
| `tools/swift-golden/` | Generates `app/src/test/resources/swift_golden.jsonl` from the iOS Swift sources (see below). |

### Byte compatibility with the iPhone

`SwiftGoldenTest` replays ~1,700 cases computed by the iOS app's own Swift
code (set tokens, weight formatting, day keys, lift names, whole files with
their line endings and unreadable lines, union, and upsert/delete/move
writes with and without a pinned line) and requires identical output.
After changing the Swift parser, regenerate and re-run:

```sh
tools/swift-golden/generate.sh    # copies the Swift sources to a temp dir; needs swiftc
./gradlew test
```

One deliberate difference: iOS reads day keys with ICU's `DateFormatter`,
which also accepts `2026/08/03`, `2026.08.03`, `2026-Aug-03`, `02026-08-03`,
non-ASCII digits and more. Android accepts only `YYYY-M(M)-D(D)` with ASCII
digits, year 1583 or later. A line iOS reads and Android doesn't shows as
unreadable on Android, which holds Android's writes until it is fixed — a
disagreement can stop a save, never lose or move a line.

## Google Drive sign-in

The scope is only `https://www.googleapis.com/auth/drive.file`: Grepp sees
the files it made (the `Grepp` folder and what's in it) and nothing else.
Sign-in is the OAuth 2.0 authorization-code flow with PKCE in a Custom Tab,
a fresh `state` per attempt, no client secret, redirect
`com.googleusercontent.apps.<id>:/oauth2redirect` caught by an intent
filter, tokens from `https://oauth2.googleapis.com/token`. The refresh
token is kept encrypted with an Android Keystore key; after sign-in the app
reads `about.user.permissionId` and keys the cache and queue by it, so one
account's queued writes are never sent to another's Drive.

### Which OAuth client type

**Google no longer accepts custom-URI-scheme redirects from *Android*-type
OAuth clients** ("Custom URI schemes are no longer supported on Android",
developers.google.com/identity/protocols/oauth2/native-app). An Android
client (package + SHA-1) is meant for Google Play services' sign-in, which
this app deliberately doesn't use.

The flow here works with an **iOS-type** client ID, which keeps the
reverse-client-ID redirect. Two ways:

1. **Reuse the iPhone app's client ID** (simplest; it's in the same
   project by definition, so both apps see each other's files under
   `drive.file`).
2. **Create a second iOS-type client** in the same Google Cloud project
   (Credentials → Create credentials → OAuth client ID → iOS; bundle ID
   e.g. `app.getgrepp.android`). Files made by one client in a project are
   visible to the project's other clients under `drive.file`.

If you'd rather use an Android-type client, the app needs Google Play
services' `AuthorizationClient` instead of the Custom Tab flow — a change
to `GoogleOAuth`/`AppModel`, not to the Drive backend.

### Project setup (once)

1. Google Cloud console → the project the iOS client is in.
2. APIs & Services → Library → enable **Google Drive API**.
3. OAuth consent screen (Google Auth Platform → Branding / Audience / Data
   access): app name Grepp, support email, the scope
   `.../auth/drive.file` (a non-sensitive scope, so no verification
   review).
4. **Publish the app to production** (Audience → Publish app). In
   "Testing", refresh tokens expire after 7 days and only listed test
   users can sign in.
5. Credentials → the client ID (see above).

For reference, `./gradlew signingReport` prints the SHA-1 of the debug and
release keys, which an Android-type client would ask for.

### Where the client ID goes

Client IDs aren't secrets, but keep them out of git if you prefer. The
build reads `GOOGLE_CLIENT_ID` from, in order:

1. `android/local.properties` (git-ignored):
   `GOOGLE_CLIENT_ID=1234-abc.apps.googleusercontent.com`
2. a Gradle property: `gradle.properties` (committed; empty by default) or
   `./gradlew assembleDebug -PGOOGLE_CLIENT_ID=…`

It becomes `BuildConfig.GOOGLE_CLIENT_ID` and, reversed, the redirect
scheme in the manifest. Empty, the app says "Google Drive isn't set up in
this build."

### Layout shared with iOS

- Folder `Grepp` in the root of My Drive, found with
  `name = 'Grepp' and 'root' in parents and mimeType = 'application/vnd.google-apps.folder' and trashed = false`,
  created if missing. Several matches: the oldest `createdTime` wins; a tie,
  the smaller id.
- Files at their path inside it (default `training.md`); slashes are
  subfolders, found or created the same way. Files: `mimeType != folder`,
  same oldest-wins rule. Uploaded as `text/markdown`, UTF-8.
- Version: the file's `version` (`files.get fields=id,version`), read
  *before* the content. A write re-reads the version; if it moved, that's
  a conflict and the write retries on fresh content; otherwise
  `PATCH upload/drive/v3/files/{id}?uploadType=media`. A create first looks
  the name up again (exists → conflict), then multipart-creates; if another
  device created one at the same instant and theirs is older, the write is
  retried onto theirs.
- Bytes that aren't UTF-8 are an error, never decoded lossily. A leading
  BOM is kept on read and dropped by the parser, as on iOS.
- 401 → one token refresh and retry. No network → the write is queued.

## GitHub

Settings → GitHub: owner, repo, branch, path and a fine-grained personal
access token with **Contents: Read and write** on that one repo. The token
is stored encrypted. The blob sha is the version; a 409, or a 422 that
mentions the sha, is a conflict and retried.

## Not in v1

Coach/Claude, widgets, Strava, Health Connect, bar velocity, brief files
beyond the log, iCloud (not on Android), moving entries between days in the
UI (the merge code supports it).
