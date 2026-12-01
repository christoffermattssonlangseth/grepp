# Google Drive: setting up the OAuth clients

Grepp can keep the log in Google Drive, in a `Grepp` folder at the top of My Drive, on
iPhone and on Android. The app asks only for `drive.file`: it sees the files it made
itself and nothing else in the Drive. For that, Google needs an OAuth client for each
app, made once by the developer. Client IDs aren't secrets: they ship inside the apps.

Until a client ID is in the build, Google Drive doesn't appear as a choice.

## 1. A Google Cloud project

1. https://console.cloud.google.com ▸ project picker ▸ **New project**, name it `Grepp`.
2. APIs & Services ▸ Library ▸ **Google Drive API** ▸ Enable.

Both apps' clients must be in this same project. `drive.file` access belongs to the
project, so that is what lets the iPhone and Android apps see the same files.

## 2. The consent screen

APIs & Services ▸ OAuth consent screen (Google Auth Platform):

- **Branding:** app name `Grepp`, support email, the logo (`site/images/icon-512.png`),
  home page `https://getgrepp.app`, privacy policy `https://getgrepp.app/privacy.html`,
  terms or support `https://getgrepp.app/support.html`. Authorised domain `getgrepp.app`.
- **Audience:** External.
- **Data access:** add the scope `.../auth/drive.file`. It is a non-sensitive scope, so
  no verification review or security assessment is needed for it.
- **Publish the app** (Audience ▸ Publish app) once it works. While it is in *Testing*,
  only listed test users can sign in and sign-ins expire after 7 days. Google may still
  ask to verify the branding (the logo and domain) before showing it on the consent page;
  that is a light review, not the restricted-scope assessment.

## 3. The iPhone client

APIs & Services ▸ Credentials ▸ Create credentials ▸ OAuth client ID:

- Application type **iOS**, bundle ID as in Xcode (the LiftLog target's bundle
  identifier).
- Copy the client ID (`1234-abc.apps.googleusercontent.com`) into `LiftLog/Info.plist`
  as the value of `GoogleClientID`.

The redirect is the reversed client ID (`com.googleusercontent.apps.1234-abc:/oauth2redirect`);
the sign-in sheet catches it, so nothing else needs registering. In the Simulator, a
`GOOGLE_CLIENT_ID` environment variable in the scheme works too.

## 4. The Android app

Google no longer lets an **Android**-type client redirect to a custom scheme, which is
how both apps finish sign-in without Google's SDKs. For now the Android app signs in with
an **iOS**-type client ID: the iPhone app's own, or a second iOS client in the same
project. See `android/README.md` for where the ID goes. The official Android route is
Google Play services' `AuthorizationClient` with an Android-type client (package
`app.getgrepp` and the signing key's SHA-1); moving to it changes only the sign-in, not
how the files are read and written.

## How the files are laid out

Shared by both apps (`LiftLog/Core/GoogleDrive.swift`, `DriveLayout`):

- A folder `Grepp` at the top of My Drive; the log at its path inside it, `training.md`
  by default; a path with slashes is folders inside `Grepp`.
- When Drive holds two files of the same name in a folder, the oldest is the one.
- Every write reads the file's `version` first and is refused if it changed since the
  app last read it, then retried as a merge onto what's there now.
- What the phone caches and queues is kept per Google account, so signing in as another
  account never sends one account's writes to the other's Drive.

A file someone puts into the `Grepp` folder from the Drive website isn't one the app
made, so `drive.file` doesn't let the app see it. Edit `training.md` in place instead of
replacing it.
