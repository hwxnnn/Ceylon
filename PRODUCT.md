# Product

<!-- impeccable:product-schema 1 -->

## Platform

Native macOS.

## Stack

SwiftUI with AppKit, IOKit power assertions, and a ServiceManagement helper. The user specifically asked for SwiftUI Settings.

## Product Purpose

Keep a Mac awake with a simple menu bar control. It can also run with the lid closed, keeping the built-in display awake at zero brightness so the Mac doesn't lock. For ordinary display sleep, it links to the macOS Lock Screen settings.

## Capabilities and Constraints

### Interface

- A compact menu bar panel shows the status or countdown beside a round play or stop button. Auto comes first in the duration picker, which is always visible but greyed out when no session is on, and the last choice is remembered. Settings, the remaining-time toggle, and Quit are in the More menu.
- Settings uses native tabs, checkboxes, and lists, and follows the system appearance.
- **General:** login, display, closed-lid mode, helper approval, the menu's four times, and Lock Screen access.
- **Auto Mode:** Apps, Agents, and Commands, then the release delay.
- **Advanced:** Heat Protection, low-battery and power-adapter options, ending manual sessions on sleep, what happens when a countdown ends (Go to sleep by default, or Set to Auto), the menu bar countdown, language, updates, and uninstall.
- Keep it quiet: subtle fades, no unnecessary text or icons, explanations in tooltips, and errors or approvals only when needed.

### Auto Mode

- Keeps the Mac awake while any enabled rule matches: an open app, a working agent, or an exact command name or path such as `wget`.
- Supports Codex, Claude Code, Cursor, OpenCode, and Antigravity on desktop and CLI, Pi on CLI, OpenClaw, and Hermes Agent. Settings lists only those installed. Each can be turned off, all are on by default, and they're named by product only, such as “Codex”.
- Users can add other agents with a script: exit 0 means working, 1 means idle, anything else is an error. It runs only during Auto Mode or when tested.
- A copied prompt installs a skill, included in the app, that lets a coding agent write, test, and add these scripts. It adds them with a command, never by editing preferences.
- Agents count only during an active turn. Claude Code's status file says when it's waiting. Codex doesn't log approval prompts, so after five quiet minutes only a running command counts, unless Codex can't be asking. Claude Code versions without a status file follow the same rule. Apps and commands count whenever they're running.
- When all matches end, the Mac can sleep immediately or after the chosen delay. A new match keeps it awake again.
- Turning a group off keeps its rules. Turning them all off ends Auto Mode and any pending delay. End or another duration also stops it.

### Agent detection

- Codex and Claude Code are detected from local processes and session records. Hermes Agent answers on a local socket.
- Detecting any agent requires the plugin, called “플러그인” in Korean. It's installed only after the user confirms. It adds local hooks for Cursor and Antigravity and extensions for OpenCode, Pi, and OpenClaw, only if they're installed and have a configuration folder. Codex, Claude Code, Hermes Agent, and custom agents are off without it too.
- The plugin preserves existing configuration, and each signal is checked against the process that sent it. Message text isn't kept.

### Updates

- Checks this project's latest GitHub release at launch, daily, and when asked. Automatic checks are on by default and can be turned off.
- Never downloads or installs without a confirmation. Installing ends the session and reopens Ceylon.
- Only installs a release that's intact, signed by the same team, newer, and able to run on this macOS.
- This is Ceylon's only use of the network.

### Languages

- English and Korean, following the system unless the user picks one in Advanced. That choice is the same per-app language macOS uses. Agent and product names stay in English.
- In Korean, Auto Mode is “자동”, keeping awake is “깨우기”, and the lid is “화면”. Never use “잠자기”. Instructions end in “-세요”. Names of macOS settings match macOS.
- In both languages, call the helper just Ceylon in the app.

### Limits

- New behavior is opt-in, except that automatic update checks are on, and closed-lid mode also turns on Heat Protection.
- Power protection pauses manual sessions and Auto Mode without moving timer deadlines.
- Closed-lid mode needs privileged power management.
- macOS controls the password policy.

## Brand Commitments

Keep the Ceylon name and the supplied `Ceylon.icon` and `menubar.png` artwork.
