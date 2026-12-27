---
name: Ceylon
description: Quiet native macOS controls for keeping a Mac awake.
layout:
  settings-width: "540pt"
  general-height: "276pt"
  auto-awake-height: "676pt"
  advanced-height: "486pt"
  menu-width: "320pt"
  menu-inset: "16pt"
  menu-gap: "16pt"
  rule-row-height: "28pt"
---

# Design System: Ceylon

Ceylon is a small native utility, so its controls should feel familiar first and distinctive second. The cup artwork is its identity.

## Appearance

Let SwiftUI and AppKit handle type, colors, backgrounds, control shapes, focus, and selection. Follow the system appearance and accent color, and use the system's own materials and toolbar.

On macOS 26 and later, the menu's round button and duration picker use the system's Liquid Glass. Avoid other glass, and custom shadows, gradients, decorative symbols, and large headings.

## Settings

Three tabs with icons above labels: **General**, **Auto Mode**, and **Advanced**. Each is 540 points wide; heights are 276, 676, and 486 points. Always call the feature Auto Mode. Only the duration picker shortens it to Auto.

Put explanations in tooltips. Show errors, approvals, and pause messages only when they apply. Don't add a display selector, source editor, or temperature readout.

### General

- A centered two-column grid with trailing labels, 18-point column gaps, 20-point row gaps, and 28-point insets.
- Rows: Startup, While awake, Timer buttons, and Keep unlocked. Timer buttons has four fields for the menu's times, saved on Return or when they lose focus, with inline validation.
- Closed-lid mode and its helper approval belong here.

### Auto Mode

- Apps, Agents, and Commands each get a GroupBox with its own checkbox. Turning one off disables its editor but keeps its rules.
- Apps and Commands use bordered, selectable 72-point lists with a checkbox per rule, and Add and Remove below.
- Commands also has a text field with Return-to-add and inline validation.
- Agents shows a three-column grid of checkboxes: the built-in agents installed on this Mac, then every custom one. Uninstalled agents are hidden and keep their saved choice. Each custom agent has a pencil that opens its editor, replaced by a yellow warning with the reason in its tooltip if its script fails.
- Add Custom Agent… opens a 480-point sheet with a name, a monospaced script editor, Test with its result beside it, and Cancel and Add. Editing shows Save, plus Delete… with a confirmation.
- Copy Skill Prompt sits beside Add Custom Agent…. It says Copied for a moment without changing width.
- Agent detection needs the plugin. Until it's installed, Agents shows only a centered sparkles symbol, one line saying the plugin is required, and a prominent Install Plugin… button with a short confirmation. The agents and their saved choices appear once it's installed. Advanced can uninstall it.
- Name running agents by product only, such as “Codex”, never desktop or CLI.
- The release delay comes last.

### Advanced

Uses the same grid as General:

- **Safety:** Heat Protection.
- **Battery:** low-battery pause at 10%, 20% (default), or 30%, and power-adapter-only mode.
- **Sessions:** end manual sessions on sleep, and what happens when a countdown ends.
- **Menu bar:** optional remaining time beside the cup, matching the More menu toggle.
- **Language:** System Default, English, or 한국어. If the choice needs a relaunch, a confirmation offers Reopen Now or Later.
- **Updates:** a checkbox for automatic checks, then Check Now with the version or result beside it. Check Now becomes Update to 1.1… when there is a newer version.
- **Uninstall:** Uninstall Agent Plugin, and Remove Ceylon’s Components…, with a destructive confirmation, then an offer to quit.

New options start off. The exceptions are automatic update checks, which start on, and closed-lid mode, which also turns on Heat Protection.

## Menu bar panel

Use `MenuBarExtra` with the native window style, which supplies the material and corners.

### Layout

- 320 points wide, with 16-point side insets and a 14-point bottom inset.
- Header: “Ceylon” in the system headline style, with Settings, a Show Remaining Time in Menu Bar toggle, and Quit in the More menu. The More glyph lines up with the trailing inset. A small Update button appears before it only when there is a newer version, and a spinner replaces it during the update.
- Session row: status on the left, and a 36-point round button on the right with a play (start) or stop (end) symbol. It brightens on hover and press; its name and shortcut stay available to VoiceOver and the tooltip. It always reserves 48 points so the layout doesn't jump.
- Timed sessions show tabular digits and the end time.
- A picker always offers Auto, four times (10m, 30m, 1h, and 2h until the user changes them), and infinity. Times are labeled in whole hours or in minutes. It is a 30-point glass capsule with a pill that slides to the selected time and follows a press-and-drag. While held or moving, the pill lifts into slightly larger glass under the labels, then settles flat. With Reduce Motion on, it stays flat. The selected label scales up from 12 points regular to 13 semibold and turns the system blue as the pill arrives. Before macOS 26 it is a native segmented control. It is greyed out when no session is on, with no pill and every label alike, and stays usable during a pause. Pressing the selected time again restarts its countdown.
- Errors show Review issue, with details in its tooltip.
- Keep Command-K, Command-comma, and Command-Q.

### Motion

- The panel fades in over 180 ms and out over 140 ms. Reopening it cancels the fade-out. Its clock and scrolling stop while it's closed.
- Status and details roll like the countdown digits over 320 ms. When a detail line appears or goes, the status glides to its new height over 600 ms; the detail fades in just after it starts moving, and out before it returns. The round button's symbol morphs between play and stop with the system replace effect.
- The picker never moves, so starting or ending a session doesn't resize the panel.
- Pause warnings appear immediately. The lid warning waits one second when a session starts, since the helper normally confirms well within that. If the helper fails or disconnects, it appears immediately.
- With Reduce Motion on, skip straight to the final state.

### Behavior

- Start uses the last chosen duration, even after a relaunch.
- Auto Mode shows Awake with what matched below it, or just Waiting while nothing matches. It runs until End or another duration is chosen, and allows sleep once the last match ends and the delay passes.
- Heat, battery, and adapter protection can pause any session without moving its deadline. The menu explains why and still lets you end the session. If several apply, heat comes first, then low battery, then the adapter.
- The menu bar countdown is hidden during pauses and for unlimited or Auto Mode sessions.
- When a countdown ends, either allow sleep (Go to sleep) or switch to Auto Mode (Set to Auto).

## Artwork

Keep `Ceylon.icon` and `menubar.png` unchanged. The menu bar image is 24 × 16.2 points. When active, the cup is filled at full opacity with a transparent teabag label. When idle, it's an outline at half opacity.

## Verification

The native source and window captures define the UI. Browser previews are historical and aren't a visual spec.

- `Tools/RenderSettings.swift`: every tab in light and dark, with empty, populated, and paused states, plus toolbar navigation and sizing.
- `Tools/RenderMenu.swift`: every menu state, including pauses and errors.
- `Tools/VerifyAdvancedSettings.swift`: pausing and resuming, timers, Auto Mode, simulated sleep, saved preferences, and the countdown.

By hand, check that Settings opens, and try focus, checkboxes, adding and removing rules, and keyboard shortcuts.
