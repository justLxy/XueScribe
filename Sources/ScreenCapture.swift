import AppKit
import ScreenCaptureKit

/// A fixed screen area chosen once, in global CoreGraphics coordinates
/// (points, origin at the top-left of the main display).
struct CaptureRegion: Codable, Equatable {
    var x: Double, y: Double, width: Double, height: Double
    var displayID: UInt32
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    init(rect: CGRect, displayID: UInt32) {
        x = rect.minX; y = rect.minY; width = rect.width; height = rect.height
        self.displayID = displayID
    }
}

struct CaptureError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Silent, in-memory screenshots through ScreenCaptureKit. Nothing is activated,
/// nothing touches the pasteboard, and no file is written.
enum ScreenGrabber {
    /// Browsers whose tab strip and address bar are cropped from front-window captures.
    static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox", "com.kagi.kagimacOS",
        "org.chromium.Chromium", "com.quark.desktop", "app.zen-browser.zen",
    ]

    static func ensurePermission() throws {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            throw CaptureError(message: "没有屏幕录制权限。若设置里已打开仍无效：在「屏幕与系统录音」列表选中雪笺点「−」删除，重开雪笺按 ⌥1 重新授权，再重启雪笺")
        }
    }

    /// The frontmost app's topmost normal window (never one of ours).
    static func frontWindow() -> (id: CGWindowID, bundleID: String?)? {
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        // The list is ordered front to back.
        let candidates = info.filter { window in
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
            return rect.width >= 120 && rect.height >= 80
        }
        let frontPID = front?.processIdentifier
        let pick = candidates.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == frontPID } ?? candidates.first
        guard let pick, let id = pick[kCGWindowNumber as String] as? CGWindowID else { return nil }
        let pid = pick[kCGWindowOwnerPID as String] as? pid_t
        let bundle = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        return (id, bundle)
    }

    /// Captures one window by itself (even if partly covered), minus a browser's top bar.
    static func captureFrontWindow(browserTopInset: CGFloat?) async throws -> CGImage {
        try ensurePermission()
        guard let target = frontWindow() else { throw CaptureError(message: "没有找到可截取的前台窗口") }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == target.id }) else {
            throw CaptureError(message: "前台窗口暂时无法截取，请稍后重试")
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = max(1, Int(filter.contentRect.width * scale))
        config.height = max(1, Int(filter.contentRect.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let inset = browserTopInset, inset > 0, let bundle = target.bundleID, browsers.contains(bundle) else { return image }
        let cut = Int(inset * scale)
        guard cut < image.height - 40 else { return image }
        return image.cropping(to: CGRect(x: 0, y: cut, width: image.width, height: image.height - cut)) ?? image
    }

    /// Captures a preset screen area. Our own windows are left out, so the answer
    /// window can sit on top of the area without appearing in the shot.
    static func capture(region: CaptureRegion) async throws -> CGImage {
        try ensurePermission()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = content.displays.first { $0.displayID == region.displayID }
            ?? content.displays.first { CGDisplayBounds($0.displayID).intersects(region.rect) }
        guard let display else { throw CaptureError(message: "预设区域所在的显示器已断开，请重新框选") }
        let bounds = CGDisplayBounds(display.displayID)
        let local = region.rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            .intersection(CGRect(origin: .zero, size: bounds.size))
        guard local.width >= 8, local.height >= 8 else { throw CaptureError(message: "预设区域不在屏幕内，请重新框选") }
        let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = local
        config.width = max(1, Int(local.width * scale))
        config.height = max(1, Int(local.height * scale))
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

/// Settings and the hotkey actions: ⌥1 capture and send (with anything queued),
/// ⌥2 capture into the queue, ⌥3 clear the answer and the queue.
@MainActor
final class QuickCapture: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case frontWindow, preset
        var id: String { rawValue }
        var title: String { self == .frontWindow ? "前台窗口" : "预设区域" }
    }

    @Published var enabled = UserDefaults.standard.object(forKey: "quickCaptureEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "quickCaptureEnabled"); onHotKeysChange?() }
    }
    @Published var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "quickCaptureMode") ?? "") ?? .frontWindow {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "quickCaptureMode") }
    }
    @Published var cropsBrowserBar = UserDefaults.standard.object(forKey: "quickCaptureCropsBrowserBar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(cropsBrowserBar, forKey: "quickCaptureCropsBrowserBar") }
    }
    /// Tabs + address bar of a typical Chromium or Safari window, in points.
    @Published var browserTopInset = UserDefaults.standard.object(forKey: "quickCaptureBrowserInset") as? Double ?? 84 {
        didSet { UserDefaults.standard.set(browserTopInset, forKey: "quickCaptureBrowserInset") }
    }
    @Published private(set) var region: CaptureRegion? = {
        guard let data = UserDefaults.standard.data(forKey: "quickCaptureRegion") else { return nil }
        return try? JSONDecoder().decode(CaptureRegion.self, from: data)
    }() {
        didSet { UserDefaults.standard.set(region.flatMap { try? JSONEncoder().encode($0) }, forKey: "quickCaptureRegion") }
    }
    /// Shown in Settings (e.g. a hotkey another app already owns).
    @Published var hotKeyMessage = ""
    var onHotKeysChange: (() -> Void)?
    /// Screenshots are downscaled less than pasted images so small question text stays legible.
    static let maxPixel: CGFloat = 2000

    private var chain: Task<Void, Never>?
    private let picker = RegionPicker()
    private var generation = UUID()

    func invalidate() { generation = UUID(); chain?.cancel(); chain = nil }

    /// Runs hotkey actions strictly in order, so ⌥2 ⌥2 ⌥1 always sends three shots in sequence.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = chain, id = generation
        chain = Task { @MainActor in
            await previous?.value
            guard generation == id, !Task.isCancelled else { return }
            await work()
        }
    }

    func sendNow(to assistant: AnswerAssistant) { capture(to: assistant, send: true) }
    func append(to assistant: AnswerAssistant) { capture(to: assistant, send: false) }

    private func capture(to assistant: AnswerAssistant, send: Bool) {
        let id = generation
        enqueue { [self] in
            guard assistant.checkAttachmentRoom() else { return }
            do {
                let image = try await shot()
                guard generation == id, assistant.attach([image]) else { return }
                if send { assistant.ask() }
            } catch {
                if generation == id { assistant.report(error.localizedDescription) }
            }
        }
    }

    func clear(_ assistant: AnswerAssistant) {
        enqueue {
            assistant.dismiss()
            assistant.clearComposer()
        }
    }

    private func shot() async throws -> ImageAttachment {
        let image: CGImage
        switch mode {
        case .frontWindow:
            image = try await ScreenGrabber.captureFrontWindow(browserTopInset: cropsBrowserBar ? browserTopInset : nil)
        case .preset:
            guard let region else { throw CaptureError(message: "还没有框选预设区域：在设置或菜单栏中选择「框选截图区域…」") }
            image = try await ScreenGrabber.capture(region: region)
        }
        guard let attachment = ImageImport.attachment(from: image, maxPixel: Self.maxPixel) else {
            throw CaptureError(message: "截图编码失败，请重试")
        }
        return attachment
    }

    /// One-time setup: drag a rectangle on screen; later captures reuse it silently.
    func pickRegion() {
        picker.begin { [weak self] picked in
            guard let self, let picked else { return }
            region = picked
            mode = .preset
        }
    }

    func forgetRegion() {
        region = nil
        if mode == .preset { mode = .frontWindow }
    }

    var regionSummary: String {
        guard let region else { return "未框选" }
        return "\(Int(region.width)) × \(Int(region.height)) 点 · 位于 (\(Int(region.x)), \(Int(region.y)))"
    }
}

