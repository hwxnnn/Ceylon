import SwiftUI

enum SettingsTab: String, CaseIterable {
    case general, smart, advanced

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .smart: String(localized: "Auto Awake")
        case .advanced: String(localized: "Advanced")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .smart: "sparkles"
        case .advanced: "slider.horizontal.3"
        }
    }

    var contentHeight: CGFloat {
        switch self {
        case .general: 276
        case .smart: 676
        case .advanced: 406
        }
    }
}

/// A real preferences toolbar keeps icon-and-label tabs on every supported macOS version.
struct SettingsTabs: NSViewRepresentable {
    @Binding var selection: SettingsTab

    func makeNSView(context: Context) -> WindowAccessor {
        let view = WindowAccessor()
        view.onAttach = { [weak coordinator = context.coordinator] window in
            coordinator?.install(in: window)
        }
        return view
    }

    func updateNSView(_ view: WindowAccessor, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.updateSelection()
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    final class WindowAccessor: NSView {
        var onAttach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onAttach?(window) }
        }
    }

    final class Coordinator: NSObject, NSToolbarDelegate {
        var selection: Binding<SettingsTab>
        private weak var window: NSWindow?
        private var toolbar: NSToolbar?

        init(selection: Binding<SettingsTab>) { self.selection = selection }

        func install(in window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window
            let toolbar = NSToolbar(identifier: "CeylonSettings")
            toolbar.delegate = self
            toolbar.displayMode = .iconAndLabel
            toolbar.sizeMode = .regular
            toolbar.allowsUserCustomization = false
            window.toolbarStyle = .preference
            window.toolbar = toolbar
            self.toolbar = toolbar
            updateSelection()
        }

        func updateSelection() {
            toolbar?.selectedItemIdentifier = NSToolbarItem.Identifier(selection.wrappedValue.rawValue)
            window?.title = selection.wrappedValue.title
        }

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [.flexibleSpace] + SettingsTab.allCases.map { NSToolbarItem.Identifier($0.rawValue) } + [.flexibleSpace]
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            toolbarDefaultItemIdentifiers(toolbar)
        }

        func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            SettingsTab.allCases.map { NSToolbarItem.Identifier($0.rawValue) }
        }

        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            guard let tab = SettingsTab(rawValue: identifier.rawValue) else { return nil }
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            item.target = self
            item.action = #selector(selectTab(_:))
            return item
        }

        @objc private func selectTab(_ sender: NSToolbarItem) {
            guard let tab = SettingsTab(rawValue: sender.itemIdentifier.rawValue) else { return }
            selection.wrappedValue = tab
            updateSelection()
        }
    }
}
