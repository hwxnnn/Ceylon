# Ceylon guide

A minimal native macOS menu bar app. Click the cup to keep the Mac awake automatically, indefinitely, or for 15 minutes, 30 minutes, 1 hour, or 2 hours. The cup fills and its teabag label becomes transparent when a session is active. Settings uses SwiftUI’s `Settings` scene with native icon-over-label toolbar tabs, compact checkbox forms, selectable rule lists, and tooltip-only explanations. The menu bar panel shows the session status or countdown beside the Start or End button. Choose Auto or a fixed duration with the segmented picker while a session is on. Settings and Quit are in the header’s More menu. Reduce Motion makes panel transitions immediate. Requires macOS 14 or later.

## Build and run

Open `Ceylon.xcodeproj`, choose your signing team for **both** targets, and run the **Ceylon** scheme. Both app and helper must have the same Apple signing team. XcodeGen can regenerate the project from `project.yml`.

```sh
xcodegen generate
xcodebuild -project Ceylon.xcodeproj -scheme Ceylon -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/Ceylon.app
swift test
```

The provided Icon Composer artwork is the app icon, and `menubar.png` supplies the template menu bar icon. The app has no Dock icon. Ceylon remembers the last picker choice across relaunches. Press Start to use it.

## Automatic keep-awake

Start a session and select **Auto** to use the rules in **Settings → Smart**. Apps, Agents, and Commands each have a separate enable toggle. Turning a group off preserves its saved rules.

- **Apps:** select one or more `.app` bundles. Matching uses bundle identifiers, so moving an app does not break its rule.
- **Agents:** enable **Keep awake when an agent is running** to monitor Codex, Claude Code, Cursor, and OpenCode on desktop or CLI, plus Pi on the CLI, including after upgrading from older saved agent selections. These require evidence of an active local turn, including tool execution. Open idle sessions and completed/cancelled turns do not match. Supported question/approval lifecycle events suspend the match.
- **Commands:** enter an exact executable name such as `wget`, or a full path. Arguments, substrings, and shell expressions do not match. Recognized interpreter entry-point scripts are also supported. Background commands count; the command does not have to run in a particular terminal app.

Any match in an enabled group keeps the Mac awake. When the last match ends, **Allow sleep** controls whether sleep is allowed immediately or after 30 seconds, 1 minute, or 5 minutes. Auto keeps watching while sleep is allowed and reacquires the hold on the next match. Press **End** or choose another duration to stop watching. Turning every group off releases the hold and cancels a pending release delay. If a process scan fails, app rules continue to update. Ceylon retains previously matched process rules for ten seconds of retries, then applies the selected release delay.

Detection stays local. Codex and Claude Code use native process ownership and local session lifecycle records. Codex records must be held open by a live backend. Claude Code also supports a fallback to the most recently updated session in the live process’s current project; that fallback expires after five minutes without activity.

Cursor, OpenCode, and Pi report activity through small local lifecycle adapters. When one of them is installed, **Settings → Smart → Agents** shows **Install Adapters…**. Ceylon lists each change and installs only after you confirm, and only for agents whose configuration folder already exists; it never creates folders for agents you don’t use. While automatic mode and Agents are enabled, approved adapters are refreshed, so a newly installed agent is covered and Cursor’s hook follows the app if it moves. Running agents appear by product name only, such as “Codex”.

- **Cursor:** merges observer hooks into `~/.cursor/hooks.json`, retaining existing hooks and saving an original backup as `hooks.json.ceylon-backup`. The signed Ceylon executable handles these hooks without opening another app window. Prompt submission, thoughts and completed tools renew activity; final responses, stop, cancellation/denial failures, and session end release it. Cursor reloads hook configuration automatically. A silent Cursor record expires after five minutes; pending approvals without a lifecycle event cannot be identified immediately.
- **OpenCode:** installs `~/.config/opencode/plugins/ceylon-activity.js`, supporting both V1 server hooks and V2 event subscriptions. Busy/retry work holds awake; idle, completion, cancellation, errors, and shutdown release it. Pending questions, forms, and permission requests suspend activity. The adapter honors `OPENCODE_CONFIG_DIR` or `XDG_CONFIG_HOME` when set in Ceylon’s environment.
- **Pi:** installs `~/.pi/agent/extensions/ceylon-activity.js` (or `PI_CODING_AGENT_DIR`). It tracks agent start, final settlement, tool questions, session changes, and shutdown, retaining activity across automatic retries. Older versions also release once the runtime reports idle. Custom extensions that wait for user input without standard question/tool lifecycle events cannot be detected separately.

Restart OpenCode or reload its plugins if needed; run `/reload` in an already open Pi session, or restart Pi. OpenCode/Pi adapters refresh active leases every ten seconds; leases expire after 35 seconds without a refresh. Every signal is checked against a live matching process and its start time, preventing stale files or PID reuse from holding the Mac awake. Disabling Agents stops Ceylon’s agent scanning; the installed adapters remain available for the next enabled session.

