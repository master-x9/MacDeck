# WinDeck for Windows

WinDeck pairs with the MacDeck Android app over Wi-Fi. The desktop editor has a page sidebar, a phone preview, and a bottom tile library. The preview offers Neo (4 × 2), Classic (5 × 3) and 5 × 4. Set the phone layout separately in Android Settings. Neo shows saved keys 9 and 10 on the next screen. Choose Classic in the editor to change those keys. Hidden rows stay saved. Lock, unlock and the locked-screen layout are exclusive to macOS.

## Run and pair

The phone opens in landscape. Swipe or use the white arrows on Neo to move between pages. Tap the page name or dots to choose a page or open **Settings**. Turn off **Show key names** for icons only or use **Allow portrait** to enable rotation. Editing a page leaves the phone on its current page. A new page appears in the phone menu after its first visible key. The phone icon in the sidebar marks the page in use. Click **Show on Phone** to open the selected page.

1. Run the WinDeck Setup EXE. Quit any portable copy before starting the installed app. You can also extract the complete portable ZIP and run WinDeck.exe.
2. Connect the phone and PC to the same local network. If Windows Firewall asks, allow WinDeck on the private network.
3. Open MacDeck on Android and choose the PC if prompted. If discovery stalls, open **Devices** on the PC and enter a displayed local address under **Connect by IP** on Android. Select your phone on the PC. Scan the QR code or enter the displayed code on Android.

The phone uses Bonjour/mDNS service `_macdeck._tcp` and WebSocket port 62233. The desktop dashboard listens on loopback port 62234. Pages and trusted devices are stored in the current Windows user's AppData/Roaming/WinDeck directory.

## Use the editor

Select **Edit** and click an empty key. Click a library action to assign it, or drag it onto any key. The next empty key is selected automatically after a library click. Double-click a configured key to change its label, icon or color. Drag one key onto another to swap them.

The **Key** menu offers copy and paste, page links, folders with a Back key, and Multi Actions. Each sequence holds 2–16 actions with a wait of 0–60,000 ms before each. Choose **Run** to try a key from the desktop. Press a running sequence again to cancel its remaining steps.

The host saves a copy of an existing `pages.json` as `pages-before-workflows.json` before the first page link, sequence or tool is written. Quit WinDeck before restoring a backup.

## Tools and profiles

Open **Tools** in the library to add a text snippet, mixer, soundboard, system reading, window preset, Spotify control, local task, Home Assistant key, app switch or Android trackpad. Enable **Alternate on success** in Multi Action for a switch with different actions on the two presses. Double-click the key to change its size or assign gestures.

Start playback, then open **Audio Mixer**. Choose a session from the suggestions or type the executable name, such as `Spotify.exe`. Use `system` for the main output. The mixer uses [pycaw](https://pypi.org/project/pycaw/) and controls matching sessions on the current default output. Spotify needs its own Windows media session. A browser tab playing Spotify may be identified as the browser.

Use **Marketplace** to install built-in packs or validate and import a [custom plugin](../plugins/README.md). Use the **…** menu to export a profile. Import adds trusted Windows pages after backing up the current deck in `WinDeck Before Import.json`. See the [full tools guide](../README.md#use-the-new-tools) for action limits and permissions.

## Discord calls

Enable **Discord Page (Beta)** and keep the Discord desktop window open. WinDeck reads the English accessibility labels on Discord's own buttons. The first five keys control microphone, deafen, call, camera and screen sharing. The call tile opens Discord, answers an incoming call, or disconnects. The next five keys show up to five unread DMs and server mentions, falling back to visible joined servers in sidebar order. Counts and caller artwork depend on what Discord exposes. Choose the screen or window to share in Discord. Discord's tray-only mode, language, and which call controls are visible can affect availability.

## OBS Studio

In OBS 28 or later, enable **Tools → WebSocket Server Settings → Enable WebSocket server**. In WinDeck, enable **OBS Page (Beta)**, then enter the same local port and password under **Host settings**. WinDeck saves the password in Windows Credential Manager.

Open the live OBS page to start or stop recording and streaming, switch scenes, toggle the replay buffer, or mute the configured primary microphone. In a large scene collection, **Previous Scene** and **Next Scene** reach scenes beyond the visible grid. Selecting a live control in the desktop preview also runs it.

## Build from source on Windows

With Python 3.11 or later installed, double-click **run.bat** to install the dependencies and run the desktop host. **build_exe.bat** builds a standalone executable with PyInstaller. Select a single file or a folder bundle when prompted. Run the tests with `python -m unittest discover -s tests` after installing requirements.txt.

## Windows features

Record custom key combinations in Setup. Browser Control is an optional live page in the sidebar. Installed apps use Windows Shell artwork, and website tiles fetch favicons in the background. Existing saved decks refresh their icons on startup.

Keyboard brightness appears only for available keyboard devices exposed by Windows Dynamic Lighting. Other keyboards show an unsupported/unavailable message; a laptop having an Fn backlight key does not mean it exposes a software-control API. The brightness controls use white backlighting. Manufacturer-specific lighting remains in the manufacturer's app.

The Windows release workflow checks Authenticode signatures before publishing builds. Check the publisher shown by Windows when installing. SmartScreen can still flag a new download while reputation builds. [Microsoft SmartScreen guidance](https://learn.microsoft.com/windows/apps/package-and-deploy/smartscreen-reputation)
