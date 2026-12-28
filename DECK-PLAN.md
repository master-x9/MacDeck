# MacDeck improvement plan

The goal is a deck you can operate by muscle memory. A key should stay in the same place, show what it does, and run exactly the action you saw. The existing encrypted pairing and desktop action engines stay in charge.

## Work in order

1. **Make taps predictable.** Route phone and desktop presses through the same host code. Reject stale keys, keep unlock on the dedicated locked layout, and stop delayed work when its source disappears. Test locked, missing, replaced and disconnected keys.
2. **Build useful keys.** Offer a starter layout on new installations, links to named pages, a folder with a return key, and an ordered Multi Action with adjustable delays. A sequence takes a copy of each action, so moving the original cannot change its meaning. Protect existing decks, including hidden rows. Let people run keys on the desktop without entering the editor.
3. **Make the deck readable.** Offer Neo (4 × 2), Classic (5 × 3) and 5 × 4 in landscape. Keep the last two slots of existing ten-key pages on a second Neo screen. Reflow the same slots in portrait. Keep artwork, labels and an active indicator together. Give repeated adjustments a hold gesture and show connection failures.
4. **Reduce sync and redraw work.** Start with one host push. Reuse unchanged artwork only on clients that opt in. Force a complete transfer on reconnect or manual sync. Avoid reloading a full Windows dashboard when idle. Measure traffic on a fixed deck and check that the reconstructed result matches a full sync.
5. **Verify the actual workflows.** Build Mac and Android, exercise the Windows dashboard and host, test old saved pages and old clients, and run a local encrypted phone session. Record device-only checks separately.

## Design

