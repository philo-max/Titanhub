# Android Release Signing

Titanhub's Android release builds must be signed with a **stable release
keystore**. Android only installs an update over an existing app when the new
APK carries the *same* signature as the installed one.

> **Why this matters:** up to v1.1.7 the release build type used the debug
> signing config, and CI runners generate a fresh debug key on every run —
> so every published APK was signed with a *different* key and no release
> could ever be installed over another. v1.1.8 wires up real release signing
> (this document); the signing itself activates as soon as a keystore is
> provided via one of the channels below.

## How the build picks a signing config

`apps/mobile/android/app/build.gradle.kts` resolves signing in this order:

1. **CI environment variables** — `ANDROID_KEYSTORE_PATH`,
   `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
   If the path is set but any of the other three is missing, the build fails
   with an explicit error instead of silently mis-signing.
2. **Local `key.properties`** — `apps/mobile/android/key.properties`
   (git-ignored; copy `key.properties.example` in the same directory as the
   template). Expected keys: `storeFile`, `storePassword`, `keyAlias`,
   `keyPassword`.
3. **Debug fallback** — if neither is present, the build uses the debug key
   and prints a large warning. Such APKs are for local development only and
   must never be distributed.

## 1. Generate the release keystore (once, by the maintainer)

```bash
keytool -genkey -v \
  -keystore titanhub-release.jks \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -alias titanhub
```

- Use strong, distinct passwords for the keystore and the key.
- **Back the `.jks` file and its passwords up in at least two safe places**
  (password manager + offline copy). If the keystore is lost, no future APK
  can ever update an installed Titanhub under this applicationId — users
  would have to uninstall (losing local data) for every subsequent release.
- Never commit the keystore or `key.properties` to git; both are covered by
  `.gitignore` (repo root and `apps/mobile/android/.gitignore`).

## 2. Configure GitHub Secrets (for CI releases)

Repository → Settings → Secrets and variables → Actions → New repository
secret:

| Secret name                | Value                                                   |
| -------------------------- | ------------------------------------------------------- |
| `ANDROID_KEYSTORE_BASE64`  | The keystore file, base64-encoded (see below)           |
| `ANDROID_KEYSTORE_PASSWORD`| Keystore password                                       |
| `ANDROID_KEY_ALIAS`        | Key alias (e.g. `titanhub`)                             |
| `ANDROID_KEY_PASSWORD`     | Key password                                            |

Encode the keystore on your own machine:

```bash
base64 -w 0 titanhub-release.jks   # Linux
base64 -i titanhub-release.jks     # macOS (then remove newlines)
```

## 3. CI wiring

The `Build Android APK` job in `.github/workflows/release.yml` needs two
additions (kept as `patches/release-android-signing.patch` in this repo
because the automation account lacks the workflows permission to edit
workflow files directly — apply it from the GitHub web UI or a full-access
clone):

1. A **Prepare Android release signing** step (after Set up Flutter) that
   decodes `ANDROID_KEYSTORE_BASE64` into `$RUNNER_TEMP/titanhub-release.jks`
   and exports `ANDROID_KEYSTORE_PATH` via `$GITHUB_ENV`. If the secret is
   unset it prints a `::warning::` and the build falls back to debug signing
   instead of failing, so forks without secrets still build.
2. The **Build APK** step receives `ANDROID_KEYSTORE_PASSWORD`,
   `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD` from secrets as step env.

## 4. One-time migration warning for existing users ⚠️

The first release-signed APK (v1.1.8) has a **different signature from every
previously published build** (which were all debug-signed, each with a
different throwaway key). Android will refuse to install it over an existing
Titanhub install. Existing users must therefore, **once**:

1. Open Titanhub and **export / sync their data first** (WebDAV sync in
   Settings) — uninstalling deletes all local data (library, progress,
   downloads, plugin configuration).
2. Uninstall the old app.
3. Install the v1.1.8 APK.

From v1.1.8 onward, as long as the same release keystore is used, updates
install in place normally. Announce this prominently in the v1.1.8 release
notes.

## 5. Local release build

```bash
cp apps/mobile/android/key.properties.example apps/mobile/android/key.properties
# edit key.properties with your keystore path/passwords/alias
cd apps/mobile && flutter build apk --release
```

Verify any built APK's certificate before distributing:

```bash
keytool -printcert -jarfile app-release.apk   # or: apksigner verify --print-certs app-release.apk
```

The certificate fingerprint must match the release keystore's — and must be
identical across releases.
