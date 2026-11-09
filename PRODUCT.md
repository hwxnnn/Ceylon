# Product

<!-- impeccable:product-schema 1 -->

## Platform

Native macOS.

## Stack

SwiftUI app, AppKit integration, IOKit power assertions, ServiceManagement helper. The user explicitly requested SwiftUI Settings.

## Product Purpose

Keep a Mac awake from a simple menu bar control. Offer closed-lid operation with the display awake at zero built-in brightness to avoid locking on display sleep, plus access to macOS settings for ordinary display sleep.

## Capabilities and Constraints

Native macOS preferences with icon-and-label toolbar tabs, compact checkbox forms, selectable rule lists, and system appearance. A compact native menu bar panel centers session status or a countdown, quick duration choices, and a circular SF Symbol Start/End control with rolling countdown digits. Automatic mode has a separate lower strip; Settings and Quit are in the header’s More menu. Automatic Awake hides idle waiting text; panel text uses subtle fades. No unnecessary descriptions, subtext, or glyphs. General contains login, display, closed-lid behavior, helper approval, and Lock Screen access. Advanced contains Heat Protection, configurable low-battery protection, power-adapter-only operation, ending manual sessions on system sleep, an optional timed-session countdown beside the menu bar cup, and removal of Ceylon’s system components. New behavior is opt-in; enabling closed-lid mode also turns on Heat Protection. Power protections pause both manual and automatic keep-awake without changing timer deadlines. Manual duration is set in the menu bar and remembers the last selection. Smart configures automatic keep-awake in separate Apps, Agents, and Commands groups, followed by the release delay. Essential explanations use tooltips; approval actions and errors appear only when relevant.

Automatic requests match any enabled selected app, any supported Codex, Claude Code, Cursor, or OpenCode source on desktop or CLI, or Pi on CLI, or an exact command name/path such as `wget`. Apps, Agents, and Commands each have a persisted group toggle. When Agents is enabled, all supported agents are monitored; there is no per-agent selection. Disabling a group preserves its saved rules. Disabling every group ends automatic keep-awake, including grace periods. Coding-agent rules require active local turn evidence; idle sessions do not count. Custom app and command rules still match presence. Automatic requests are independent of manual timers and can stop immediately or after a selected delay. Matches name the agent product only (for example “Codex”), never the desktop or CLI variant. Detection uses local process ownership and session lifecycle records for Codex/Claude Code, plus managed local Cursor hooks and OpenCode/Pi lifecycle adapters. Adapters are installed only after the user confirms Install Adapters…, only for agents whose configuration folder exists, and can be removed from Smart settings. Adapters preserve existing configuration and validate fresh signals against the owning process start time. Message text is not retained. Closed-lid operation requires privileged power management. Password policy remains controlled by macOS.

## Brand Commitments

Ceylon name, supplied Ceylon.icon and menubar.png artwork.
