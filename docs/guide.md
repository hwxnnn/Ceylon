# Ceylon guide

Ceylon is a small menu bar app that keeps your Mac awake. It needs macOS 14 or later.

Click the cup, then press the play button. While a session is on, use the time picker to choose **Auto**, 15 minutes, 30 minutes, 1 hour, 2 hours, or no limit. Press the selected time again to restart its countdown. To use other times, change them in **Settings → General → Timer buttons**: enter minutes, or a time such as `1h 30m`, up to 24 hours. A countdown that's already running isn't changed. The picker is greyed out when Ceylon is off. The cup fills while a session is active, and Ceylon remembers your last choice. Settings, Quit, and the switch for showing the remaining time in the menu bar are in the **More** menu.

## Language

Ceylon is available in English and Korean, and follows your Mac's language. To choose one yourself, use **Settings → Advanced → Language**, then reopen Ceylon when asked. Reopening ends the current session. This is the same setting as Ceylon's entry in **System Settings → General → Language & Region → Applications**.

Translations are in `Ceylon/Localizable.xcstrings`. New text needs a Korean entry there. Messages sent by the closed-lid helper are added by hand, because the helper itself always replies in English.

## Build and run

Open `Ceylon.xcodeproj`, choose the same signing team for **both** targets, and run the **Ceylon** scheme. Or use the command line:

```sh
xcodegen generate   # only to regenerate the project from project.yml
xcodebuild -project Ceylon.xcodeproj -scheme Ceylon -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/Ceylon.app
swift test
```

## Auto Awake

Choose **Auto** to keep the Mac awake only while something you care about is running. Set the rules in **Settings → Auto Awake**:

- **Apps:** any app you pick, while it's open. Moving the app doesn't break its rule.
- **Agents:** Codex, Claude Code, Cursor, OpenCode, and Antigravity (desktop or CLI), and Pi (CLI). They count only while working on a turn, not while idle. Most stop counting when they ask you a question. An approval prompt can keep the Mac awake for up to five minutes, as described below. Settings lists the ones installed on this Mac. Untick any you don't want detected, or [add your own](#custom-agents).
- **Commands:** an exact name such as `wget`, or a full path. Scripts run by common interpreters work too, including `deno run`, `bun run`, and Python modules started with `-m`. So do commands run with `sudo`, but not scripts, because macOS hides what a root interpreter is running. Arguments, partial names, and shell expressions don't work.

One match is enough. After the last one ends, **Allow sleep** decides whether the Mac can sleep right away or after 30 seconds, 1 minute, or 5 minutes. Auto Awake keeps watching until you press the stop button or choose a duration.

Turning a group off keeps its rules. Turning them all off lets the Mac sleep without the delay. If Ceylon can't read running processes, it keeps the previous matches for up to ten seconds, then applies the delay.

### How agents are detected

Everything is read locally; work that runs only on a remote machine isn't detected.

Agent detection needs the Ceylon plugin. Until it's installed, no agent is detected, including Codex, Claude Code, and custom agents. Click **Install Plugin…** in the Agents group, then confirm. The table below lists what it changes.

**Codex and Claude Code** need no changes of their own. Claude Code keeps a small status file for each open session, which says whether it's working or waiting for you, and Ceylon follows it. For Codex, and versions of Claude Code without that file, Ceylon reads the session logs and checks that the process is still running.

Those logs don't mention approval prompts. When a log has been quiet for five minutes in the middle of a turn, Ceylon looks for a command the agent is still running, or a working Claude Code subagent, and otherwise treats the agent as waiting for you. A tool that runs inside the agent for longer than that, without a command of its own, isn't noticed. Codex always counts until its turn ends if its approval policy is `never`, or if it isn't waiting for a tool.

**Cursor, OpenCode, Antigravity, and Pi** report their activity through the plugin. Ceylon only touches installed agents that already have a configuration folder, and adds the plugin to newly installed ones when Auto Awake starts.

| Agent | What's added | Good to know |
| --- | --- | --- |
| Cursor | Hooks in `~/.cursor/hooks.json` | A pending approval may not be noticed right away. |
| Antigravity | A `ceylon-activity` hook in `~/.gemini/config/hooks.json` | A pending approval, or a turn you cancel with Esc, can keep the Mac awake for up to five minutes. |
| OpenCode | `~/.config/opencode/plugins/ceylon-activity.js` | Respects `OPENCODE_CONFIG_DIR` and `XDG_CONFIG_HOME`. Restart it or reload plugins if needed. |
| Pi | `~/.pi/agent/extensions/ceylon-activity.js` | Respects `PI_CODING_AGENT_DIR`. Run `/reload` or restart it if it's already open. Prompts from other extensions count as waiting for you, in Pi versions that report them. |

