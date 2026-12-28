# MacDeck feature plan

Build on the [existing deck](DECK-PLAN.md). A phone should show the current state of a key, operate it without moving focus away from the computer, and recover cleanly after a reconnect. MacDeck and WinDeck own the actions. The Android companion is a control surface.

All three priorities are implemented in the current source. [Set up the tools](README.md#use-the-new-tools) or [make a plugin](plugins/README.md). These are local preview builds. The downloads for the last published release still contain the earlier code.

The Android app also works as a [Stream Deck network device](README.md#use-android-as-a-stream-deck-network-device) in Neo and Classic layouts. In that mode Stream Deck owns the key artwork, profiles and actions.

## P0 · Everyday keys

- Add pasteable text, including multiline snippets. Keep the content out of the phone payload. Check foreground focus, clipboard behavior and missing permissions.
- Add a two-sided Multi Action Switch. Choose different steps and labels for each side. Advance only after a successful run. Test failure, second press, disconnect, edit and lock.
- Show live status on action keys. Reuse unchanged artwork and avoid polling keys that nobody can see.
- Add per-app audio control and show the current level. Account for host-specific audio APIs, missing applications, mute and lost sessions. Never adjust master volume as a fallback for a missing app.

## P1 · Controls and profiles

- Add a dial and slider to the Android grid. Throttle drags, always send the final value and reject out-of-range, stale or unrelated input on the host.
- Add a soundboard with local files, stop and playback indication. Add live CPU, memory, battery and network keys.
- Add window placement and reusable workspace presets. Keep window movement within the usable display.
- Add profile backup, export and non-destructive import. Preserve page links, validate before changing any page and keep credentials, device trust and private system settings out of exported files.

## P2 · Integrations

- Add Spotify controls with current track, artwork, progress and unavailable states.
- Add developer actions configured on the host. The phone cannot supply paths, commands or arguments.
- Provide a documented plugin format, examples, a browsable local marketplace and a validated install path. Keep executable code out of imported plugins.
- Add smart home controls with host-side credentials, explicit device selection and visible failures.

## Hands-on review

Check larger keys, alternate gestures, app switching, pointer input and phone/tablet layouts against the same trust, lock and identity rules. Update setup guides, test saved data, compare sync sizes, build the desktop and phone apps, exercise loopback sessions with both hosts and inspect rendered layouts. Keep a record of simulated and hardware-only checks. Build local previews without publishing an update.

## Delivery and checks

| Priority | What ships | Evidence from this build |
| --- | --- | --- |
| P0 | Multiline copy and paste, live status, app mixer and alternate actions | The tests cover stale keys, clipboard and focus changes, two successful presses, failure and cancellation. A silent audio fixture verified macOS playback routing to the selected output. Stereo buffers were checked at 0%, 25% and 100%, including a format change. Windows mixer tests used simulated sessions. |
| P1 | Dials, sliders, soundboard, six system readings, eleven window positions, workspace capture and profile backup | A Mac played silent PCM through the soundboard and passed toggle, restart, stop and completion tests. Simulated phone drags sent the final level without muting. The tests cover display bounds, broken links, backup failures and non-destructive imports. |
| P2 | Spotify, local programs, Home Assistant and six built-in packs | The tests cover Spotify event descriptors and playback math, simulated Windows media sessions, a harmless local process, Home Assistant on loopback, blocked redirects, malformed packs and installation. The [plugin SDK](plugins/README.md) accepts declarative JSON. The marketplace works offline. It has no public publishing service or Elgato binary plugin compatibility. |
| Phone and desktop | Larger keys, swipe actions, long press, double tap, app switching and a trackpad | A software Android device exercised movement, two-finger scrolling, clicks, gesture precedence and closing a removed trackpad. Both hosts rejected stale or unrelated input. The Studio sample was reviewed in portrait and landscape. |

### Sync measurements

These numbers count serialized JSON bytes before transport overhead. The phone fixtures use 20 keys per page and 16 KiB of artwork on each key. The Windows editor fixture uses 100 app icons. The values compare sending a full snapshot with sending the same change after the client caches its snapshot.

| Change | Full snapshot | Update | Bytes saved |
| --- | ---: | ---: | ---: |
| Mac to phone, one label | 446,888 | 3,168 | 99.29% |
| Windows to phone, one label | 440,046 | 3,146 | 99.29% |
| Mac to phone, one reading on a 24-page deck | 10,724,227 | 3,196 | 99.97% |
| Windows to phone, one reading on a 24-page deck | 10,558,564 | 3,093 | 99.97% |
| Windows editor, rename a page | 2,310,591 | 36,406 | 98.42% |
| Windows editor, one meter | 2,310,591 | 905 | 99.96% |

The label change used about 140 times fewer bytes on each host. This measures sync traffic only. A first connection, reconnect, manual refresh or missing cache still requires the full snapshot. The host checks page order before sending incremental changes. Updated phones announce page reporting during pairing. The host waits for the first visible page, prepares live readings for that page and pauses them when Android goes into the background. The desktop may independently watch another page in Run mode. Older phones without page reporting still receive live readings. A change to a hidden layout is still sent.

### Verification record

- **Mac** — The Apple silicon Release build succeeded. Removing unused code and moving symbols to the matching dSYM reduced the executable from 6,414,784 to 2,548,864 bytes. Both signing variants opened, displayed and dismissed the upgrade notes, and quit with isolated profiles. The mounted disk image and extracted ZIP passed deep signature verification. Separate copies of 1.3.1 and 1.4.0 signed with the same local key met each other’s designated requirements. [Signing setup](release/README.md#keep-the-same-mac-signing-identity-across-updates) explains permission continuity. The bundle includes the shared catalog and permission explanations. An isolated AppKit window exercised Run, opening and leaving a folder, inspecting a key, the full-grid prompt and saving an Audio Mixer key from Tools.
- **Mac controls** — A test window moved through ten placements and returned to its original frame. Two silent Core Audio apps verified volume, mute, restore and independent levels. An authorized Spotify session supplied playback state and artwork without changing playback.
- **Android** — Debug, Preview, Release and instrumentation APKs built. Lint found no errors in the three app variants. The signed Preview APK matched the published Preview certificate and passed alignment checks. The original app has a different signer.
- **Android devices** — The [candidate workflow](https://github.com/master-x9/MacDeck/actions/workflows/candidate-checks.yml?query=branch%3Arelease-checks%2Fmacdeck-1.4.0) runs the device suite against an isolated WinDeck host on Android 7, 15, 16 and 17 emulators. It upgrades both optimized APKs with temporary signing keys. The regular app pairs in portrait using buttons. Preview pairs in landscape using the keyboard. Both change folders, rotate and reconnect after a restart without another code. Use the results for the specific commit under test. Fourteen Compose checks and one biometric prompt check passed on API 24, 28, 29, 35, 36 and 37 using Robolectric.
- **End to end** — The Android WebSocket client and app state each connected to the Mac and Windows hosts on loopback. All four sessions passed. They exercised QR handoff, encrypted pairing, stale input, a failed gesture action, page links, icon reuse, layout changes, full sync and trusted reconnect. On both hosts a new clock stayed idle while Android was in the background and started on return. In a Mac-only test, a simulated lock cleared normal pages and cancelled a delayed sequence. Unlock restored the full layout.
- **Windows** — 64 checks passed on a Windows runner, including keyboard capability detection and Shell icons. Both the installed and portable hosts paired with a test client and delivered encrypted CPU readings. Chromium exercised the dashboard with simulated actions, including live meter changes, consecutive keyboard adjustments, profile and plugin import, gesture editing, large keys and both sides of the Studio switch.
- **Other checks** — Eight release-tool tests passed. The OBS fixture covered success, rejection, cancellation, timeout and disconnect. The Home Assistant fixture covered state, service calls, unavailable entities and redirects. No live stream or smart device was operated.

### Running the checks

From the repository root on a Mac with a working output device, use the optional silent audio check alongside the [build commands](DECK-PLAN.md#repeat-the-checks). The soundboard plays zero samples and reads the test process’s output device ID. It neither captures audio nor changes volume.

```sh
tests/check-mac.sh --transport --silent-audio
python3 -B windows/plugin_sdk.py plugins/Focus.json
python3 -B -m unittest discover -s windows/tests -v
python3 -B -m unittest discover -s release -p 'test_*.py'
```

Omit `--silent-audio` on machines without an audio output. The transport checks need Python 3.11+ with `websockets` and `cryptography`. For WinDeck install the [requirements](windows/requirements.txt) in a virtual environment first. Android device tests use `./gradlew :app:connectedDebugAndroidTest` inside `android/`. The additional cross-client, browser and rendering checks above used temporary local test fixtures.

### Before a public release

1. Pair a physical Android phone over Wi-Fi with each desktop. Rotate and reconnect it, try a second computer and check real biometric authentication on a test account.
2. Use two playing applications on a stereo output. Adjust and mute one, verify that the other is unchanged, then change audio devices. On Mac check permission denial and releasing the route at 100%. On Windows test real audio sessions and keyboard lighting on supported hardware.
3. Verify paste, trackpad clicks and window placement on a test desktop with permissions both allowed and denied. Check a disconnected monitor and a window that resists resizing.
4. Try Spotify playback controls, a test OBS profile, Discord and a non-critical Home Assistant entity. Check disconnection, permissions, artwork, progress and recovery. Keep the account and device credentials on the host.
