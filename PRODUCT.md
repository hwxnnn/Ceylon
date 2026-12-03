# Product

<!-- impeccable:product-schema 1 -->

## Platform

Native macOS.

## Stack

SwiftUI app, AppKit integration, IOKit power assertions, ServiceManagement helper. The user explicitly requested SwiftUI Settings.

## Product Purpose

Keep a Mac awake from a simple menu bar control. Offer closed-lid operation with the display awake at zero built-in brightness to avoid locking on display sleep, plus access to macOS settings for ordinary display sleep.

## Capabilities and Constraints

Native macOS preferences with icon-and-label toolbar tabs, compact checkbox forms, selectable rule lists, and system appearance. A compact native menu bar panel shows the status or countdown beside a standard Start or End button, with Auto as the first option in the segmented duration picker. Settings and Quit are in the header’s More menu. Panel text uses subtle fades. No unnecessary descriptions, subtext, or glyphs. General contains login, display, closed-lid behavior, helper approval, and Lock Screen access. Advanced contains Heat Protection, configurable low-battery protection, power-adapter-only operation, ending manual sessions on system sleep, an optional timed-session countdown beside the menu bar cup, and removal of Ceylon’s system components. New behavior is opt-in; enabling closed-lid mode also turns on Heat Protection. Power protections pause both manual and automatic keep-awake without changing timer deadlines. The menu bar remembers the last duration choice, including Auto. Smart configures automatic keep-awake in separate Apps, Agents, and Commands groups, followed by the release delay. Essential explanations use tooltips; approval actions and errors appear only when relevant.

Automatic requests match any enabled selected app, any supported Codex, Claude Code, Cursor, or OpenCode source on desktop or CLI, or Pi on CLI, or an exact command name/path such as `wget`. Apps, Agents, and Commands each have a persisted group toggle. When Agents is enabled, all supported agents are monitored; there is no per-agent selection. Disabling a group preserves its saved rules. Disabling every group ends automatic keep-awake, including grace periods. Coding-agent rules require active local turn evidence; idle sessions do not count. Custom app and command rules still match presence. Auto allows sleep immediately or after the selected delay once all matches clear, and holds the Mac awake again when a rule matches. End or selecting another duration stops Auto. Matches name the agent product only (for example “Codex”), never the desktop or CLI variant. Detection uses local process ownership and session lifecycle records for Codex/Claude Code, plus managed local Cursor hooks and OpenCode/Pi lifecycle adapters. Adapters are installed only after the user confirms Install Adapters…, only for agents whose configuration folder exists, and can be removed from Smart settings. Adapters preserve existing configuration and validate fresh signals against the owning process start time. Message text is not retained. Closed-lid operation requires privileged power management. Password policy remains controlled by macOS.

## Brand Commitments

Ceylon name, supplied Ceylon.icon and menubar.png artwork.