Your existing hooks and the file's formatting are kept, and the original file is saved as `hooks.json.ceylon-backup`. Cursor and Antigravity activity expires after five minutes of silence, so a single longer tool run or background command can let the Mac sleep early. OpenCode and Pi check in every ten seconds and expire after 35.

The plugin saves only agent and session IDs, process details, a timestamp, and whether the agent is working. These go in `~/Library/Application Support/Ceylon/AgentActivity`. Prompts and tool contents are never saved.

To remove the plugin, use **Settings → Advanced → Uninstall Agent Plugin**, which removes only what Ceylon added and turns off agent detection. Unticking an agent stops detection but leaves the plugin in place.

**If an installed agent isn't listed,** its command is probably in a folder Ceylon doesn't check. Start the agent, then reopen the Auto Awake tab. It stays listed until Ceylon quits.

If you add an agent under **Apps** instead, it counts whenever it's open, even when idle.

APIs the plugin uses: [Cursor hooks](https://cursor.com/docs/hooks), [OpenCode plugins](https://opencode.ai/v2/docs/build/plugins/), [Pi extensions](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/extensions.md).

### Custom agents

To support another agent, click **Add Custom Agent…** in the Agents group and write a short script that says whether it's working:

| Exit status | Meaning |
| --- | --- |
| `0` | Working: keep the Mac awake |
| `1` | Idle |
| Anything else | Error |

This example counts an agent as working while it's open and one of its session files changed in the last minute:

```sh
#!/bin/sh
pgrep -xq my-agent || exit 1
find ~/.my-agent/sessions -type f -mtime -60s | grep -q .
```

Press **Test** to run the script once before saving. The pencil beside an agent opens it for editing or deletion.

- Ceylon runs each ticked script every 10 seconds, only while Auto Awake is on. A script has five seconds to finish; then it and anything it started are stopped.
- Any language works. Set it on the first line, such as `#!/usr/bin/env python3`. Without one, `sh` is used.
- Scripts start in your home folder. Their `PATH` covers the system folders, Homebrew, and `~/.local/bin`, but your shell profile isn't loaded.
- After an error, a warning replaces the pencil; hover over it for the reason. A second error in a row counts as idle.

Scripts run with your user account's permissions, so only add ones you trust.

## Protection and session options

These are in **Settings → Advanced**. All are optional, but turning on closed-lid mode also turns on Heat Protection.

- **Heat Protection:** pauses when macOS reports serious or critical heat, and resumes once it cools.
- **Pause at low battery:** pauses at 10%, 20% (default), or 30% when running on battery.
- **Only keep awake on power adapter:** pauses on battery or UPS power, or when the power source can't be read.
- **End manual sessions when Mac sleeps:** a manual session won't resume after waking. Auto Awake rules stay on.
- **When countdown ends:** **Go to sleep** (default) lets the Mac sleep on its normal schedule. **Set to Auto** switches to Auto Awake, staying awake until the first successful check, or ten seconds at most.
- **Show remaining time:** shows the time left in a timed session beside the cup. You can also switch it from the **More** menu.

Pauses apply to both manual sessions and Auto Awake. Timers keep running during a pause, and the menu tells you why Ceylon is paused.

## Keeping awake with the lid closed

1. Move the signed app to `/Applications`. Unsigned and ad-hoc builds can't use this feature.
2. Turn on **Settings → General → Keep awake with lid closed**.
3. If macOS asks, approve Ceylon in **System Settings → General → Login Items & Extensions**.
4. Start a session and wait a second or two. If the menu shows **Keep lid open**, lid protection isn't ready, so wait for that to disappear before closing the lid.

> [!WARNING]
> Keep the Mac ventilated. Heat, low battery, hardware limits, or management policies can still stop your work, so test this on your Mac before relying on it.

**Built-in display only:** closing the lid turns the brightness down to zero but keeps the display awake, so the Mac doesn't lock. Brightness returns when you open the lid. If Ceylon quits unexpectedly, it's restored at the next launch.

**External display connected:** Ceylon follows **Keep display on** and never dims external displays.

**When the session ends with the lid shut:** Ceylon puts the Mac to sleep after two seconds of stable readings. It doesn't if an external display is connected on adapter power, if a reading is unknown or changes, or if macOS says closing the lid wouldn't cause sleep.

### How it works

Normal keep-awake requests can't stop lid-close sleep, so a root helper runs `pmset -a disablesleep 1`. This also blocks manual sleep during the session.

The helper saves your original setting and restores it when the session ends, the app disconnects, or 45 seconds pass without a renewal. It can also recover after a crash or reboot. It starts on demand and at boot, quits after 30 idle seconds, and accepts only the Ceylon app signed by the same team. Display timers, hibernation, and password settings aren't changed.

## Staying unlocked

To stay unlocked when the display turns off, open **Settings → General → Lock Screen Settings…** and set **Require password after screen saver begins or display is turned off** to **Never**. This affects the whole Mac, and may be restricted on managed Macs or by some iPhone Mirroring settings.

Your apps keep running even if the Mac locks. Ceylon can't unlock a Mac or bypass its password policy.

## Uninstall

1. Click **Settings → Advanced → Remove Ceylon’s Components…**. This ends sessions and removes the helper, login item, and plugin.
2. Quit Ceylon and move it to the Trash.

If an interrupted uninstall leaves sleep disabled, run `sudo pmset -a disablesleep 0`. Skip this if you had disabled sleep yourself.

## Privacy

Ceylon has no network features, analytics, or accounts. It reads process names, paths, and interpreter arguments (never environment variables), plus activity details from Codex and Claude Code logs. Prompts and tool contents aren't stored, and Ceylon sends nothing off your Mac. Custom agent scripts can do whatever you write in them.

## Troubleshooting

The log shows when sessions started and ended, and which app or process kept the Mac awake. It's in English in every language, apart from errors worded by macOS:

```sh
log show --last 1h --predicate 'subsystem BEGINSWITH "com.hwxnnn.ceylon"'
```

To see what's keeping the Mac awake now, run `pmset -g assertions`.

## Release

Ceylon is distributed outside the Mac App Store, signed with Developer ID. Version 1.0 is a zip that isn't notarized. The steps below make a notarized disk image.

1. Save your notarization credentials once:

   ```sh
   xcrun notarytool store-credentials ceylon-notary --apple-id <apple-id> --team-id 867PL24QLQ
   ```

2. Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`.
3. Run `Tools/release.sh`. It builds, signs, checks, and notarizes `dist/Ceylon-<version>.dmg`.
4. Test the download on a Mac with Gatekeeper on.

To check signing without notarizing, run `SKIP_NOTARIZATION=1 Tools/release.sh`.

## Tests

| Command or file | What it checks |
| --- | --- |
| `swift test` | Core logic, including running custom agent scripts. Doesn't change power settings or brightness. |
| `Tools/verify-reliability.sh --simulated` | Countdown handoffs, stalled scans, custom agents, lid and dock changes, unnecessary menu bar redraws, and helper cleanup. Without `--simulated`, it also checks real keep-awake requests. Never puts the Mac to sleep. |
| `node --experimental-vm-modules Tools/VerifyAgentIntegrations.mjs` | The OpenCode and Pi parts of the plugin, without contacting an agent. |
| `Tools/VerifyPowerAssertions.swift` | Creating and releasing real keep-awake requests (command below). |
| `Tools/VerifyAutomation.swift` | Auto Awake from detection to power request. Needs Codex running. |
| `Tools/VerifyHeatProtection.swift` | Pausing and resuming with simulated heat. |
| `Tools/VerifyAdvancedSettings.swift` | Battery, adapter, and sleep options with simulated events. |
| `Tools/RenderSettings.swift`, `Tools/RenderMenu.swift` | Light and dark captures of Settings and the menu. |

```sh
swiftc -parse-as-library Ceylon/PowerAssertions.swift Sources/CeylonCore/ClosedLidDisplay.swift Sources/CeylonCore/PowerProtection.swift Tools/VerifyPowerAssertions.swift -o /tmp/CeylonVerifyPower
/tmp/CeylonVerifyPower
```

Closing a real lid and approving the helper must be tested by hand on a MacBook.

Apple references: [SwiftUI Settings](https://developer.apple.com/documentation/swiftui/settings), [SMAppService helpers](https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos), [password after display sleep](https://support.apple.com/guide/mac-help/mchlp2270/mac).
