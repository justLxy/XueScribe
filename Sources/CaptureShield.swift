import AppKit
import ObjectiveC

/// App-wide "hide from screen sharing". Setting sharingType on our own panels is not
/// enough: menus (SwiftUI `Menu`/`Picker` pop-ups and their submenus), tooltips and
/// alerts are separate windows AppKit creates on demand. Every in-process window is
/// marked as excluded right before it is ordered on screen, so not even its first frame
/// reaches a recording. Out-of-process UI (the file open panel) cannot be covered.
@MainActor
enum CaptureShield {
    static var enabled = true {
        didSet { if enabled != oldValue { sweep() } }
    }

    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        hook(#selector(NSWindow.orderFront(_:)))
        hook(#selector(NSWindow.makeKeyAndOrderFront(_:)))
        hookNoArgument(#selector(NSWindow.orderFrontRegardless))
        hookOrderWindow()
        // Menu windows (NSPopupMenuWindow) are shown through a private path, but AppKit
        // always gives them a content view and a level right before they appear.
        hook(#selector(setter: NSWindow.contentView))
        hookLevel()
        // Belt and braces: a menu window that AppKit reorders through a private path
        // is still caught as soon as tracking starts (the main queue runs while menus track).
        for name in [NSMenu.didBeginTrackingNotification, NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    if let window = note.object as? NSWindow { mark(window) } else { sweepSoon() }
                }
            }
        }
        sweep()
    }

    /// Re-applies the current setting to every window the app has.
    static func sweep() {
        for window in NSApp.windows { mark(window) }
    }

    static func mark(_ window: NSWindow) {
        let wanted: NSWindow.SharingType = enabled ? .none : .readOnly
        if window.sharingType != wanted { window.sharingType = wanted }
    }

    private static func sweepSoon() {
        sweep()
        for delay in [0.0, 0.02, 0.08, 0.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { sweep() } }
        }
    }

    // MARK: Swizzling (the replacement marks the window, then calls the original)

    private static func hook(_ selector: Selector) {
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        typealias Original = @convention(c) (NSWindow, Selector, AnyObject?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (NSWindow, AnyObject?) -> Void = { window, sender in
            MainActor.assumeIsolated { mark(window) }
            original(window, selector, sender)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func hookNoArgument(_ selector: Selector) {
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        typealias Original = @convention(c) (NSWindow, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (NSWindow) -> Void = { window in
            MainActor.assumeIsolated { mark(window) }
            original(window, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func hookLevel() {
        let selector = #selector(setter: NSWindow.level)
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        typealias Original = @convention(c) (NSWindow, Selector, Int) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (NSWindow, Int) -> Void = { window, level in
            original(window, selector, level)
            MainActor.assumeIsolated { mark(window) }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func hookOrderWindow() {
        let selector = #selector(NSWindow.order(_:relativeTo:))
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        typealias Original = @convention(c) (NSWindow, Selector, Int, Int) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (NSWindow, Int, Int) -> Void = { window, place, other in
            if place != NSWindow.OrderingMode.out.rawValue { MainActor.assumeIsolated { mark(window) } }
            original(window, selector, place, other)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}
