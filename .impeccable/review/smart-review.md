# Smart settings review

Native SwiftUI refinement; preserved Ceylon’s macOS typography, colors, toolbar, and controls. Browser inspection does not apply to this native window; Tools/RenderSettings.swift renders the actual AppKit/SwiftUI view.

Question: which conditions keep this Mac awake automatically?

Apps, Agents, and Commands each have a native GroupBox and their own persisted keep-awake checkbox. Agents uses “Keep awake when an agent is running” and monitors all supported Codex and Claude Code desktop/CLI sources when enabled. App/command lists preserve their values while their group is off, with editors disabled. The master automatic toggle and release-delay picker remain. The General pane is 540×232 points and Smart is 540×620 points, with 28-point pane insets. Duration is available only in the menu bar and its last selection is restored across app instances.

Visual checks: light and dark, empty and populated rules, and disabled groups. All three conditions, category checkboxes, and Allow sleep fit without clipping in the default Smart window. General contains only login, display, closed-lid, and Lock Screen controls. Native feedback and system semantic colors are retained. Xcode, Safari, and wget remain isolated preview fixtures only.

Verification: native toolbar actions, tab titles, selection, and pane sizes passed. All 43 core tests passed. Live integration verified each category toggle, release of IOKit assertions, cancellation of automatic grace when all groups are off, manual-session independence, and restoration of the latest menu duration. Legacy settings retain their rules and default all three new group switches to enabled.


## Additional agent support

Expanded the existing Agents source row to Codex, Claude Code, Cursor, OpenCode, and Pi. The source row remains on one line in the native populated light/dark previews, and category controls and Allow sleep still fit without clipping. Pi is CLI-only; the other sources support desktop/CLI ownership.

Verification: 53 core tests passed, including fresh signal ownership, process-start identity/PID reuse, lease expiry, live owner exit, independent Cursor generations, hook merging/backups, custom roots, and preservation of unowned files. Isolated OpenCode V1/V2 and Pi adapter lifecycle tests passed. The installed Pi runtime loaded the extension and answered idle get_state without a prompt. Installed OpenCode 2.2.5 lists com.ceylon.activity after its configuration reload. The signed Cursor hook entry point handled a multi-chunk payload; Cursor is not installed here, so an actual Cursor turn was not exercised. Existing Codex app-to-monitor-to-IOKit checks and duration restoration still passed.
