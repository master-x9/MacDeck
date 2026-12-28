# MacDeck plugin SDK

Version 1 plugins are editable pages described in JSON. The same file works on macOS and Windows. The desktop app translates the actions into native keys. Installing a pack adds one page, leaving your existing pages in place. The built-in Marketplace works offline. It has no public upload service or executable plugin runtime. Elgato plugin binaries and Marketplace accounts are separate.

## Try the example

1. Copy [Focus.json](Focus.json) and edit its name or keys. Save it as UTF-8 JSON.
2. From the project root, run `python3 -B windows/plugin_sdk.py plugins/Focus.json`. In Windows PowerShell you can use `py -3 windows/plugin_sdk.py plugins/Focus.json`. The command checks the file without launching the host or running any keys.
3. Open **Marketplace → Import Plugin…** in the desktop editor. Check the action names and destination URLs, then choose **Install Page**.
4. Choose **Run** to try the keys. Move, rename, resize or delete them like any other keys. Changes to the original JSON do not change installed pages.

## File format

A file holds exactly one object of up to 65,536 bytes. Field names and action values are case sensitive. Use a descriptive title so people understand what a key will do.

| Field | Required value |
| --- | --- |
| `version` | Integer `1` |
| `name` | Page name, 1–64 characters |
| `description` | What the pack does, 1–200 characters |
| `keys` | Ordered list of 1–20 keys |

Each key has exactly four string fields. Use `title` for the label (1–48 characters), `color` for one of `graphite`, `blue`, `teal`, `violet`, `amber` and `red`, and the following pairs of `kind` and `value`. Keep values printable and within 2,048 characters.

| kind | Accepted values |
| --- | --- |
| `widget` | `CPU`, `Memory`, `Battery`, `Download`, `Upload`, `Clock` |
| `volume` | `dial`, `slider`, `mute` for the system output |
| `spotify` | `playPause`, `previous`, `next`, `shuffle`, `repeat` |
| `window` | `Left half`, `Right half`, `Top half`, `Bottom half`, `Top left`, `Top right`, `Bottom left`, `Bottom right`, `Center`, `Fill screen`, `Next display` |
| `system` | `previousTrack`, `playPause`, `nextTrack`, `mute`, `volumeDown`, `volumeUp`, `brightnessDown`, `brightnessUp`, `keepAwake`, `missionControl`, `desktop` |
| `shortcut` | `Undo`, `Redo`, `Find`, `Select all`, `Save`, `Copy`, `Paste`, `Bold`, `Italic`, `Underline` |
| `website` | An HTTPS URL including the hostname, without embedded credentials |

The host fills keys from left to right. Neo shows eight keys at a time with actions 9 and 10 on the next screen. Choose Classic for 15 keys or 5 × 4 for 20 keys in Android Settings. Brightness, window placement, mixer and Spotify actions depend on the connected computer and its permissions. Keyboard shortcuts act on the focused app.

The validator rejects unknown fields and action kinds. Scripts, local executable paths, arbitrary keystrokes, pointer input, unlock operations, access tokens and Home Assistant endpoints are outside this format. Configure personal actions in **Tools** after installation. Never put a secret in a pack, including in its website URLs.

The six built-in examples share the [catalog](../macDeckk/DeckCatalog.json). Copy a single object from that array if you want a larger starting point.

## Stream Deck for macOS

[MacDeck Key](com.jk.macdeck.sdPlugin) is a separate Elgato action for Stream Deck 7.6 or later on a Mac that runs MacDeck. Stream Deck supplies its Node.js runtime. Use Node.js 24 for local tests. From the repository root, with the Mac build dependencies and the Python transport test environment available, run

    tests/check-mac.sh --editor --transport
    npx --yes --package @elgato/cli@1.10.8 streamdeck pack plugins/com.jk.macdeck.sdPlugin -o build
    open build/com.jk.macdeck.streamDeckPlugin

Follow the [phone setup instructions](../README.md#arrange-macdeck-keys-in-stream-deck-on-mac). Stream Deck stores only the saved key ID in the plugin’s per-key settings. No server port, access token, action script or custom driver is required. A key shows **Choose key** until assigned, **Offline** when MacDeck is disconnected and **Reassign** when the saved key is unavailable.
