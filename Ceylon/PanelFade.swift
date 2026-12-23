import AppKit
import ObjectiveC
import SwiftUI

/// Fades the menu bar panel in when it opens and out when it closes.
///
/// `MenuBarExtra` owns its window and shows or hides it without an animation hook, so the
/// window's own ordering is intercepted. Only windows registered here are affected.
struct PanelFade: NSViewRepresentable {
    /// The window is kept after it closes, so the panel's clock and scrolling need to know when to stop.
    @Binding var isPanelOpen: Bool

    func makeNSView(context: Context) -> NSView {
        let anchor = Anchor()
        anchor.onChange = { [$isPanelOpen] open in
            if $isPanelOpen.wrappedValue != open { $isPanelOpen.wrappedValue = open }
        }
        return anchor
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Anchor: NSView {
        var onChange: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { observation = nil; return }
            PanelFader.install(on: window)
            observation = window.observe(\.isVisible, options: [.initial, .new]) { [weak self] window, _ in
                // Ordering can happen during a view update, when state must not change.
                DispatchQueue.main.async { self?.onChange?(window.isVisible) }
            }
        }
    }
}

@MainActor
enum PanelFader {
    static let fadeIn: TimeInterval = 0.18
    static let fadeOut: TimeInterval = 0.14

    private static var windows = Set<ObjectIdentifier>()
    private static var closing = Set<ObjectIdentifier>()
    private static var hookedClasses = Set<ObjectIdentifier>()

    static func install(on window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard !windows.contains(id) else { return }
        windows.insert(id)
        // The fade replaces the system's window animation rather than stacking on it.
        window.animationBehavior = .none
        hook(baseClass(of: window))
    }

    private static var animates: Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Called in place of `-orderWindow:relativeTo:`; `forward` performs the original ordering.
    fileprivate static func order(_ window: NSWindow, _ mode: NSWindow.OrderingMode, forward: () -> Void) {
        let id = ObjectIdentifier(window)
        guard windows.contains(id), animates else { return forward() }

        if mode == .out {
            guard window.isVisible, !closing.contains(id) else {
                if !window.isVisible { forward() }
                return
            }
            closing.insert(id)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = fadeOut
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
                window.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated {
                    // Reopening during the fade cancels the close.
                    guard closing.remove(id) != nil else { return }
                    forwardOrder(window, .out)
                    window.alphaValue = 1
                }
            }
            return
        }

        let reopening = closing.remove(id) != nil
        if !window.isVisible { window.alphaValue = 0 }
        forward()
        guard reopening || window.alphaValue < 1 else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeIn
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
            window.animator().alphaValue = 1
        }
    }

    // MARK: Ordering hook

    private typealias OrderFunction = @convention(c) (NSWindow, Selector, Int, Int) -> Void
    private typealias FrontFunction = @convention(c) (NSWindow, Selector) -> Void
    private static let orderSelector = NSSelectorFromString("orderWindow:relativeTo:")
    private static let frontSelector = #selector(NSWindow.orderFrontRegardless)
    private static var originals: [ObjectIdentifier: IMP] = [:]

    private static func forwardOrder(_ window: NSWindow, _ mode: NSWindow.OrderingMode) {
        guard let imp = originals[ObjectIdentifier(baseClass(of: window))] else { return }
        unsafeBitCast(imp, to: OrderFunction.self)(window, orderSelector, mode.rawValue, 0)
    }

    /// Key-value observing can swap in a generated subclass; hook the window's real class.
    private static func baseClass(of window: NSWindow) -> AnyClass {
        var cls: AnyClass = object_getClass(window)!
        while NSStringFromClass(cls).hasPrefix("NSKVONotifying_"), let superclass = class_getSuperclass(cls) {
            cls = superclass
        }
        return cls
    }

    private static func hook(_ cls: AnyClass) {
        let key = ObjectIdentifier(cls)
        guard !hookedClasses.contains(key),
              let orderMethod = class_getInstanceMethod(cls, orderSelector),
              let frontMethod = class_getInstanceMethod(cls, frontSelector) else { return }
        hookedClasses.insert(key)

        let originalOrder = method_getImplementation(orderMethod)
        originals[key] = originalOrder
        let order: @convention(block) (NSWindow, Int, Int) -> Void = { window, rawMode, relative in
            let forward = { unsafeBitCast(originalOrder, to: OrderFunction.self)(window, orderSelector, rawMode, relative) }
            guard let mode = NSWindow.OrderingMode(rawValue: rawMode) else { return forward() }
            MainActor.assumeIsolated { PanelFader.order(window, mode, forward: forward) }
        }
        // class_addMethod overrides an inherited implementation only for this class.
        let orderIMP = imp_implementationWithBlock(order)
        if !class_addMethod(cls, orderSelector, orderIMP, method_getTypeEncoding(orderMethod)) {
            method_setImplementation(orderMethod, orderIMP)
        }

        let originalFront = method_getImplementation(frontMethod)
        let front: @convention(block) (NSWindow) -> Void = { window in
            let forward = { unsafeBitCast(originalFront, to: FrontFunction.self)(window, frontSelector) }
            MainActor.assumeIsolated { PanelFader.order(window, .above, forward: forward) }
        }
        let frontIMP = imp_implementationWithBlock(front)
        if !class_addMethod(cls, frontSelector, frontIMP, method_getTypeEncoding(frontMethod)) {
            method_setImplementation(frontMethod, frontIMP)
        }
    }
}
