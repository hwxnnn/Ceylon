# Smart settings review

A native SwiftUI refinement that kept Ceylon's macOS type, colors, toolbar, and controls. Browser inspection doesn't apply to a native window, so `Tools/RenderSettings.swift` renders the real view.

Question: which conditions keep this Mac awake automatically?

## What changed

- Apps, Agents, and Commands each have a native GroupBox and a saved checkbox. Turning a group off disables its editor but keeps its rules.
- “Keep awake when an agent is running” covers all supported Codex and Claude Code desktop and CLI sources.
- The main automatic toggle and release-delay picker stayed.
- General is 540×232 points and Smart is 540×620, with 28-point insets.
- Duration is set only in the menu bar, and the last choice is remembered.

## Checks

- **Visual:** nothing was clipped in light or dark, with empty, populated, or disabled groups. General holds only login, display, closed-lid, and Lock Screen controls. Xcode, Safari, and wget are preview data only.
- **Toolbar:** actions, titles, selection, and sizes passed.
- **Tests:** all 43 core tests passed.
- **Live:** group toggles, releasing power assertions, canceling the delay when all groups are off, independent manual sessions, and restoring the last duration all worked.
- **Upgrades:** older settings keep their rules, with all three groups turned on.

## Additional agent support

The Agents row now covers Codex, Claude Code, Cursor, OpenCode, and Pi. It still fits on one line in light and dark. Pi is CLI-only; the others support desktop and CLI.

- **Tests:** 53 core tests passed, covering signal ownership and expiry, reused process IDs, process exit, separate Cursor generations, hook merging and backups, custom folders, and leaving other files alone. Isolated OpenCode V1/V2 and Pi adapter tests also passed.
- **Pi:** the installed version loaded the extension and answered an idle `get_state` without a prompt.
- **OpenCode:** version 2.2.5 listed `com.ceylon.activity` after reloading its configuration.
- **Cursor:** the signed hook handled a payload sent in several chunks. Cursor wasn't installed, so a real turn wasn't tested.
- **Existing behavior:** Codex detection through to power assertions, and duration restoration, still passed.