/// Full-screen overlay for choosing the preset region. This is the only capture step
/// that takes focus, because it needs the pointer and the Esc key.
@MainActor
final class RegionPicker {
    private var windows: [NSWindow] = []
    private var previousApp: NSRunningApplication?
    private var completion: ((CaptureRegion?) -> Void)?

    private final class OverlayWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    func begin(completion: @escaping (CaptureRegion?) -> Void) {
        guard windows.isEmpty else { return }
        self.completion = completion
        previousApp = NSWorkspace.shared.frontmostApplication
        for screen in NSScreen.screens {
            let window = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.sharingType = .none
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onFinish = { [weak self, weak window] rect in
                guard let self, let window else { return }
                self.finish(rect.map { window.convertToScreen($0) }, screen: window.screen ?? screen)
            }
            window.contentView = view
            windows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        let home = windows.first { $0.frame.contains(mouse) } ?? windows.first
        for window in windows where window !== home { window.orderFrontRegardless() }
        home?.makeKeyAndOrderFront(nil)
        home?.makeFirstResponder(home?.contentView)
    }

    private func finish(_ cocoaRect: NSRect?, screen: NSScreen) {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        var region: CaptureRegion?
        if let cocoaRect, cocoaRect.width >= 12, cocoaRect.height >= 12,
           let primary = NSScreen.screens.first,
           let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            // Cocoa's global space is bottom-left based; CoreGraphics' is top-left of the main display.
            let flipped = CGRect(x: cocoaRect.minX, y: primary.frame.maxY - cocoaRect.maxY,
                                 width: cocoaRect.width, height: cocoaRect.height)
            region = CaptureRegion(rect: flipped.integral, displayID: number.uint32Value)
        }
        previousApp?.activate()
        completion?(region)
        completion = nil
    }

    private final class SelectionView: NSView {
        var onFinish: (NSRect?) -> Void = { _ in }
        private var start: NSPoint?
        private var current: NSPoint?
        private var selection: NSRect? {
            guard let start, let current else { return nil }
            return NSRect(x: min(start.x, current.x), y: min(start.y, current.y),
                          width: abs(start.x - current.x), height: abs(start.y - current.y))
        }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseDown(with event: NSEvent) {
            start = convert(event.locationInWindow, from: nil); current = start; needsDisplay = true
        }
        override func mouseDragged(with event: NSEvent) {
            current = convert(event.locationInWindow, from: nil); needsDisplay = true
        }
        override func mouseUp(with event: NSEvent) {
            current = convert(event.locationInWindow, from: nil)
            onFinish(selection)
        }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { onFinish(nil) } else { super.keyDown(with: event) }
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.withAlphaComponent(0.32).setFill()
            bounds.fill()
            if let selection {
                NSColor.clear.setFill()
                selection.fill(using: .copy)
                NSColor.white.withAlphaComponent(0.9).setStroke()
                let border = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
                border.lineWidth = 1
                border.stroke()
                let size = "\(Int(selection.width)) × \(Int(selection.height))" as NSString
                size.draw(at: NSPoint(x: selection.minX + 4, y: selection.maxY + 4),
                          withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                                           .foregroundColor: NSColor.white])
            }
            let hint = "拖动框选题目区域 · 松开即保存 · Esc 取消" as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium),
                                                             .foregroundColor: NSColor.white]
            let width = hint.size(withAttributes: attributes).width
            hint.draw(at: NSPoint(x: bounds.midX - width / 2, y: bounds.maxY - 80), withAttributes: attributes)
        }
    }
}
