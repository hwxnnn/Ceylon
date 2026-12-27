<h1 align="center">
  <img src="assets/ceylon-wordmark.png" width="480" alt="Ceylon">
</h1>

<p align="center">No more nap time for your Mac.</p>

## Quick Install

Paste this into Terminal to install or update Ceylon:

```sh
curl -fsSL https://ceylon.hwxnnn.com/install.sh | sh
```


## Features

- **Timed sessions:** Keep awake for a certain period.
- **Auto Mode:** Keep awake while chosen apps, commands, or agents are running.
- **Lid detection:** Turns off backlight when lid is closed while keeping your Mac fully awake.
- **Device protection:** Detects power loss, low battery, high heat and lets the Mac sleep.

Auto Mode supports Codex, Claude Code, Cursor, Antigravity, OpenCode, Pi, OpenClaw, and Hermes Agent. You can turn each one off, or add your own agent with a short script.

## Build

Requires macOS 14 and Xcode 26 or later.

1. Open `Ceylon.xcodeproj`.
2. Select the same development team for **Ceylon** and **CeylonHelper**.
3. Run the **Ceylon** scheme.

Closed-lid mode also requires Ceylon to be in Applications and approved in System Settings.

See the [guide](docs/guide.md) for details.
