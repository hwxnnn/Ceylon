<p align="center">
  <img src="assets/ceylon-icon.png" width="128" height="128" alt="Ceylon app icon">
</p>

<h1 align="center">Ceylon</h1>

<p align="center">
Keep your Mac awake from the menu bar.<br>
Click the cup, start a timer, or let your work decide when the Mac can sleep.
</p>

<p align="center">
A native macOS utility for long builds, downloads, and coding sessions.<br>
No Dock icon, accounts, or analytics.
</p>

---

## Screenshots

<table>
  <tr>
    <td align="center"><img src="assets/timed-session.png" width="300" alt="Ceylon menu showing a running countdown"><br><sub>Timed session</sub></td>
    <td align="center"><img src="assets/auto-session.png" width="300" alt="Ceylon menu showing an active Auto match"><br><sub>Auto session</sub></td>
    <td align="center"><img src="assets/advanced-settings.png" width="300" alt="Ceylon Advanced settings with countdown and power controls"><br><sub>Advanced settings</sub></td>
  </tr>
</table>

## Features

**Manual sessions**
Keep the Mac awake for 15 minutes, 30 minutes, one hour, two hours, or until you stop it. An optional countdown sits beside the cup.

**Auto**
Keep awake while selected apps are open, commands are running, or supported coding agents are working. Choose how long to wait before allowing sleep after the last match.

**Countdown handoff**
When a timer ends, let the Mac sleep normally or switch to Auto. Ceylon can briefly preserve the current hold while it checks for matching rules.

**Power protections**
Pause sessions at a low battery level or high thermal pressure, or allow them only on a power adapter.

**Display and lid controls**
Optionally keep the display on. Closed-lid mode uses the bundled helper and requires a properly signed app in Applications and macOS approval.

**Local activity monitoring**
Rules and activity detection run on your Mac. No prompts or tool outputs are stored by Ceylon.

## Requirements

- macOS 14.0 (Sonoma) or later
- Xcode 26 or later to build the included Icon Composer artwork
- Closed-lid mode requires the app and helper to be signed with the same Apple team

## Building

1. Clone the repository.
2. Open `Ceylon.xcodeproj` in Xcode.
3. Select your Development Team for both the **Ceylon** and **CeylonHelper** targets.
4. Run the **Ceylon** scheme (`Cmd + R`).

The helper is embedded during the build. Run `swift test` for the core test suite, or see the [full guide](docs/guide.md) for setup, supported agents, and verification.
