# Publishing in-app updates

## Check a 1.4.1 candidate

The [candidate workflow](../.github/workflows/candidate-checks.yml) runs on the separate test branch. It has read-only repository permissions and creates temporary Actions artifacts. The Windows job builds unsigned x64 packages and runs both the installed and portable hosts in isolated profiles. The Android build job supplies the same APKs to all emulator jobs. The matrix includes Android 10 through 16 (API levels 29–36, including 12L), plus 24 and 37. The Android 10–16 jobs test local discovery with a temporary responder on the emulator. A local test host accepts connections only from the runner’s loopback interface.

CI signs disposable copies of the original 1.0 and Preview 1.3.1 APKs and both candidates with one temporary key to test Android upgrade behavior. Check the actual release signatures separately. For Preview, use the key that signed the [1.3.1 APK](https://github.com/master-x9/MacDeck/releases/tag/1.3.1). Run this command with `ANDROID_HOME` pointing at the Android SDK to check the package name, signer continuity, version increase and alignment without installing anything.

```sh
VERIFY_ONLY=1 bash release/check-android.sh MacDeck-Mobile.apk MacDeck-Preview-1.4.0.apk
```

The main Android download is now MacDeck-Mobile.apk. Build the internal preview variant to preserve the package ID and signing certificate of 1.3.1 and 1.4.0. The emulator suite also pairs 1.4.0, opts into portrait, updates it in place and checks trusted reconnect and the Stream Deck listeners. The --apk option verifies the package and signer together. It produces android-mobile-update.json for this app. The original com.example.macdeck package requires its original key and uses MacDeck.apk and android-update.json. Never substitute one package or feed for the other.

## Keep the same Mac signing identity across updates

A macOS privacy decision can follow a new build only if the system recognizes it as the same app. An [ad-hoc signature](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) identifies a specific build. Keep the bundle ID `com.jk.MacDeck` and use one signing identity for each update.

On a personal release Mac, run `release/setup-local-signing.sh` once to opt in. This creates a non-exportable signing key in the login Keychain and records its certificate fingerprint in `~/Library/Application Support/MacDeck Signing/identity.sha1`. It adds no trust rule and grants no privacy permissions. If Keychain prompts, confirm that it names `codesign` and `MacDeck Local Code Signing`. Running setup again checks the existing identity. Keep the key and fingerprint on the build Mac.

Use the packaged app for upgrades. The packager checks the signature against the saved fingerprint before making the disk image and ZIP. It stops if that key is unavailable. Without a configured identity it signs ad hoc. Pass `--identity -` for an explicit ad-hoc test build. Raw Xcode products use the project's signing settings.

Changing from ad-hoc signing can trigger one more permission request. Self-signing cannot guarantee that every macOS service will retain access. For public distribution use a consistent Developer ID and notarize the app. Apple recommends [an Apple-issued identity for local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy). The [Sparkle update signature](https://sparkle-project.org/documentation/) authenticates the archive separately.

## Prepare a release

For Windows beta releases, pass a prerelease version such as `1.2.3-beta.1` to `windows.ps1` or the **Build Windows Beta** workflow. Publish the resulting Windows assets under a dedicated GitHub tag (for example `windows-1.2.3-beta.1`) with **Set as a pre-release** enabled. Keep the stable Mac/Android release and feeds unchanged. Include `releases.win.json`, the full `.nupkg`, and `WinDeck-Setup.exe`; beta installations opt into prereleases based on their installed version.

Install the first updater-enabled build manually on each device. For the secure-pairing release, publish the matching desktop and Android assets and feeds together. Existing desktop pairings must be set up again from Devices. Use `release/notes-1.3.0.txt` when packaging version 1.3.0. Keep each platform's version independent. Increase the Mac build number and marketing version, the Windows semantic version, or the Android versionCode and versionName when that platform changes.

1. On macOS, run `release/setup-sparkle.sh` once before building in Xcode. Build the Release configuration with its embedded Sparkle framework. Release strips the executable after generating the dSYM. Save the matching `MacDeck.app.dSYM` privately for crash reports. Check that `xcrun dwarfdump --uuid MacDeck.app/Contents/MacOS/MacDeck MacDeck.app.dSYM` prints the same UUID for each architecture in both files. Use the MacDeck update-signing identity in the release machine's login Keychain. The public key is in Info.plist. Preserve the private key for future updates.
2. Put the release notes in a plain text file. Run `python3 release/prepare-updates.py TAG NOTES.txt --app /path/to/MacDeck.app --out release/out`. This copies the app into staging, signs the app and its nested code, verifies the signature and rejects builds with the debugging entitlement, creates both MacDeck.dmg and MacDeck-update.zip from that signed copy, signs the ZIP with Sparkle, verifies the update signature, and writes appcast.xml and the Homebrew cask. The source app is preserved. Pass `--identity 'Developer ID Application: …'` to select a Developer ID explicitly.
3. On Windows, install the .NET SDK and the matching CLI with `dotnet tool install --global vpk --version 1.2.161`. Run `release/windows.ps1 -Version 1.4.1 -Notes release/notes-1.4.1.txt -RequireSigning` with a configured Windows signer. Distribute the generated Setup.exe to first-time users and upload the generated Windows release index and packages alongside it. Existing portable ZIP users migrate by installing Setup.exe once.
4. For Android, sign the APK with the same key as the installed release. With Android SDK build-tools on PATH run `python3 release/prepare-updates.py TAG NOTES.txt --apk /path/to/signed.apk --out release/out`. The Android installer asks for installation approval and offers Open after updating.
5. Tag the exact source revision for the build. Provide its corresponding source and build scripts alongside the packages and feeds in the GitHub release. Verify the files and source links before publishing as latest. Carry forward current feeds and assets for platforms you did not rebuild. Mac and Android feeds link to immutable tagged download URLs. WinDeck reads the latest release through Velopack's GitHub source.
6. Test on a previous updater-enabled installation with a saved deck and paired phone. Confirm the version and notes, accept the update, and verify that What’s New appears once and the restarted host retains pages and custom icons. Pair using the updated Android app and verify that commands work only after entering the desktop’s pairing code. Test Later and an interrupted download before promoting a release.

The 1.3.1 desktop candidate uses `release/notes-1.3.1.txt` and pairs with Android 1.3.0. In **Build update packages**, **Build unsigned Windows packages for testing only** runs the Windows tests and packages the app on a hosted Windows runner. Use the signed job for the public installer and update feed.

## Package-manager manifests

The tag selects the immutable GitHub download URL; it need not equal an app's version. Versions come from the app bundle and Velopack metadata. Hashes come from the exact output artifacts, never example checksums.

The Mac command above generates `release/out/homebrew-macdeck/Casks/macdeck.rb`. Publish it at `Casks/macdeck.rb` in `master-x9/homebrew-macdeck` (plural **Casks**). The cask checks the app's minimum macOS point version in addition to its Tahoe and arm64 requirements.

For Scoop, use Velopack's portable archive, not Setup.exe:

```bash
python3 release/prepare-updates.py TAG NOTES.txt \
  --windows-zip release/out/windows/WinDeck-win-Portable.zip --out release/out
```

Upload the resulting `WinDeck-win-Portable.zip` to that release and publish `release/out/MacDeck-scoop/bucket/windeck.json` at `bucket/windeck.json` in `master-x9/MacDeck-scoop`. The manifest uses the portable layout's root launcher and a Start menu shortcut. Data lives outside Scoop in `%APPDATA%/WinDeck`; uninstalling the package does not intentionally erase decks. Close WinDeck and update with Scoop for this channel. Velopack Setup uses `--silent`, not `/S`; wrapping Setup as a Scoop `bin` would not put the installed executable where Scoop expects it.

Publish the assets before the manifests, and regenerate manifests on every release of the relevant platform. This script prepares files locally; it does not create repositories or push changes. The tap and bucket install commands in the main README become available only after those repositories and assets are published. No package-manager channel promises exemption from Gatekeeper, SmartScreen, antivirus, or device policies. Ad-hoc signing and Sparkle update signatures do not provide notarization or a publisher identity.

## Android release signing

Keep using the key that signed the APK already installed by users. A newly generated key cannot ordinarily update those installations. Back up the keystore and its credentials securely outside the repository. Do not commit them or place them in release assets.

Only for a new signing lineage, generate a key interactively (passwords are prompted, not recorded in a command):

```bash
keytool -genkeypair -v -keystore /secure/path/macdeck-release.jks \
  -alias macdeck -keyalg RSA -keysize 4096 -validity 10000
```

For the public Android app, build the preview variant with `bash gradlew :app:assemblePreview` and use apksigner with the same key as MacDeck Preview 1.4.0. Check the resulting file with the command above. The release variant is reserved for the original pre-Preview app.

For a signed legacy Gradle release, supply all four environment variables through your shell or CI secret store: `MACDECK_KEYSTORE` (absolute path), `MACDECK_STORE_PASSWORD`, `MACDECK_KEY_ALIAS`, and `MACDECK_KEY_PASSWORD`. Then run `bash gradlew :app:assembleRelease` in `android/`. Partial configuration fails; no variables leaves the existing unsigned CI build workflow intact. `prepare-updates.py --apk` refuses an APK that fails `apksigner verify`.

Before publishing, compare the signer certificate SHA-256 of the previous public APK and the new APK with `apksigner verify --print-certs FILE.apk`. They must match for this existing distribution channel. Also increase `versionCode`. A consistent release key enables updates; it does not guarantee that Play Protect stops warning. See [Android app signing](https://developer.android.com/studio/publish/app-signing).

## Windows Authenticode signing

The Windows release workflows require trusted, timestamped signatures on both Setup.exe and the WinDeck.exe inside the full update package. Velopack signs during packaging so its feed reflects the signed artifacts.

Set `WINDECK_SIGNING_RUNNER` to the label of a Windows runner with access to the publisher’s signing key. For a certificate accessible to SignTool, set `WINDECK_SIGNING_THUMBPRINT` to its 40-digit thumbprint in the `windows-signing` environment. For a managed signer installed on the runner, set `WINDECK_SIGNING_TEMPLATE` to its timestamped Velopack command with a `{{file}}` placeholder. Keep provider credentials in the runner’s credential store. Release jobs accept one signing method.

Authenticode identifies the publisher and verifies file integrity. SmartScreen may still prompt for a new download while its reputation builds. [Microsoft SmartScreen guidance](https://learn.microsoft.com/windows/apps/package-and-deploy/smartscreen-reputation)

## F-Droid and SignPath

MacDeck is licensed under `AGPL-3.0-only`. F-Droid’s [inclusion policy](https://f-droid.org/en/docs/Inclusion_Policy/) also requires a buildable source tree and acceptable dependencies/assets. `android/.artifacts/` is ignored local output; remove any prebuilt app artifacts from the published source used for submission and prepare a source-build recipe. Obtainium needs no maintainer submission: users add the GitHub repository URL.

F-Droid submission and [SignPath Foundation application](https://signpath.org/apply) are separate maintainer steps, not completed by these scripts. Review SignPath's [conditions](https://signpath.org/terms) and dependency licenses before applying, then connect its approved signing workflow. Do not assume approval or removal of SmartScreen warnings. A separately signed F-Droid APK generally cannot update the GitHub APK; preserve separate channels unless a verified reproducible-build arrangement shares the signing identity.