The key faces carry the color. Use graphite recesses (#101216), slate caps (#252930), ice-white labels (#F4F6FA), a blue selection ring (#64A9FF) and a mint active light (#59E1BA). Preserve app artwork and the native system font. Keep the editor’s existing page sidebar and action library. Use raised square keys, crisp text and immediate press feedback. A dedicated navigation strip replaces controls that float over the bottom row.

    Pages  | Page name                    Edit / Run   Sync
           |           [ 1 ][ 2 ][ 3 ][ 4 ][ 5 ]
           |           [ 6 ][ 7 ][ 8 ][ 9 ][10 ]
           |                  ‹ Page ›
           | Actions and search

## Reference workflows

The interactions draw on Elgato’s guides to [page keys](https://help.elgato.com/hc/en-us/articles/4410312027277-Elgato-Stream-Deck-Pages), [folders](https://help.elgato.com/hc/en-us/articles/360027957912-Elgato-Stream-Deck-Using-Folders), [Multi Actions](https://help.elgato.com/hc/en-us/articles/360027960912-Elgato-Stream-Deck-Multi-Actions) and [mobile layouts](https://help.elgato.com/hc/en-us/articles/16549072466445-Elgato-Stream-Deck-Mobile-2-0-How-to-change-Keypad-Layout). MacDeck keeps its own files, protocol and visual identity.

## Initial editor results

For 1.4.0 builds and release checks, see the [current verification record](DECK-ROADMAP.md#verification-record).

The five implementation steps above are complete in source. Start with the [editor walkthrough](README.md#build-a-deck-in-the-current-source). The 100× target applies to a specific edit with unchanged artwork. A first connection, changed artwork and manual sync still transfer the necessary image data.

| Measurement | Full or unoptimized | Optimized | Reduction |
| --- | ---: | ---: | ---: |
| Mac to phone, one label changed | 446,869 B | 3,149 B | 99.30% |
| Windows to phone, one label changed | 440,027 B | 3,127 B | 99.29% |
| Windows editor, one page renamed | 2,279,795 B | 36,313 B | 98.41% |
| Unsigned Android preview, same source | 14,194,978 B | 2,409,898 B | 83.02% |

The phone checks use 20 keys with 16 KiB of artwork each. Both tests require the update to be smaller than 1% of the full JSON and reconstruct the complete page to check equality. The editor check uses 100 sample app icons at 16 KiB each. These are serialized bytes before transport overhead. They measure transfer size only. Android was built twice with the same preview settings except for release optimization.

### Initial editor checks

- **Mac** — Apple silicon release build, signature verification after extraction, saved deck migration and backup, key identity, delayed steps, cancellation and encrypted loopback. An isolated AppKit window opened Studio, returned via Back and opened the key inspector.
- **OBS simulation** — An acknowledged scene change continued to the next action. A rejected command, second press, missing response or disconnected server stopped the remaining steps. A late reply after cancellation was ignored.
- **Android** — Debug, preview, release and instrumentation APKs built. Five local unit tests passed. Eight Compose and prompt checks ran under Robolectric on API 35. The prompt also built on APIs 24, 28 and 29. The signed preview passed APK verification and alignment. Lint reported zero errors and 25 warnings per variant, mainly tool and dependency versions and unused sample resources.
- **Cross-platform** — The Android client paired with each host on loopback, followed page links, restored artwork, requested a full sync and reconnected. The app’s state management also handled returning from a simulated QR scanner, changing the key count and choosing another computer. The landscape and portrait previews used the same key faces received from the Mac.
- **Windows** — 39 Python tests passed from the extracted source package. Two native tests require Windows. Chromium exercised the local dashboard with a simulated action engine, including drag and drop, folder navigation, editing and cancelling a sequence, saving its appearance, copying a key, a full grid, and a slow website icon. An unchanged poll returned HTTP 304.
- **Packaging** — All five release-tool tests passed. The local builds retain the project's version. No update feed or public release changed.

### Repeat the checks

On macOS use a full Xcode installation and the project's Sparkle framework. Run `release/setup-sparkle.sh` if the framework is absent. The optional transport tests need Python 3.11 or later with `websockets` and `cryptography`. Tests use temporary homes and local servers.

```sh
xcodebuild -project macDeckk.xcodeproj -scheme MacDeck -configuration Release -destination 'platform=macOS,arch=arm64' build
tests/check-mac.sh --transport
python3 -B -m unittest discover -s release -p 'test_*.py'
```

Use Android SDK Platform 36, Build Tools 37.0.0 and a compatible JDK. CI uses JDK 25. Run the following in `android/`. Connected tests need a disposable device or emulator. The optional host test uses the CI loopback fixture.

```sh
./gradlew :app:test :app:assembleDebug :app:assembleDebugAndroidTest :app:assemblePreview :app:assembleRelease :app:lintDebug :app:lintPreview :app:lintRelease
./gradlew :app:connectedDebugAndroidTest
```

On Windows, install the requirements in `windows/`, then run `python -B -m unittest discover -s tests -v` there. See [WinDeck setup](windows/README.md). The extra Robolectric, AppKit screenshot and Chromium checks above were local harnesses.

## Remaining hardware checks before release

| Check | Expected behavior |
| --- | --- |
| Pair an Android phone over Wi-Fi with each desktop | The correct host and device are shown. Scanning the QR and manual pairing both work. Disconnect, reconnect and forget each have the expected effect. |
| Rotate a physical phone and change the grid size | All keys remain reachable. Keys 11–20 return after increasing the grid. A swipe fires no key. Holding adjustments stops on release, disconnection or replacement. |
| Lock the Mac while a sequence is delayed | Normal keys disappear and pending steps stop. Cancelling device authentication sends no unlock. On Android 9 and 10 this version requires strong biometrics. |
| Try a real app, keyboard controls and capture with system permissions | Each action reaches the intended application. Missing permissions give feedback. Windows Shell icons and supported keyboard lighting work on Windows. |
| Use a test OBS profile and private Discord call | Scene, mute, recording and call feedback match the desktop. Lost integrations retire their live pages. Verify on a test setup before using any broadcast controls live. |
