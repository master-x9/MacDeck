<div align="center">

# MacDeck

**A wireless Stream Deck you already own.**
Turn an Android phone into a control surface for your Mac or PC — one tap, sub-2 ms, entirely over your own LAN.

[![Latest release](https://img.shields.io/github/v/release/master-x9/MacDeck?style=for-the-badge&label=release&color=242529)](https://github.com/master-x9/MacDeck/releases/latest)
[![Stars](https://img.shields.io/github/stars/master-x9/MacDeck?style=for-the-badge&color=242529)](https://github.com/master-x9/MacDeck/stargazers)
[![Support MacDeck](https://img.shields.io/badge/Support%20MacDeck-242529?style=for-the-badge&logo=razorpay&logoColor=white)](https://razorpay.com/payment-button/pl_U4vUQoRiH5pQbQ/view)

[![macOS](https://img.shields.io/badge/macOS-26.5%2B%20%C2%B7%20Apple%20silicon-000?style=flat-square&logo=apple&logoColor=white)](#requirements)
[![Windows](https://img.shields.io/badge/Windows-x64-0078D4?style=flat-square&logo=windows&logoColor=white)](#requirements)
[![Android](https://img.shields.io/badge/Android-7.0%2B-3DDC84?style=flat-square&logo=android&logoColor=white)](#requirements)
[![Zero cloud](https://img.shields.io/badge/network-LAN%20only-242529?style=flat-square)](#security-model)

[**Download**](#download) · [Quick start](#quick-start) · [Features](#what-you-can-build) · [Build from source](#build-from-source) · [Troubleshooting](#troubleshooting)

![MacDeck desktop dashboard with the deck editor and tile library](public/macdeck_app_dashboard.png)

</div>

---

## What it is

MacDeck is a local-network control deck. You lay out tiles on a desktop host, the phone shows those tiles, and a tap fires the action on the computer: launch an app, open a saved URL, adjust volume, take a screenshot, flip browser tabs, bring a running app forward, lock the Mac.

A writing deck might hold your notes app, a reference site, and a music control. A recording deck puts OBS scenes and your mic under your fingertips while the preview stays on the big screen. Nothing leaves the LAN — no account, no subscription, no round trip through someone else's server.

> MacDeck is my favorite project I've built. If you're trying it for the first time, start with one button for something you do every day. That's enough to make the deck feel like yours. — Jatin

## Build a deck

Install [MacDeck](#download) on your computer and the same Android companion on each phone or tablet.

Open MacDeck on the Mac and on Android, then keep both devices on the same Wi-Fi. The phone looks for Bonjour services and sends a small local discovery request on UDP port 62233. The Mac answers with its name and host ID. The phone remembers the verified computer after pairing. It can find the same Mac again after its address changes.

On first use, select your phone under **Devices** on the computer and tap **Codes match** on both devices only if the six digits are identical. **Settings → Choose a computer** starts a new search. If your network blocks discovery, **Connect by IP** still accepts a local IPv4 address shown in **Devices**. The keyboard’s **Go** or **Enter** key submits the field in landscape.

New decks start with nine controls and an empty space at key 9. Choose **5 × 2** in the computer preview to edit all ten slots. Existing decks keep their saved positions.

1. In **Edit**, select an empty key. Click an action in the library or drag it onto a key. Drag one configured key onto another to swap them. Click a configured key on Mac or double-click on Windows to edit its label, icon and color.
2. Select an empty key, open **Key → Create Folder** and name it **Studio**. The new page has a **Back** key. For an existing page, use **Go to Page** on Mac or **Link to page** on Windows. Deleting a page removes its links.
3. Choose **Key → Multi Action**. Add two to sixteen steps. For example, open a notes app, then add a 500 ms delay before opening a saved website key. Steps copied from existing keys keep their actions even if you edit the originals.
4. Choose **Run** on the computer or tap the key on Android. A lit Multi Action is running. Press it again to cancel the remaining steps. Actions already started may finish. Live pages always run their keys.
5. Android opens in landscape. Tap the dots, open **Settings**, select a layout and tap **Save**. You can hide labels with **Show key names** or enable **Allow portrait**. Hold volume or brightness to repeat.

| Phone layout | Controls |
| --- | --- |
| **5 × 2** | Ten large keys, including keys 9 and 10 on the first screen. |
| **5 × 3** | Fifteen keys. |
| **5 × 4** | Twenty keys. |

MacDeck tiles fill the screen. Swipe to change pages or tap the dots for the page menu and Settings. Keys beyond the selected layout stay saved. Choose 5 × 2, 5 × 3 or 5 × 4 on either device to resize both grids while connected. The computer remembers your selection. Elgato keeps its own layout.

Your edits sync automatically. Selecting a page in the desktop editor leaves the phone on its current page. The phone icon in the sidebar marks the page in use. Empty pages stay hidden until you add a key that fits the phone’s current grid. The page then appears in the phone menu without interrupting you.

Choose **Show on Phone** to open the selected page. Tap the dots and choose **Sync deck** to request a complete copy.

**Before switching builds**, quit the previous desktop host. When an existing deck first gains a page link, Multi Action or tool, the host copies its last saved file to `pages-before-workflows.json` next to `pages.json`. Older hosts may fail to read newer workflows. Keep a separate copy of the latest deck before restoring an older one.

### Use the new tools

Use the latest desktop host and Android companion for the full controls. Older phone builds show many of the new keys as ordinary buttons. With an updated phone the desktop samples the page on screen. Backgrounding Android pauses phone readings, while a desktop in Run mode can still show its own live page.

Open **Edit → Tools**. Click a tool to fill the selected empty spot or drag it onto a key to replace it. Try **Marketplace → Desk Monitor → Install Page** to start with a dashboard of live readings. Packs are local, editable pages. The [plugin SDK](plugins/README.md) explains how to make another one.

| Tool | Setup and behavior |
| --- | --- |
| Text | Choose **Copy only** or **Paste**. Paste targets the last active app on Mac and the foreground app on Windows. Both modes replace the clipboard and leave the snippet there. Keep secrets out of snippets and backups. Limit 16,384 UTF-8 bytes. |
| Multi Action Switch | In **Multi Action**, enable **Alternate on success** and configure both labels and 1–16 steps per side. The second side becomes available when the first finishes successfully. A failed or cancelled run leaves the same side ready to retry. Switch state resets on host restart. |
| Audio Mixer | Choose system output or an app, then a dial, slider or mute key. Start playback in that app. Tap to mute or restore. Drag up or down on Android. In desktop Run mode drag vertically on Mac or use the range control on Windows. |
| Soundboard | Pick a local sound up to 100 MB. Choose play/stop, restart or stop all. Windows accepts WAV and MP3. Mac also accepts M4A, AAC, AIF, AIFF, CAF and FLAC. Each computer needs its own files. |
| System Monitor | CPU, memory, battery and transfer keys graph up to 30 recent readings. Memory shows GB used and left. Network rates need two samples. Use Clock for the local time. |
| Move Window / Restore Workspace | The white area of each key shows where the window will land. Choose a placement or capture up to 12 open apps, one window per app. Restore moves open windows into their saved proportions and uses the main display if a monitor is missing. Some apps enforce their own minimum size. |
| Spotify | Open the Spotify desktop app. The Now Playing key shows available track metadata, cover and progress. Tap to play or pause. Other keys cover previous, next, shuffle and repeat. macOS needs Automation access. Windows uses Spotify’s [media session](https://learn.microsoft.com/en-us/uwp/api/windows.media.control.globalsystemmediatransportcontrolssession). |
| Local Task | Select a local file or folder to open, or choose a trusted executable and enter one argument per line. Windows requires an EXE. The paired phone can trigger the configured task. Paths and arguments are stored separately on this computer in plain text. A backup keeps only the local task reference. A sequence waits for the program to exit. Cancelling the sequence leaves the program running. |
| Home Assistant | Enter your server’s base URL and a long-lived access token. Test and save, then choose an entity such as `light.desk` and an action. Supports lights, switches, fans, input booleans and scene activation. One connection serves all keys. The token stays in Keychain or Windows Credential Manager. Use HTTPS. Local HTTP sends credentials unencrypted. See the [Home Assistant API](https://contributors.home-assistant.io/core/internals/rest-api/). |
| Switch App / Trackpad | Switch App sends the system’s forward or reverse app shortcut. Open a Trackpad key on Android. One finger moves the pointer and two scroll. Tap for a click, tap with two fingers for a right click, or use the buttons. Close it with × or Back. |

On Mac, enable **Privacy & Security → Accessibility** for simulated input and window placement. Per-app mixing uses [Core Audio process taps](https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps). Allow System Audio Recording when prompted. This adjusts the selected app’s audio as it plays on a compatible stereo output. Set the channel to 100% to release it. Changing the output or restarting the app can reset its level. The system volume key controls the output itself. On Windows, choose an audio session from the suggestions or enter the process name, such as `Spotify.exe`. Matching [audio sessions](https://learn.microsoft.com/en-us/windows/win32/api/audioclient/nf-audioclient-isimpleaudiovolume-getmastervolume) share that channel.

### Mac shortcuts and Desktop

In **Edit → Shortcuts**, click the recorder and press the full key combination, then choose **Assign to Slot**. Re-record older keys if a modifier was missing. Grant MacDeck Accessibility access for shortcuts. A phone tap sends the shortcut to the active app, or to the app you last used if MacDeck is in front. **Desktop** toggles macOS Show Desktop. When working in another full-screen app, keep MacDeck in a regular window with Accessibility access. Tap **Desktop** once to reveal the desktop and again to return to the full-screen app. Switching to a different app cancels that return.

### Use Android as a Stream Deck network device

Pair Android with MacDeck on your Mac or WinDeck on your Windows PC first. The phone can then serve a keypad to Stream Deck 8 over Wi-Fi. This mode needs no USB accessory, Mobile Pro, plugin or MCP server.

1. On the paired phone or tablet, tap the Elgato switch and confirm on a trusted network.
2. Keep the mobile app and desktop host open. On first use of each model, open the Stream Deck device menu and choose **Add Network Device**. Select **MacDeck** with the matching four characters and choose **Pair Device**. If discovery misses your device, choose **Add Manually** and enter the IP address shown on the Android waiting screen.
3. Select the connected device in the editor and drag an action to a key. On the phone, tap **Elgato** at the bottom right to use it. Tap the swap arrows in the lower right to return to the MacDeck page you left. The phone remembers your choice. Both views share one connection and the switch uses no key slots.

Tap the small grid in the lower left of Stream Deck to open **Key layout** and choose **Classic (5 × 3)** or **Neo (4 × 2)**. The Neo infobar also opens the picker. Previously paired devices reconnect automatically while the apps are open. The network address remains available in Settings. While the paired phone is listening, the Mac resolves its MacDeck device name locally using the authenticated connection. The entry disappears when the phone app goes into the background, the Mac locks or the session ends.

After pairing, tap the Elgato switch and confirm the first time to enable **Stream Deck device**. On an empty deck, tap **Elgato**. All paired phones and tablets share one Classic and one Neo on the same Mac or Windows PC. Only one mobile device controls the deck at a time. Select the active phone or tablet in MacDeck **Devices**. Each keeps its own secure MacDeck pairing. If the model is already paired, let it reconnect before adding another device. Choose any profile in Stream Deck. MacDeck fills the available width and height. Elgato keys stay square. The swap arrows also work while the editor is reconnecting.

For sharper plugin icons on macOS, enable **Stream Deck** in MacDeck Settings and **MCP Deck** and **HTTP** under Stream Deck 8 → Preferences → AI. Enabling HTTP lets other local clients read and edit your profiles. MacDeck reads artwork for the visible keys from your local profiles and installed plugins, then sends it over the paired connection.

- Discord, Spotify and other supported keys can use original vectors rendered at 448 × 448 or larger PNGs. The phone checks each image against the live key before using it. **Show key names** can hide titles drawn by MacDeck. Labels baked into images stay visible.
- For Native Hardware Monitor’s default CPU and RAM area charts, the phone redraws the live trace and percentage when it can verify the reading against the graph.
- For visible Spotify keys, the phone sends an 8 × 8 brightness sample over its paired connection. MacDeck checks the Spotify plugin’s local queue and thumbnail cache against the key. It redraws matching queue text at 432 × 432 and can fetch the matching cover from Spotify’s image server. A previous track may have only a 144 × 144 thumbnail. Artwork URLs stay on the Mac.
- The phone reuses verified images for identical keys in the current session. With HTTP off, or when an image or reading cannot be matched, the phone displays the live 72 × 72 or 96 × 96 key from Stream Deck.

| Elgato key layout | Device in Stream Deck | Controls |
| --- | --- | --- |
| Classic · 5 × 3 | Stream Deck Module 15 | 15 keys |
| Neo · 4 × 2 | Stream Deck Neo | 8 keys, infobar and two page buttons |

Changing the Elgato layout leaves your MacDeck grid and pages intact. You can switch to either model from a 20-key MacDeck grid. Stream Deck keeps a separate profile for each model. Only the selected model connects. The editor may retain the other as offline. Elgato uses the same device type for both Neo colors.

Use a trusted private Wi-Fi network. MacDeck limits the device ports to the paired computer’s IPv4 address. The [network dock](https://help.elgato.com/hc/en-us/articles/48368666101905-Elgato-Network-Dock-for-Stream-Deck-Setup-Guide) protocol carries key images and key events in plaintext. Leaving the phone app, locking the host or turning off **Stream Deck device** in Settings closes the ports. If your router blocks multicast, pair by IP or connect your computer to the phone’s hotspot. The protocol reference is [DeckBridge](https://github.com/lukasMega/DeckBridge). This independent implementation was tested with Stream Deck 8 on macOS and can be affected by desktop updates.

### Arrange MacDeck keys in Stream Deck on Mac

**MacDeck Key** works with the Stream Deck desktop editor and a paired Android phone, including when the editor has no connected hardware. It needs neither Mobile Pro nor the HTTP server. Keep Stream Deck and MacDeck running on the same Mac.

1. In MacDeck **Settings**, enable **Stream Deck** and choose **Install MacDeck Key…**. You can also open **com.jk.macdeck.streamDeckPlugin** in Stream Deck. See [building the plugin](plugins/README.md#stream-deck-for-macos) if you have the source.
2. In Stream Deck, choose a profile. From **Actions → MacDeck**, drag **MacDeck Key** onto an empty slot. Select a saved MacDeck key under **Phone key**. Give keys recognizable names in MacDeck to make them easy to find.
3. On Android, tap the dots and choose **Stream Deck**. The page follows the visible editor layout without taking you away from a different phone page. Each block follows your five-column MacDeck layout. Extra blocks appear as additional pages. Only assigned MacDeck keys appear.

Moving a saved key preserves its link. Replacing or removing it in MacDeck can require choosing the key again. The plugin receives names, positions, key IDs and rendered thumbnails of placed keys through a local socket. It sends the layout back to MacDeck. Taps run on the host through the existing paired connection. The plugin does not register a physical device. Close Stream Deck or turn off the integration to remove its live pages without changing saved decks.

### Optional MCP Deck integration

Elgato requires [Virtual Stream Deck access](https://help.elgato.com/hc/en-us/articles/35492041288337-Elgato-Stream-Deck-How-to-Add-and-Remove-a-Virtual-Device-Virtual-Stream-Deck). If **Enable MCP Deck** is dimmed, connect a supported device or Stream Deck Mobile Pro. The MacDeck phone app itself does not register as USB hardware.

1. Open [Stream Deck 8](https://www.elgato.com/ww/en/explorer/products/stream-deck/sd-mcp-setup/). In **Preferences → AI**, enable **MCP Deck** and **HTTP** on the default port **29001**.
2. Select **MCP Deck** in Stream Deck and add the actions you want paired phones to run. Give each key a short title.
3. Turn on **Stream Deck** in MacDeck **Settings**. The live pages refresh every five seconds. Tap the dots on the phone or use **Show on Phone**.

Elgato lists this virtual device as **MCP Deck**. MacDeck shows its configured keys in row order, in groups of ten, up to 32. The page is called **MCP Deck** when both integrations have keys. Empty pages stay hidden. Disable HTTP in Stream Deck when no local clients need it. Other local clients can read and edit profiles while HTTP is on. MacDeck requests only an action list and individual key presses.

### Size, gestures and backup

Click an assigned Mac key and choose **Size & Gestures**. On Windows, double-click a key and open **Phone gestures**. A larger key uses empty cells to its right and below. Existing neighbors always stay visible. On portrait phones expanded layouts rotate as a group. A long press, double tap, or directional swipe can copy another action. A bound long press takes priority over repeat. Horizontal actions use the swipe on that key, so use the navigation strip to change pages. The mixer reserves vertical drags.

Open the **…** menu beside Pages on Mac or in the Windows toolbar to export or import a profile. The version 1 JSON backup contains saved pages, links, actions, snippets, local sound paths and artwork. Keep it private. Device trust, integration credentials, local task instructions and sound files stay on the host. Use a trusted profile from the same platform. Import appends pages with fresh IDs and reconnects their links. The host writes a before-import copy beside `pages.json` in `~/Library/Application Support/PhoneDeck` on Mac or `%APPDATA%\WinDeck` on Windows. Profiles have a 64 MB limit and import supports at most 256 total pages.

See the [implementation and verification plan](DECK-ROADMAP.md) for test coverage and device checks.

## What you can build

| Tiles | Behavior |
| --- | --- |
| **App / URL** | Launch an application or open a saved URL. Group the tools for one task onto a named page. |
| **Media & system** | Play/pause, next track, volume, brightness, screenshot, keep-awake. |
| **Browser** | Back, forward, refresh, next/previous tab, new tab in the active browser. |
| **Running apps** | A live page of open apps — tap to bring one forward. Refreshes as the app set changes. |
| **Keyboard** | Global shortcuts and recorded macros, including custom combos. |
| **Mac lock / unlock** | Lock the Mac, or unlock it from the phone. macOS only. |
| **Discord** | Fixed row for mic, deafen, answer, camera and screen share; second row for unread DMs and mentions with Discord's own counts. |
| **OBS** | Scene tiles generated from your scene list, plus record, stream, replay buffer and mic controls. |
| **App-triggered pages** | A page can surface itself when an app comes to the foreground — e.g. the recording deck when OBS activates. macOS only. |

Custom icons, including animated GIFs, can be assigned to any tile. The WinDeck editor can preview the same 10, 15 or 20 keys as the phone.

## Requirements

| Role | Platform |
| --- | --- |
| Host | **macOS 26.5 or later on Apple silicon** (Intel not supported) |
| Host | **Windows 10/11 x64** with WebView2 (ships with Windows 11 and current Edge) |
| Client | **Android 7.0+ (API 24)**, phone or tablet |
| Network | Both devices on the same LAN, able to reach each other |

The Mac host runs **unsandboxed** by design — sandboxing silently blocks `CGEvent` media-key injection and the `NWListener` socket, so a Stream Deck-style app can't function inside it.

## Download

| Platform | Package | Direct link |
| --- | --- | --- |
| macOS (Apple silicon) | `MacDeck.dmg` | [**Download for Mac**](https://github.com/master-x9/MacDeck/releases/latest/download/MacDeck.dmg) |
| Windows x64 | Setup installer or portable ZIP | [**Windows downloads**](https://github.com/master-x9/MacDeck/releases/latest) |
| Android phones and tablets | One signed APK for ARM and x86, 32-bit and 64-bit | [**Download MacDeck**](https://github.com/master-x9/MacDeck/releases/latest/download/MacDeck-Mobile.apk) |

Every build, plus per-file SHA-256 checksums, lives on the [releases page](https://github.com/master-x9/MacDeck/releases/latest). Mirror: [macdeck.fun](https://macdeck.fun/#download).

### Verify a download

```bash
# macOS
shasum -a 256 ~/Downloads/MacDeck.dmg
# Windows PowerShell
Get-FileHash .\WinDeck*Setup.exe -Algorithm SHA256
```

Compare against `SHA256SUMS` on the release page before opening anything. The Mac build is locally signed and has no Apple notarization. The Windows packages are unsigned.

## Install

### macOS

1. Open the disk image, drag **MacDeck** to `/Applications`, launch it.
2. Allow **Local Network** when prompted. Bonjour discovery fails silently without it.
3. Grant **Accessibility** under *System Settings → Privacy & Security* — required for media keys, shortcuts and browser control.
4. Optional: grant **Screen Recording** if you want Discord DM avatars, and allow **Automation** for System Events.

### Windows

1. Run the WinDeck Setup EXE once. If you're coming from an old portable ZIP, quit that copy first.
2. Allow WinDeck on **private networks** if Windows Firewall asks.
3. Keep the Discord desktop client installed and open if you want the Discord page.

### Android

Use the same APK on a phone or tablet with either desktop host. The app starts in landscape. Tap the page dots and choose **Settings** to change the layout or allow portrait.

1. Open the APK from Downloads. Choose **Update** for an existing MacDeck Preview installation or **Install** for a new device. Keep Preview installed so Android retains your pairing and settings. If you have the original pre-Preview app, this installs alongside it and needs a new pairing. Keep the original installed to preserve its data.
2. Allow installation from the file manager when Android asks. You can revoke that permission afterwards.
3. Keep the phone and host on the same Wi-Fi. Guest networks that isolate clients won't work.

### Stream Deck on Windows

Pair with WinDeck, then tap **Elgato** on Android and enable the network device on trusted Wi-Fi. In Stream Deck 8 choose **Add Network Device** and pair MacDeck once. If discovery fails, use **Add Manually** with the address shown in WinDeck’s Devices panel. Windows shares one Classic and one Neo identity across paired phones and tablets. Elgato key images and presses travel unencrypted.

## Quick start

1. Start the host on your computer and leave it running.
2. Open the Android app and pick your computer by name from discovery.
3. Open **Devices** (the connection status at the top of the Mac sidebar), select your phone, and tap **Codes match** on both devices only if the six digits are identical.
4. In the desktop editor, create a page — name it **Everyday**.
5. Drag **Volume Up** from the tile library onto an empty slot, then choose **Show on Phone**.
6. Tap the tile on your phone. The volume moves. Add your most-used app to the next slot.

Choose **Disconnect** to end the session. Select the phone from **Devices** when you want to reconnect. Use **Forget** to remove its saved pairing.

## OBS integration

1. In OBS 28+, enable *Tools → WebSocket Server Settings → Enable WebSocket server*, note the port and password.
2. In the host, open the OBS section of settings, enter the same port and password, **Save & Reconnect**.
3. Enable the **OBS Page**. Scenes become tiles; selecting a control in the desktop preview also fires it.

On Windows the password is stored in Credential Manager. `Previous Scene` / `Next Scene` reach scenes beyond the visible grid in large collections.

## Discord integration

Enable **Discord Calls** and keep an English-language Discord desktop window open. The first row is fixed to mic, deafen, call, camera and screen share; the second row shows up to five unread DMs and mentions, falling back to visible servers in sidebar order. The call tile opens Discord when idle, answers an incoming call, and disconnects an active one. Screen share opens Discord's own source picker.

Discord's tray-only mode, UI language and which controls are visible all affect what MacDeck can read. This page tracks Discord's UI and will occasionally need updates after Discord ships changes.

## Desktop updates

On macOS, choose **MacDeck → Check for Updates…**. Sparkle verifies the signed update against the public key in `Info.plist`. For Windows, install the new WinDeck package from [Releases](https://github.com/master-x9/MacDeck/releases/latest). For Android, install the MacDeck APK over Preview once. From 1.4.1 onward you can use **Check for updates** in the app.

Maintainers: see [`release/README.md`](release/README.md).

## Security model

- **LAN only.** WebSocket on TCP `62233`, discovery via Bonjour `_macdeck._tcp` and local UDP `62233` on Mac. No cloud relay, no telemetry, no account.
- **Encrypted session.** MacDeck verifies the pairing code before sending pages or accepting commands. Each connection uses fresh session keys and authenticated encryption.
- **Phone selection.** The desktop lists nearby phones waiting to connect. Choose a phone to pair or revoke a remembered phone in Devices.
- **Local state.** Decks, trusted phones and settings stay on the host (`AppData/Roaming/WinDeck` on Windows, Application Support on macOS).

## Architecture

Three clients, one protocol.

```
macDeckk/                 macOS host (SwiftUI, Swift 5)
  DeckNetworkManager      WebSocket, Bonjour and local discovery on port 62233
  SystemActionEngine      CGEvent key injection, app/URL launching
  OBSControlManager       obs-websocket client
  DiscordControlManager   Accessibility-tree reads, call state machine
  RemoteUnlockManager     lock/unlock
  PageStore               deck persistence
  AppFrontmostMonitor     app-triggered pages
  AppUpdates, MenuBarController, LaunchAtLoginManager

windows/                  Windows host (Python 3.11+, WebView2 dashboard)
  network.py              same protocol over asyncio
  action_engine.py        Win32 action execution
  integrations.py         Discord + OBS bridges
  app_updates.py          Velopack updater
  tests/                  unittest suite

android/                  Android client (Kotlin, Jetpack Compose, OkHttp)
  app/                    pages, tiles, pairing, in-app updater

public/, app/, lib/       macdeck.fun site (Next.js 14, Tailwind)
release/                  Sparkle + Velopack + APK signing pipeline
```

## Build from source

### macOS

Requires Xcode and an Apple silicon Mac on macOS 26.5+.

```bash
git clone https://github.com/master-x9/MacDeck.git
cd MacDeck
./release/setup-sparkle.sh   # once, before the first build
open macDeckk.xcodeproj
```

Build with `ENABLE_APP_SANDBOX=NO` (already the project default) and your own signing team. Sparkle updates need the private update key in your login Keychain.

### Windows

Requires Python 3.11+.

```bat
git clone https://github.com/master-x9/MacDeck.git
cd MacDeck\windows
run.bat                      :: install deps and start the host
build_exe.bat                :: standalone build via PyInstaller
python -m unittest discover -s tests
```

### Android

Requires JDK 17 and the Android SDK.

```bash
cd android
./gradlew assembleDebug
```

Release APKs must be signed with the same key as installed builds, or updates will be rejected.

### Website

```bash
npm install && npm run dev
```

## Releasing

Full procedure in [`release/README.md`](release/README.md): bump the Mac build number / Windows semver / Android versionCode, sign the Mac app and ZIP, run `release/prepare-updates.py` for the appcast and APK feed, build the Velopack package, upload everything to a draft release, then verify an update on a previous install before publishing.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Phone can’t find the computer | Check Local Network access on Mac and use the same Wi-Fi without client isolation. MacDeck uses Bonjour and UDP 62233 for discovery and TCP 62233 for the paired connection. Choose **Search again** to retry immediately. |
| Pairing request never resolves | Open **Devices** on the desktop and select your phone. Use the matching Android app and desktop host. |
| Media, brightness or shortcut tiles do nothing | Grant Accessibility (macOS) and retry. On Windows, check the process isn't running unelevated against an elevated app. |
| Discord tiles stay empty | Discord desktop open and in English, not tray-only. macOS also needs Accessibility. |
| OBS page blank | WebSocket server enabled in OBS, matching port and password, `Save & Reconnect` pressed. |
| No DM avatars | Screen Recording permission (macOS), or Discord hasn't exposed an image link for that row. |

Still stuck? [Open an issue](https://github.com/master-x9/MacDeck/issues) with host OS, phone model, Android version and the steps that reproduce it.

## Known limitations

- Apple silicon only; no Intel Mac build.
- The Windows host is newer and less field-tested than macOS. Lock, unlock and the lock-screen layout are macOS-exclusive.
- Discord support depends on Discord's UI and is fragile across client updates.
- No TLS, no internet-facing mode, no multi-host switching mid-session.
- The Android package keeps its historical `com.example.macdeck.preview` ID for in-place updates. The launcher shows MacDeck.

## Contributing

Issues and pull requests are welcome. Keep changes small and testable; a "lazy senior developer" rule applies — check whether the platform or an existing helper already solves it before adding a dependency.

- Host changes: add a case to the Windows `tests/` suite.
- Keep the wire protocol compatible across all three clients.
- Match the existing visual language; screenshots for UI changes.

## License

MacDeck’s source code is licensed under the [GNU Affero General Public License v3.0 only](LICENSE) (`AGPL-3.0-only`). The Gradle wrapper and JmDNS use [Apache-2.0](LICENSES/Apache-2.0.txt). The Android app includes notices for [DeckBridge](android/app/src/main/assets/DeckBridge-LICENSE.txt) and [SLF4J](android/app/src/main/assets/SLF4J-LICENSE.txt). Release source archives are available with the [GitHub releases](https://github.com/master-x9/MacDeck/releases).

## Acknowledgements

Built by [@master-x9](https://github.com/master-x9). Thanks to the OBS WebSocket and Sparkle projects, and to everyone filing Discord breakage reports.

---

<div align="center">

**[Download for Mac](https://github.com/master-x9/MacDeck/releases/latest/download/MacDeck.dmg) · [Download for Windows](https://github.com/master-x9/MacDeck/releases/latest) · [Download for Android](https://github.com/master-x9/MacDeck/releases/latest)**

[macdeck.fun](https://macdeck.fun/) · [Support the project](https://macdeck.fun/)

</div>
