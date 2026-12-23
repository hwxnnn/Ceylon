# Settings and menu redesign

Mode: Operate. Native macOS, SwiftUI Settings scene.

User authority: keep the native macOS feel, with no useless descriptions, subtext, or glyphs. Settings tabs must use the icon-over-label toolbar from the supplied Apple reference. General and Agent stay as the two tabs, and their icons only identify them. Don't invent a visual identity or add other icons.

THESIS: A small preferences window with direct controls, not paragraphs.
OWN-WORLD: Standard macOS preferences: system font and colors, native toolbar, checkboxes, pop-up menus, bordered lists, and text buttons. Light and dark follow the system.
STORY: General covers startup and sessions. Agent covers automatic matching, app and command rules, and the release delay. Nothing existing is removed.
FIRST VIEWPORT: General fits in a 540-point-wide window without scrolling. Agent shows agent choices, app and command editors, and the delay together. Long lists scroll on their own; errors and helper approval can be reached by scrolling the pane.
FORM: Apple's Settings layout, as the user specified, built with SwiftUI panes and an AppKit toolbar. The reference settles the direction, so no concepts or generated mockups are needed. The only motion is native tab switching and control feedback, following system settings.

The menu keeps manual control, duration, display off, Settings, errors, and Quit, and adds an automatic-mode checkbox. The cup artwork and its active and idle versions don't change.

Put essential explanations in tooltips. Show approvals and errors only when they apply. Remove acts on a real list selection. Preserve keyboard navigation, command validation, app selection, the four independent agent rules, and all saved preferences.

Verification: light and dark snapshots of both panes, empty and populated rules, the real toolbar, a release build, and the existing core tests. Sample data stays in the standalone renderer, with isolated defaults and monitoring off.
