---
name: Ceylon
description: Quiet native macOS controls for keeping a Mac awake.
layout:
  settings-width: "540pt"
  general-height: "232pt"
  smart-height: "652pt"
  advanced-height: "330pt"
  menu-width: "320pt"
  menu-inset: "16pt"
  menu-gap: "16pt"
  rule-row-height: "28pt"
---

# Design System: Ceylon

Use the system. Ceylon is a small native utility: controls should feel familiar before they look distinctive. The supplied cup artwork is its identity.

## Appearance

SwiftUI and AppKit own typography, semantic colors, backgrounds, control shapes, focus, and selection. The panel and Settings follow the system appearance and accent color. The current macOS SDK supplies the system's material and toolbar treatments. Avoid app-defined glass, shadows, gradients, decorative symbols, and large headings.

## Settings

Settings uses compact native preferences. Preserve the original icon-over-label toolbar destinations: General, Smart, and Advanced. Pane width is 540 points; content heights are 232, 652, and 330 points respectively.

General is a centered two-column Grid with trailing labels, 18-point column gaps, 20-point row gaps, and 28-point pane insets. Startup, While awake, and Keep unlocked group the original checkbox controls and Lock Screen action. Closed-lid behavior and conditional helper approval remain in General.

Smart uses the original separate Apps, Agents, and Commands GroupBoxes. Each group has its own checkbox; Apps and Commands have selectable bordered 72-point lists with per-rule checkboxes. Add and selected-rule Remove buttons remain below the lists. Agents shows supported names and coverage; all agents are monitored together. When Cursor, OpenCode, or Pi is installed, Agents adds one row with adapter status and an Install Adapters… button (its confirmation lists each change) or a Remove Adapters button. Running agents are named by product only, such as “Codex”, without a desktop or CLI variant. Commands retains its text field, Return-to-add, and inline validation. Release delay follows the groups. Disabled groups preserve their rules and disable only their editors.

Advanced uses the same centered two-column Grid as General. Safety contains Heat Protection. Battery contains low-battery protection with a 10%, 20%, or 30% limit and power-adapter-only operation. Sessions can end manual ownership when the Mac sleeps. Menu bar can show a countdown beside the cup during timed manual sessions. Uninstall has a Remove Ceylon’s Components… button with a destructive confirmation and a completion alert offering to quit. New controls are opt-in, except that enabling closed-lid mode also turns on Heat Protection; the initial battery limit is 20%. Cooling and battery pause status appear only when applicable. Explanations remain in help tooltips; errors and approval actions appear only when relevant. Settings uses system typography and appearance, with no custom display selector, source editor, or thermal readout.

The menu bar panel retains its separately requested design and interactions.

## Menu bar panel

Use `MenuBarExtra` with the native window style. The window supplies the panel material and corner treatment. Content is 320 points wide with 16-point side insets. The header shows Ceylon in the system headline style. Settings and Quit live in the More menu.

The session status aligns with the panel’s leading inset, and the standard bordered Start or End button aligns with its trailing inset. The button starts or ends the selected session. A timed session shows tabular digits and its end time. The panel's bottom inset is 14 points, and the More button's glyph aligns with the trailing inset. The 48-point session row reserves its height as details change. The panel fades in over 180 milliseconds when opened and out over 140 milliseconds when closed; reopening during the fade cancels it. Session text dissolves over 200 milliseconds, countdown digits roll, and the Start/End symbol swaps with the system replace effect. The duration picker and details ease in; the picker leaves at once because the panel resizes immediately. Pause and lid-protection warnings appear immediately. Reduce Motion shows the settled state, including when opening and closing.

While a session is on, a native segmented picker offers Auto, 15m, 30m, 1h, 2h, and infinity. Start uses the last choice across relaunches. Auto shows the matching source or waiting status beside End. Errors expose Review issue with the error in help. Preserve Command-K, Command-comma, and Command-Q.

Auto monitors Smart rules until End or another duration is selected. It allows sleep after the last match ends and the configured release delay elapses. Heat Protection, low-battery protection, and power-adapter-only operation can pause any hold while preserving a timed session’s deadline. The menu explains the pause and allows the session to end. Heat Protection takes precedence when several pause conditions apply. The optional menu bar countdown is hidden during pauses and for indefinite or automatic sessions.

## Artwork

Preserve `Ceylon.icon` and `menubar.png`. The menu bar template image is 24 × 16.2 points. The active cup is filled at full opacity with a transparent teabag label; the idle outline is shown at half opacity.

## Verification

Native source and window captures define the UI. `Tools/RenderSettings.swift` uses isolated preferences, renders all destinations in light and dark appearances with default, populated, cooling, low-battery, and adapter-required fixtures, and exercises the real toolbar's navigation and pane sizing. `Tools/RenderMenu.swift` covers idle, indefinite, timed, matching Auto, waiting Auto, cooling, low-battery, adapter-required, and error states. `Tools/VerifyAdvancedSettings.swift` checks real assertion release and recovery, timer preservation, Auto behavior, simulated sleep, saved preferences, and native menu bar countdown visibility. Live checks should exercise Settings opening, native focus, switch bindings, rule selection/removal, and keyboard shortcuts. Browser sidecars are historical semantic previews, not native visual specifications.
