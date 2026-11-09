---
name: Ceylon
description: Quiet native macOS controls for keeping a Mac awake.
layout:
  settings-width: "540pt"
  general-height: "232pt"
  smart-height: "652pt"
  advanced-height: "330pt"
  menu-width: "328pt"
  menu-inset: "20pt"
  menu-gap: "16pt"
  session-indicator: "60pt"
  rule-row-height: "28pt"
---

# Design System: Ceylon

Use the system. Ceylon is a small native utility: controls should feel familiar before they look distinctive. The supplied cup artwork is its identity.

## Appearance

SwiftUI and AppKit own typography, semantic colors, backgrounds, control shapes, focus, and selection. Support light and dark appearances without a custom palette or accent. The current macOS SDK supplies the system's material and toolbar treatments. Avoid app-defined glass, shadows, gradients, decorative symbols, and large headings.

## Settings

Settings uses compact native preferences. Preserve the original icon-over-label toolbar destinations: General, Smart, and Advanced. Pane width is 540 points; content heights are 232, 652, and 330 points respectively.

General is a centered two-column Grid with trailing labels, 18-point column gaps, 20-point row gaps, and 28-point pane insets. Startup, While awake, and Keep unlocked group the original checkbox controls and Lock Screen action. Closed-lid behavior and conditional helper approval remain in General.

Smart uses the original separate Apps, Agents, and Commands GroupBoxes. Each group has its own checkbox; Apps and Commands have selectable bordered 72-point lists with per-rule checkboxes. Add and selected-rule Remove buttons remain below the lists. Agents shows supported names and coverage; all agents are monitored together. When Cursor, OpenCode, or Pi is installed, Agents adds one row with adapter status and an Install Adapters… button (its confirmation lists each change) or a Remove Adapters button. Running agents are named by product only, such as “Codex”, without a desktop or CLI variant. Commands retains its text field, Return-to-add, and inline validation. Release delay follows the groups. Disabled groups preserve their rules and disable only their editors.

Advanced uses the same centered two-column Grid as General. Safety contains Heat Protection. Battery contains low-battery protection with a 10%, 20%, or 30% limit and power-adapter-only operation. Sessions can end manual ownership when the Mac sleeps. Menu bar can show a countdown beside the cup during timed manual sessions. Uninstall has a Remove Ceylon’s Components… button with a destructive confirmation and a completion alert offering to quit. New controls are opt-in, except that enabling closed-lid mode also turns on Heat Protection; the initial battery limit is 20%. Cooling and battery pause status appear only when applicable. Explanations remain in help tooltips; errors and approval actions appear only when relevant. Settings uses system typography and appearance, with no custom display selector, source editor, or thermal readout.

The menu bar panel retains its separately requested design and interactions.

## Menu bar panel

Use `MenuBarExtra` with the native `.window` style. Its system-provided window owns materials and rounded corners. Content is 328 points wide with 20-point horizontal insets. The session is the visual center, rather than a stack of settings.

The quiet header contains the Ceylon name, a More menu containing Settings and Quit. The main area pairs a large state or live countdown with a 60-point circular Start/End control using SF Symbols. Timed sessions show remaining time and their end time; the ring reflects the remaining fraction. Panel text fades in on opening and crossfades when status or details change. Countdown digits retain their native rolling numeric transition; Reduce Motion disables the transition and press scaling. Indefinite and automatic sessions show Awake. Cooling clearly pauses the status and prevents starting a new manual session; ending an existing session remains available.

A single segmented duration strip offers 15m, 30m, 1h, 2h, and infinity. The circle itself is the Start/End button, using play.fill or stop.fill. It controls manual ownership; automatic work remains independent. The lower strip contains only the Automatic Awake switch and, while enabled, its current source or actionable status. Idle checking/waiting-for-match text is hidden. Errors add a small Review issue action, with the error in help. Preserve Command-K, Command-comma, and Command-Q.

Use native segmented controls, buttons, menus, and focus feedback. The session readout uses system rounded type with tabular digits. Color is limited to the session control and progress; avoid ornamental backgrounds or additional cards.
The model remains the authority for power status: manual and automatic ownership remain independent. Heat Protection, low-battery protection, and power-adapter-only operation can pause both without extending a manual deadline. The menu explains the pause and allows an existing manual session to end. Heat Protection takes precedence when several pause conditions apply. The optional menu bar countdown is hidden during pauses and for indefinite or automatic sessions.

## Artwork

Preserve `Ceylon.icon` and `menubar.png`. The menu bar template image is 24 × 16.2 points. The active cup is filled at full opacity with a transparent teabag label; the idle outline is shown at half opacity. Keep the supplied artwork in the menu bar. The panel uses functional SF Symbols in its session control.

## Verification

Native source and window captures define the UI. `Tools/RenderSettings.swift` uses isolated preferences, renders all destinations in light and dark appearances with default, populated, cooling, low-battery, and adapter-required fixtures, and exercises the real toolbar's navigation and pane sizing. `Tools/RenderMenu.swift` covers idle, indefinite, timed, automatic, cooling, low-battery, adapter-required, and error states. `Tools/VerifyAdvancedSettings.swift` checks real assertion release and recovery, timer preservation, independent session ownership, simulated sleep, saved preferences, and native menu bar countdown visibility. Live checks should exercise Settings opening, native focus, switch bindings, rule selection/removal, and keyboard shortcuts. Browser sidecars are historical semantic previews, not native visual specifications.
