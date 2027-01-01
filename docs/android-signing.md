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

The `Build Android APK` job in `.github/workflows/release.yml` has a
fail-closed release path:

- A **pushed version tag** (`v*`) must supply all four GitHub Actions secrets.
  Missing or invalid input fails the job before a release can be published.
- The build uses the release keystore only on that tag path. `apksigner verify`
  checks the exact `app-release.apk`, and its signer SHA-256 digest must equal
  the certificate exported from the configured key. The temporary keystore is
  removed even when a later step fails.
- Pull requests, `master` pushes and manual workflow runs use debug-signed
  **test-only** artifacts without release secrets. Never distribute those APKs;
  they cannot update a release-signed install. Manual runs on tags also do not
  publish.

The older `patches/release-android-signing.patch` is a historical wiring draft;
its missing-secret fallback is superseded by the fail-closed workflow. Do not
reapply it over the current workflow.

## 4. One-time migration warning for existing users ⚠️

The first release-signed APK (planned v1.1.8) is expected to have a
different certificate from the previous debug-signed APKs; compare actual
certificates before distribution. Android refuses an in-place update when
signatures differ.

**Do not uninstall merely to try an update.** First verify WebDAV sync on
the old app and confirm that a second device can read the expected favorites
and progress. WebDAV does not back up plugin configuration, credentials,
downloaded media or all preferences. If those matter, retain the old
installation until a tested export/restore path exists. Do not claim that
WebDAV restores every piece of local data.

After confirming a recoverable backup, users whose signatures differ may
choose to uninstall the old app, install the release-signed APK, configure
their WebDAV connection and restore the verified records. If their
certificates already match, use the normal in-place update instead.

For each following release, compare the new APK signer SHA-256 with the
previous official APK and a separately recorded public certificate
fingerprint. The CI key-to-APK comparison alone cannot detect deliberate or
accidental keystore replacement. Keep the private key and passwords offline,
never send them in chat, and announce the verified migration steps prominently.

## 5. Local release build

```bash
cp apps/mobile/android/key.properties.example apps/mobile/android/key.properties
# edit key.properties with your keystore path/passwords/alias
cd apps/mobile && flutter build apk --release
```

Verify any built APK's certificate before distributing:

```bash
apksigner verify --print-certs app-release.apk
```

The certificate fingerprint must match the release keystore's — and must be
identical across releases.
