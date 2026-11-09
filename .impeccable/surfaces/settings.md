# Settings and menu redesign

Mode: Operate. Native macOS, SwiftUI Settings scene.

User authority: keep native macOS feel; no useless descriptions, subtext, or glyphs. Settings tabs must use the icon-over-label preferences toolbar in the supplied Apple SwiftUI Settings reference. General and Agent remain the two destinations; their toolbar icons identify destinations. No invented visual identity or additional iconography.

THESIS: A small preferences window with direct controls, not paragraphs.
OWN-WORLD: Standard macOS preferences: system font, semantic colors, native preferences toolbar, checkboxes, pop-up menus, bordered lists and text buttons. Automatic light/dark appearance.
STORY: General controls startup and session behavior. Agent configures automatic matching, app/command rules, and release delay. All existing capabilities remain.
FIRST VIEWPORT: General fits without scrolling in a 540-point-wide window. Agent shows the agent choices, app/command editors, and delay together; long lists scroll within their own bounds. Conditional errors and helper approval remain reachable through pane scrolling.
FORM: User-pinned Apple Settings topology, implemented as SwiftUI panes with a native AppKit preferences toolbar. No concept roll or image-generated comp: the supplied native reference settles this direction. Native tab switching and native control feedback are the only motion; respect system settings.

The keep-awake menu retains manual control and duration, adds a direct automatic-mode checkbox, and keeps display off, Settings, errors, and Quit. The supplied cup artwork and active/idle variants are unchanged by this redesign.

Essential explanations belong to help tooltips. Show approval actions and errors only when applicable. Use a real list selection for Remove. Preserve keyboard navigation, command validation, app selection, four independent agent rules, and all persisted preferences.

Verification: light/dark snapshots of both panes, empty/populated rules, real native toolbar, release build and existing core tests. Synthetic fixture data lives only in the standalone renderer, with isolated defaults and automation monitoring disabled.