Adapters save only agent/session identifiers, PID, process start time, timestamp, and working state under `~/Library/Application Support/Ceylon/AgentActivity`. Prompt and tool contents are not stored or sent anywhere. No API keys are required. Unsupported agent versions or unavailable lifecycle events leave the source inactive. Remote-only work is not detected. Explicit app and command rules continue to match presence, so selecting an agent as a custom app will still hold the Mac awake while that app is open.

**Remove Adapters** in the same place deletes only Ceylon’s `ceylon-activity.js` files and only the Cursor hook entries whose command ends in ` --ceylon-cursor-hook`, preserving other hooks and extensions. [Cursor hooks](https://cursor.com/docs/hooks), [OpenCode plugins](https://opencode.ai/v2/docs/build/plugins/), and [Pi extensions](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/extensions.md) document the lifecycle APIs used here.

## Advanced power support

**Settings → Advanced → Heat Protection** pauses manual and automatic keep-awake when macOS reports serious or critical thermal pressure. It releases system, display, and closed-lid keep-awake support so the Mac can sleep normally. Any still-active sessions resume at nominal or fair thermal pressure; timed sessions keep their original deadline. The menu and Advanced tab show when protection is active. This option is off by default and remembers your choice.

Advanced also includes these opt-in controls:

- **Pause at low battery:** releases manual and automatic keep-awake at or below a selected 10%, 20%, or 30% battery level (20% by default). It applies only while running on the internal battery. Sessions resume when connected to power or above the limit, keeping their original timer deadlines.
- **Only keep awake on power adapter:** pauses both session types on battery or UPS power, resuming when unlimited external power is available. An unavailable power-source reading also pauses this mode until external power can be confirmed.
- **End manual sessions when Mac sleeps:** clears the manual session on system sleep so it does not resume after waking. Automatic rules remain enabled. Closing the lid does not trigger this if closed-lid mode prevents system sleep.
- **When countdown ends:** **Go to sleep** ends the session and lets macOS sleep on its normal schedule. **Set to Auto** switches to automatic rules. An existing keep-awake hold lasts until the initial check returns or five seconds pass, whichever comes first. No hold is added when the timed session is already paused.
- **Show session countdown:** displays remaining time beside the menu bar cup during a timed manual session. The countdown is hidden during pauses and for indefinite or automatic sessions.

Battery and power-adapter pauses release system, display, and closed-lid support just like Heat Protection. The menu explains the current pause; Heat Protection takes precedence if multiple conditions apply. Battery monitoring uses local IOKit notifications. All choices persist across relaunches.

General contains launch at login, keep display on, keep awake with lid closed, and Lock Screen access. Manual duration is selected only in the menu bar; the last choice persists across relaunches. Display and closed-lid options apply to manual and automatic sessions.

Enable **Keep awake with lid closed** after moving the signed app to `/Applications`. macOS may request approval under **System Settings → General → Login Items & Extensions**. After approving Ceylon, return to its Settings. This option applies only during a keep-awake session. After starting one, keep the lid open while the menu says **Keep lid open**. The warning clears when the helper confirms protection. Ceylon retries a failed renewal automatically.

With this option enabled, closing the lid sets the built-in display brightness to zero and holds a display-awake assertion, even if **Keep display on** is off. Ceylon does not request display sleep on lid closure, avoiding the lock triggered by display sleep. It also renews a user-activity assertion while closed to postpone the idle screen saver. The previous brightness returns and the closed-lid display/activity assertions are released when the lid opens, closed-lid mode is disabled, or the session ends. macOS sleeps on the lid-close event itself and doesn't repeat it, so when a closed-lid hold ends while the lid is still shut (the automatic match ends, a timer expires, or a power protection pauses keep-awake), Ceylon puts the Mac to sleep as closing the lid would have. Otherwise the display Ceylon kept awake would stay on and, with display sleep set to Never, the Mac would stay awake and unlocked indefinitely. Ceylon skips this when macOS reports that closing the lid wouldn’t cause sleep, such as clamshell mode with an external display. The log records each manual start and stop and every change in automatic matches, including the matching app or process, so you can see later why the Mac stayed awake. Connected external displays are not dimmed. Brightness control uses macOS’s dynamically loaded DisplayServices interface; an unavailable interface reports an error.

Ordinary IOKit idle-sleep assertions cannot prevent lid-close sleep. The bundled root helper uses `/usr/bin/pmset -a disablesleep 1`, a system-wide override that also suppresses manual system sleep during the session. The helper saves the original `SleepDisabled` value before changing it, restores that value when stopped or disconnected, and expires a lease after 45 seconds without a renewal. A root-owned journal allows restoration after a helper crash or reboot. The helper runs only when needed: launchd starts it on demand (and once at boot to finish any restoration), and it exits after 30 idle seconds. After an app update, Ceylon compares the running helper’s code signature with the bundled one and restarts it so the new version takes over. The app also verifies that the helper is signed by the same team before talking to it. If Ceylon quits or crashes while the lid is closed, the saved brightness is restored at the next launch. It does not change display timers, hibernation, or password preferences. The helper accepts only the app identifier signed by its own Apple team. Unsigned and ad-hoc builds cannot use closed-lid mode.

Keep the Mac ventilated while running with the lid closed. Hardware, low battery, thermal limits, and managed-device restrictions may still stop work. Test lid-close behavior on the target hardware before relying on long unattended tasks.

## Keeping unlocked

Closed-lid mode keeps the display awake at zero brightness without changing password preferences. For ordinary display sleep, **Settings → General → Keep unlocked → Lock Screen Settings…** opens the macOS control. Set **Require password after screen saver begins or display is turned off** to **Never** to stay unlocked when the display turns off. This is a system-wide choice; macOS may restrict it on managed Macs or with certain iPhone Mirroring settings. Ceylon cannot unlock an already locked Mac and does not bypass password policy. Keeping apps running does not require leaving the session unlocked.

## Uninstall

Open **Settings → Advanced → Remove Ceylon’s Components…**. It ends keep-awake sessions, unregisters the closed-lid helper and login item, and removes agent adapters; then quit Ceylon and move it to the Trash. If an interrupted uninstall leaves sleep disabled, `sudo pmset -a disablesleep 0` restores normal system sleep (unless you intentionally had sleep disabled before Ceylon).

## Privacy

Ceylon has no network features, analytics, or accounts. To detect agents and commands it reads local process names, executable paths, and interpreter arguments (never environment variables), plus lifecycle fields from local Codex and Claude Code session logs. Prompt and tool contents are not stored. Everything stays on the Mac.

## Release

Release builds are distributed outside the Mac App Store with Developer ID signing and notarization. Store notarization credentials once with `xcrun notarytool store-credentials ceylon-notary --apple-id <apple-id> --team-id 867PL24QLQ`, set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, then run `Tools/release.sh`. It archives, exports with Developer ID, checks the hardened runtime, timestamps, the helper identifier, and the absence of debugging entitlements, notarizes and staples the app, and produces a notarized `dist/Ceylon-<version>.dmg`. `SKIP_NOTARIZATION=1 Tools/release.sh` performs the signing checks without submitting. Test downloads on a Mac with Gatekeeper enabled. Release builds offer to move themselves to Applications when opened elsewhere.

Diagnostics use unified logging: `log show --last 1h --predicate 'subsystem BEGINSWITH "com.hwxnnn.ceylon"'`.

## Verification

`swift test` exercises lifecycle signal expiry, live-process ownership, PID reuse, adapter installation, hook merging, closed-lid display policy and brightness restoration, helper recovery, duration calculation, rule matching, native/npm agent entry points, desktop/CLI separation, argument parsing, preference persistence, duration changes, Auto reactivation, grace periods, and live process appearance/disappearance. These tests do not change host power settings or brightness. Check `pmset -g assertions` during a session to see Ceylon’s IOKit assertions. Physical lid behavior and the system approval flow require manual verification on a MacBook.

Run `node --experimental-vm-modules Tools/VerifyAgentIntegrations.mjs` to exercise the shipped OpenCode V1/V2 and Pi adapters in isolated runtimes without starting agent requests or changing agent configuration.

For live assertion creation and release checks:

```sh
swiftc -parse-as-library Ceylon/PowerAssertions.swift Sources/CeylonCore/ClosedLidDisplay.swift Tools/VerifyPowerAssertions.swift -o /tmp/CeylonVerifyPower
/tmp/CeylonVerifyPower
```

`Tools/RenderSettings.swift` isolates defaults, disables automatic monitoring, captures native windows for all panes in light/dark with empty/populated rules and thermal/battery/adapter pauses, and tests toolbar navigation and pane sizing. `Tools/RenderMenu.swift` captures idle, indefinite, timed, matching Auto, waiting Auto, cooling, battery, adapter, and error panel states in light/dark using isolated preferences; active fixtures briefly hold only an idle-sleep assertion. `Tools/VerifyAutomation.swift` checks real model-to-monitor-to-IOKit behavior with isolated preferences, the running Codex app, and a short-lived local process fixture; it never sends an agent request. `Tools/VerifyHeatProtection.swift` simulates thermal notifications without heating the Mac and checks real system/display assertion release and recovery, Auto and timed sessions, unchanged deadlines, cancellation during a pause, hot startup, and saved preferences. `Tools/VerifyAdvancedSettings.swift` simulates battery, power-adapter, and sleep events with isolated preferences, checks real assertion release and recovery, verifies original deadlines and Auto behavior, and measures native menu bar countdown visibility. It does not sleep the Mac, change host power settings, or alter the actual battery state.

References: [SwiftUI Settings](https://developer.apple.com/documentation/swiftui/settings), [SMAppService helpers](https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos), [macOS password after display sleep](https://support.apple.com/guide/mac-help/mchlp2270/mac).
