import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// One spacing and type scale for the whole floating workspace. Colors are
/// semantic system colors, so light and dark mode follow the window appearance.
enum Workspace {
    static let corner: CGFloat = 14
    static let toolbarHeight: CGFloat = 44
    static let headerHeight: CGFloat = 38
    static let gutter: CGFloat = 18
    static let minTranscriptWidth: CGFloat = 260
    static let minAnswerWidth: CGFloat = 340
    /// Below this width the panes stack vertically instead of squeezing side by side.
    static let sideBySideWidth: CGFloat = 640
    static let minTranscriptHeight: CGFloat = 90
    static let minAnswerHeight: CGFloat = 240
    static let minWindowWidth: CGFloat = 360
    static let minHeightWithAnswer: CGFloat = 400
    static let minHeightTranscriptOnly: CGFloat = 220
    /// Quiz mode: AI question-and-answer only, in a small low-key window.
    static let quizMinWidth: CGFloat = 220
    static let quizMinHeight: CGFloat = 110
    static let quizDefaultWidth: CGFloat = 340
    static let quizDefaultHeight: CGFloat = 200
    static let defaultSplit = 0.55
    static let defaultStackSplit = 0.4
    static let separator = Color(nsColor: .separatorColor)
    static let subtleFill = Color.primary.opacity(0.05)
}

/// True when the background is (nearly) transparent and the user wants the chrome
/// to blend in: controls drop accent colors, fills and shadows, and fade until hovered.
private struct StealthChromeKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var stealthChrome: Bool {
        get { self[StealthChromeKey.self] }
        set { self[StealthChromeKey.self] = newValue }
    }
}

/// Follows the pointer for stealth mode. Hover events are not enough: a fully
/// transparent window lets the pointer "fall through" its empty pixels, so the
/// window would never learn the pointer is near an invisible control. Polling the
/// global pointer position works anywhere and costs next to nothing.
@MainActor
final class PointerTracker: ObservableObject {
    /// Pointer in the window's SwiftUI global space (top-left origin); nil when unknown.
    @Published private(set) var location: CGPoint?
    weak var window: NSWindow?
    private var timer: Timer?
    static let idle = PointerTracker()

    var active = false {
        didSet {
            guard active != oldValue else { return }
            timer?.invalidate(); timer = nil
            guard active else { location = nil; return }
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            tick()
        }
    }

    private func tick() {
        guard let window, window.isVisible, let content = window.contentView else {
            if location != nil { location = nil }
            return
        }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        var point = content.convert(inWindow, from: nil)
        if !content.isFlipped { point.y = content.bounds.height - point.y }
        // Far from the window nothing can be fading in, so stop publishing until it comes back.
        let reach = content.bounds.insetBy(dx: -150, dy: -150)
        guard reach.contains(point) else {
            if location != nil { location = nil }
            return
        }
        if let old = location, abs(old.x - point.x) < 0.5, abs(old.y - point.y) < 0.5 { return }
        location = point
    }
}

private struct PointerTrackerKey: EnvironmentKey {
    @MainActor static var defaultValue: PointerTracker { PointerTracker.idle }
}
extension EnvironmentValues {
    var pointerTracker: PointerTracker {
        get { self[PointerTrackerKey.self] }
        set { self[PointerTrackerKey.self] = newValue }
    }
}

/// Hands the hosting window to the pointer tracker.
private struct WindowReader: NSViewRepresentable {
    let tracker: PointerTracker
    final class Probe: NSView {
        var onWindow: (NSWindow?) -> Void = { _ in }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); onWindow(window) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onWindow = { [weak tracker] in tracker?.window = $0 }
        return probe
    }
    func updateNSView(_ probe: Probe, context: Context) {
        if tracker.window == nil { tracker.window = probe.window }
    }
}

/// Plain storage for a measured frame; not published, so measuring never re-renders.
private final class FrameBox: ObservableObject { var frame: CGRect = .null }

/// Stealth mode: a block of controls is invisible at rest and fades in gradually as
/// the pointer approaches (fully visible once over it). Outside stealth it stays opaque.
private struct StealthFade: ViewModifier {
    @Environment(\.stealthChrome) private var stealth
    @Environment(\.pointerTracker) private var tracker
    var resting = 0.0
    func body(content: Content) -> some View {
        ProximityFade(tracker: tracker, stealth: stealth, resting: resting) { content }
    }
}

/// Always hidden until the pointer comes close, whatever the window opacity.
private struct ApproachReveal: ViewModifier {
    @Environment(\.stealthChrome) private var stealth
    @Environment(\.pointerTracker) private var tracker
    var ramp: CGFloat
    var peak: Double
    func body(content: Content) -> some View {
        ProximityFade(tracker: tracker, stealth: true, resting: 0, ramp: ramp, peak: stealth ? 1 : peak) { content }
    }
}

private struct ProximityFade<Content: View>: View {
    @ObservedObject var tracker: PointerTracker
    let stealth: Bool
    let resting: Double
    /// Distance in points over which the controls fade from invisible to fully shown.
    var ramp: CGFloat = 110
    /// Full-strength opacity; below 1 for controls that should only "lightly" appear.
    var peak: Double = 1
    @ViewBuilder let content: Content
    @StateObject private var hover = HoverState()
    @StateObject private var box = FrameBox()

    private var level: Double {
        guard stealth else { return 1 }
        if hover.on { return peak }
        guard let point = tracker.location, !box.frame.isNull else { return resting }
        let dx = max(box.frame.minX - point.x, 0, point.x - box.frame.maxX)
        let dy = max(box.frame.minY - point.y, 0, point.y - box.frame.maxY)
        let t = 1 - min(1, hypot(dx, dy) / ramp)
        let eased = t * t * (3 - 2 * t)  // smoothstep: soft start, firm finish
        return max(resting, eased * peak)
    }

    var body: some View {
        content
            .opacity(level)
            .animation(.linear(duration: 0.12), value: level)
            .onHover { hover.on = $0 }
            .background(GeometryReader { geometry in
                Color.clear
                    .onAppear { box.frame = geometry.frame(in: .global) }
                    .onChange(of: geometry.frame(in: .global)) { _, frame in box.frame = frame }
            })
    }
}

extension View {
    /// Applies the stealth fade to a toolbar, header or composer.
    fileprivate func stealthFade(resting: Double = 0) -> some View { modifier(StealthFade(resting: resting)) }
    /// Hidden at rest; fades in as the pointer approaches (needs the pointer tracker running).
    fileprivate func approachReveal(ramp: CGFloat = 60, peak: Double = 0.85) -> some View {
        modifier(ApproachReveal(ramp: ramp, peak: peak))
    }
}

/// Hover flags live in an object because this toolchain has no SwiftUI macro
/// plugin, so `@State` is unavailable.
final class HoverState: ObservableObject { @Published var on = false }

private struct CursorRegion: NSViewRepresentable {
    let cursor: NSCursor
    final class Region: NSView {
        var cursor = NSCursor.arrow
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.invalidateCursorRects(for: self)
        }
        override func setFrameSize(_ newSize: NSSize) {
            let changed = frame.size != newSize
            super.setFrameSize(newSize)
            if changed { window?.invalidateCursorRects(for: self) }
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    }
    func makeNSView(context: Context) -> Region {
        let region = Region(); region.cursor = cursor; region.setAccessibilityElement(false); return region
    }
    func updateNSView(_ region: Region, context: Context) { region.cursor = cursor }
}

/// Centers content when there is room and scrolls it when there is not, so
/// empty states never overflow onto headers in short windows.
private struct CenteredScroll<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                content.frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollIndicators(.never)
        }
    }
}

extension View {
    /// Use a real AppKit cursor rect. SwiftUI's hover callback can be skipped by
    /// transparent panels and by sibling NSViewRepresentable overlays.
    func captionTextSelection() -> some View {
        textSelection(.enabled).overlay(CursorRegion(cursor: .iBeam))
    }
}

/// Behind-window blur for the borderless panel. A mask image (not a SwiftUI
/// clip) is what rounds behind-window blending.
private struct WindowSurface: NSViewRepresentable {
    let opacity: Double
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.mask(radius: Workspace.corner)
        view.alphaValue = opacity
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.alphaValue = opacity }
    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// MARK: Controls

/// Meeting-mode speaker marking: a thin rule beside each line and a quiet name
/// only where the speaker changes. The other side (where questions come from)
/// gets the accent; the user stays neutral.
struct SpeakerBlock<Content: View>: View {
    let speaker: Speaker?
    let showsName: Bool
    var live = false
    @ViewBuilder let content: Content
    @Environment(\.stealthChrome) private var stealth
    private var rule: Color {
        guard let speaker else { return .clear }
        let remote = stealth ? Color.primary.opacity(live ? 0.18 : 0.32) : Color.accentColor.opacity(live ? 0.35 : 0.7)
        return speaker == .remote ? remote : Color.primary.opacity(live ? 0.1 : 0.2)
    }
    var body: some View {
        if let speaker {
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 1, style: .continuous).fill(rule).frame(width: 2)
                VStack(alignment: .leading, spacing: 5) {
                    if showsName {
                        Text(speaker.label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    }
                    content
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(speaker == .remote ? "对方说" : "我说")
        } else {
            content
        }
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct IconButton: View {
    let icon: String
    let help: String
    var active = false
    var disabled = false
    let action: () -> Void
    @StateObject private var hover = HoverState()
    @Environment(\.stealthChrome) private var stealth
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: active && stealth ? .semibold : .regular))
                .foregroundStyle(active ? (stealth ? Color.primary : Color.accentColor) : Color.secondary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hover.on && !disabled ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .onHover { hover.on = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct PillButton: View {
    let title: String
    let icon: String
    var prominent = false
    var iconTint: Color? = nil
    var showsTitle = true
    var disabled = false
    let action: () -> Void
    @StateObject private var hover = HoverState()
    @Environment(\.stealthChrome) private var stealth
    private var filled: Bool { prominent && !stealth }
    private var fill: Color {
        if filled { return Color.accentColor.opacity(hover.on ? 0.88 : 1) }
        if stealth { return Color.primary.opacity(hover.on ? 0.09 : 0) }
        return Color.primary.opacity(hover.on ? 0.11 : 0.07)
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(stealth ? Color.secondary : (iconTint ?? (filled ? Color.white : Color.primary)))
                if showsTitle { Text(title).font(.system(size: 12, weight: .medium)) }
            }
            .foregroundStyle(filled ? Color.white : (stealth ? Color.secondary : Color.primary))
            .padding(.horizontal, showsTitle ? 10 : 7)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hover.on = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct PaneHeader<Trailing: View>: View {
    let icon: String
    let title: String
    var detail = ""
    var iconTint: Color = .secondary
    @ViewBuilder let trailing: Trailing
    @Environment(\.stealthChrome) private var stealth
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(stealth ? Color.secondary : iconTint)
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .fixedSize().layoutPriority(1)
            if !detail.isEmpty {
                Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, Workspace.gutter)
        .frame(height: Workspace.headerHeight)
    }
}

// MARK: Root

struct WorkspaceView: View {
    @ObservedObject var model: AppModel
    @StateObject private var pointer = PointerTracker()
    var body: some View {
        VStack(spacing: 0) {
            // Quiz mode has no toolbar at all; modes, settings and quitting live in the menu bar.
            if !model.quizMode {
                WorkspaceToolbar(model: model)
                Divider().opacity(model.chromeIsStealthy ? 0 : 1)
            }
            if model.quizMode {
                // Transcript pane is not built at all: nothing to render or update.
                QuizPane(assistant: model.assistant)
            } else {
                SplitPane(showRight: model.assistantVisible) {
                    TranscriptPane(model: model)
                } right: {
                    AnswerPane(assistant: model.assistant, fontSize: model.answerFontSize)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.55 * model.opacity))
        .background(WindowSurface(opacity: model.opacity))
        .overlay(RoundedRectangle(cornerRadius: Workspace.corner, style: .continuous)
            // Fades with the background, so a transparent window has no outline left.
            .strokeBorder(Color.primary.opacity((model.quizMode ? 0.07 : 0.14) * model.opacity), lineWidth: 0.5))
        .overlay(WindowResizeBorder())
        .environment(\.stealthChrome, model.chromeIsStealthy)
        .environment(\.pointerTracker, pointer)
        .background(WindowReader(tracker: pointer))
        .onAppear { pointer.active = model.chromeIsStealthy || model.quizMode }
        .onChange(of: model.chromeIsStealthy) { _, stealthy in pointer.active = stealthy || model.quizMode }
        .onChange(of: model.quizMode) { _, quiz in pointer.active = quiz || model.chromeIsStealthy }
    }
}

/// Side by side when wide (draggable, persisted, double-click restores 55 / 45);
/// stacked with a horizontal divider when narrow, so neither pane is ever cut off.
private struct SplitPane<Left: View, Right: View>: View {
    let showRight: Bool
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right
    @AppStorage("workspaceSplit") private var ratio = Workspace.defaultSplit
    @AppStorage("workspaceStackSplit") private var stackRatio = Workspace.defaultStackSplit
    @GestureState private var drag: CGFloat = 0
    @StateObject private var hover = HoverState()
    @Environment(\.stealthChrome) private var stealth

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            if !showRight {
                left.frame(width: size.width, height: size.height)
            } else if size.width >= Workspace.sideBySideWidth {
                let leftWidth = clampWidth(size.width * ratio + drag, total: size.width)
                HStack(spacing: 0) {
                    left.frame(width: leftWidth)
                    divider(vertical: true, total: size.width)
                    right.frame(maxWidth: .infinity)
                }
            } else {
                let topHeight = clampHeight(size.height * stackRatio + drag, total: size.height)
                VStack(spacing: 0) {
                    left.frame(height: topHeight)
                    divider(vertical: false, total: size.height)
                    right.frame(maxHeight: .infinity)
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: showRight)
    }

    private func clampWidth(_ width: CGFloat, total: CGFloat) -> CGFloat {
        let upper = max(Workspace.minTranscriptWidth, total - Workspace.minAnswerWidth - 1)
        return min(max(width, Workspace.minTranscriptWidth), upper)
    }

    private func clampHeight(_ height: CGFloat, total: CGFloat) -> CGFloat {
        let upper = max(Workspace.minTranscriptHeight, total - Workspace.minAnswerHeight - 1)
        return min(max(height, Workspace.minTranscriptHeight), upper)
    }

    private func divider(vertical: Bool, total: CGFloat) -> some View {
        let active = hover.on || drag != 0
        let line = Rectangle().fill(stealth ? Color.primary.opacity(active ? 0.3 : 0)
                                            : (active ? Color.accentColor.opacity(0.55) : Workspace.separator))
        let handle = Color.clear
            .frame(width: vertical ? 9 : nil, height: vertical ? nil : 9)
            .contentShape(Rectangle())
            .overlay(CursorRegion(cursor: vertical ? .resizeLeftRight : .resizeUpDown))
            .onHover { hover.on = $0 }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($drag) { value, state, _ in state = vertical ? value.translation.width : value.translation.height }
                .onEnded { value in
                    if vertical {
                        ratio = Double(clampWidth(total * ratio + value.translation.width, total: total) / total)
                    } else {
                        stackRatio = Double(clampHeight(total * stackRatio + value.translation.height, total: total) / total)
                    }
                })
            .onTapGesture(count: 2) {
                if vertical { ratio = Workspace.defaultSplit } else { stackRatio = Workspace.defaultStackSplit }
            }
        return line
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .overlay(handle)
            .zIndex(1)
            .help("拖动调整大小 · 双击恢复默认")
    }
}

// MARK: Toolbar

private struct TrafficLightStyle: ButtonStyle {
    let topColor: Color
    let bottomColor: Color
    let borderColor: Color
    let glyphColor: Color
    let symbol: String
    let hovered: Bool
    var stealth = false

    func makeBody(configuration: Configuration) -> some View {
        if stealth {
            ZStack {
                Circle().strokeBorder(Color.primary.opacity(hovered ? 0.55 : 0.3), lineWidth: 1)
                if configuration.isPressed { Circle().fill(Color.primary.opacity(0.2)) }
                if hovered {
                    Image(systemName: symbol).font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 12, height: 12)
            .padding(2)
            .contentShape(Circle())
        } else {
            colored(configuration)
        }
    }

    private func colored(_ configuration: Configuration) -> some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom))
                .overlay(
                    Circle().fill(
                        RadialGradient(colors: [.white.opacity(0.32), .clear],
                                       center: UnitPoint(x: 0.4, y: 0.25),
                                       startRadius: 0, endRadius: 7)
                    )
                )
                .overlay(
                    Circle()
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .clear, .white.opacity(0.22)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1.0)
                        .padding(0.75)
                )
                .overlay(
                    Circle().strokeBorder(borderColor.opacity(0.88), lineWidth: 0.75)
                )
                .overlay {
                    if configuration.isPressed {
                        Circle().fill(Color.black.opacity(0.16))
                    }
                }
                .shadow(color: bottomColor.opacity(0.28), radius: 1.5, y: 0.5)
            if hovered {
                Image(systemName: symbol)
                    .font(.system(size: 7.2, weight: .bold))
                    .foregroundStyle(glyphColor)
            }
        }
        .frame(width: 12, height: 12)
        .padding(2)
        .contentShape(Circle())
    }
}

private struct TrafficLights: View {
    let onClose: () -> Void
    let onMinimize: () -> Void
    let onZoom: () -> Void
    @StateObject private var hover = HoverState()
    @Environment(\.stealthChrome) private var stealth

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onClose) { Color.clear }
                .buttonStyle(TrafficLightStyle(
                    topColor: Color(red: 1.0, green: 0.43, blue: 0.40),
                    bottomColor: Color(red: 1.0, green: 0.29, blue: 0.25),
                    borderColor: Color(red: 0.83, green: 0.15, blue: 0.12),
                    glyphColor: Color(red: 0.36, green: 0.04, blue: 0.02).opacity(0.82),
                    symbol: "xmark",
                    hovered: hover.on,
                    stealth: stealth
                ))
                .help("退出雪笺")
                .accessibilityLabel("退出雪笺")
            Button(action: onMinimize) { Color.clear }
                .buttonStyle(TrafficLightStyle(
                    topColor: Color(red: 1.0, green: 0.82, blue: 0.28),
                    bottomColor: Color(red: 1.0, green: 0.68, blue: 0.10),
                    borderColor: Color(red: 0.78, green: 0.49, blue: 0.0),
                    glyphColor: Color(red: 0.40, green: 0.22, blue: 0.0).opacity(0.82),
                    symbol: "minus",
                    hovered: hover.on,
                    stealth: stealth
                ))
                .help("最小化窗口 · ⌥⌘S 或菜单栏恢复")
                .accessibilityLabel("最小化窗口")
            Button(action: onZoom) { Color.clear }
                .buttonStyle(TrafficLightStyle(
                    topColor: Color(red: 0.28, green: 0.87, blue: 0.35),
                    bottomColor: Color(red: 0.13, green: 0.74, blue: 0.21),
                    borderColor: Color(red: 0.07, green: 0.53, blue: 0.13),
                    glyphColor: Color(red: 0.02, green: 0.28, blue: 0.05).opacity(0.82),
                    symbol: "plus",
                    hovered: hover.on,
                    stealth: stealth
                ))
                .help("放大 / 还原窗口")
                .accessibilityLabel("放大或还原窗口")
        }
        .onHover { hover.on = $0 }
    }
}

private final class InputList: ObservableObject {
    @Published private(set) var devices = Microphone.inputs()
    @Published private(set) var system = Microphone.resolve("")?.localizedName ?? ""
    func refresh() {
        devices = Microphone.inputs()
        system = Microphone.resolve("")?.localizedName ?? ""
    }
}

struct MicrophonePicker: View {
    @ObservedObject var model: AppModel
    @StateObject private var inputs = InputList()

    var body: some View {
        let defaultName = inputs.system
        Picker("麦克风", selection: Binding(get: { model.microphoneUID }, set: model.selectMicrophone)) {
            Text(defaultName.isEmpty ? "跟随系统" : "跟随系统 · \(defaultName)").tag("")
            ForEach(inputs.devices) { input in Text(input.name).tag(input.id) }
            if !model.microphoneUID.isEmpty && !inputs.devices.contains(where: { $0.id == model.microphoneUID }) {
                Text("所选麦克风未连接").tag(model.microphoneUID)
            }
        }
        .disabled(model.busy || model.switchingSource || model.stopping)
        .onAppear(perform: inputs.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in inputs.refresh() }
        .help("只更改雪笺的麦克风。转录中切换会重启采集并保留已有字幕。")
    }
}

private struct WorkspaceToolbar: View {
    @ObservedObject var model: AppModel
    @Environment(\.stealthChrome) private var stealth

    private var statusText: String {
        if model.switchingSource { return "正在切换输入…" }
        if !model.microphoneWarning.isEmpty { return model.microphoneWarning.components(separatedBy: " · ")[0] }
        if model.running && model.status.hasPrefix("正在聆听") { return "正在聆听" }
        if model.running || model.busy { return model.status }
        if model.status.hasPrefix("就绪") || model.status.hasPrefix("已停止") { return "未在转录" }
        return model.status
    }
    private var statusColor: Color {
        if stealth { return Color.primary.opacity(model.running ? 0.55 : 0.2) }
        if !model.microphoneWarning.isEmpty { return .orange }
        if model.running { return .green }
        if model.busy || model.switchingSource { return .orange }
        return Color(nsColor: .tertiaryLabelColor)
    }
    private var sourceTitle: String { model.source == "system" ? "系统音频" : "麦克风" }
    private var transcribing: Bool { model.running || model.busy }

    private func status(showsText: Bool) -> some View {
        HStack(spacing: 7) {
            Circle().fill(statusColor).frame(width: 7, height: 7)
                .shadow(color: model.running && !stealth ? Color.green.opacity(0.5) : .clear, radius: 3)
            if showsText {
                Text(statusText).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
        .help(model.microphoneWarning.isEmpty ? model.status
              : model.microphoneWarning + (model.microphoneWarning.hasSuffix("。") ? "" : "，请检查音频来源中的麦克风"))
        .accessibilityLabel(model.microphoneWarning.isEmpty ? (model.running ? "正在转录" : "未在转录") : model.microphoneWarning)
    }

    private func inputMenu(iconOnly: Bool) -> some View {
        Menu {
            if model.meetingMode {
                Text("会议模式：系统音频（对方）+ 麦克风（我）")
            } else {
                Picker("音频来源", selection: Binding(get: { model.source }, set: { model.selectSource($0) })) {
                    Text("系统音频").tag("system"); Text("麦克风").tag("microphone")
                }
            }
            if model.meetingMode || model.source == "microphone" {
                MicrophonePicker(model: model)
            }
            Picker("识别服务", selection: Binding(get: { model.provider }, set: { model.selectProvider($0) })) {
                ForEach(ASRProviderKind.allCases) { Text($0.title).tag($0) }
            }
        } label: {
            if iconOnly {
                Image(systemName: model.meetingMode ? "person.2" : model.source == "system" ? "speaker.wave.2" : "mic").font(.system(size: 12))
            } else {
                Text("\(model.meetingMode ? "对方 + 我" : sourceTitle) · \(model.provider.shortTitle)").font(.system(size: 12))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .disabled(model.busy || model.switchingSource || model.stopping)
        .help("音频来源与识别服务")
    }

    /// The narrowest bar folds the window buttons into this menu.
    private func moreMenu(includesWindowActions: Bool) -> some View {
        Menu {
            if includesWindowActions {
                if model.meetingMode { Toggle("显示 AI 回答面板", isOn: $model.showAssistantPane) }
                Button("设置…") { model.showSettings?() }
                Button("隐藏窗口") { model.hideWindow?() }
                Divider()
            }
            Button("打开双语记录") { model.openTranscripts() }
            Divider()
            Toggle("始终置顶", isOn: $model.onTop)
            Toggle("点击穿透", isOn: $model.clickThrough)
            Toggle("屏幕共享 / 截屏时隐藏", isOn: $model.hideFromCapture)
            Divider()
            Button("退出雪笺") { model.quitApp?() }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26, height: 26)
        .help("更多")
    }

    @ViewBuilder
    private func modePicker(iconOnly: Bool) -> some View {
        if stealth {
            StealthSegments(
                options: [("transcription", iconOnly ? "captions.bubble" : nil, "转录"),
                          ("meeting", iconOnly ? "person.2" : nil, "会议"),
                          ("quiz", iconOnly ? "checklist" : nil, "问答")],
                selection: model.appMode
            ) { model.selectAppMode($0) }
            .disabled(model.busy || model.switchingSource || model.stopping)
            .help("转录：只识别一路音频 · 会议：同时识别对方和我，并启用 AI 回答 · 问答：只用 AI 刷题自测，不转录")
        } else {
            nativeModePicker(iconOnly: iconOnly)
        }
    }

    private func nativeModePicker(iconOnly: Bool) -> some View {
        Picker("模式", selection: Binding(get: { model.appMode }, set: { model.selectAppMode($0) })) {
            if iconOnly {
                Image(systemName: "captions.bubble").tag("transcription").help("转录模式")
                Image(systemName: "person.2").tag("meeting").help("会议模式")
                Image(systemName: "checklist").tag("quiz").help("极简问答模式")
            } else {
                Text("转录").tag("transcription")
                Text("会议").tag("meeting")
                Text("问答").tag("quiz")
            }
        }
        .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
        .disabled(model.busy || model.switchingSource || model.stopping)
        .help("转录：只识别一路音频 · 会议：同时识别对方和我，并启用 AI 回答 · 问答：只用 AI 刷题自测，不转录")
    }

    /// level 0: full · 1: icon buttons · 2: minimal (window actions in the menu).
    private func bar(level: Int) -> some View {
        HStack(spacing: level == 2 ? 6 : 8) {
            TrafficLights(
                onClose: { model.quitApp?() },
                onMinimize: { model.hideWindow?() },
                onZoom: { model.toggleZoom?() }
            )
            .padding(.trailing, 2)
            if !model.quizMode { status(showsText: level == 0) }
            modePicker(iconOnly: level > 0)
            if !model.quizMode { inputMenu(iconOnly: level == 2) }
            Color.clear.frame(minWidth: 8, maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle()).overlay(WindowDragRegion())
            if !model.quizMode {
                PillButton(title: transcribing ? "停止" : "开始转录", icon: transcribing ? "stop.fill" : "play.fill",
                           iconTint: transcribing && !stealth ? .red : nil, showsTitle: level == 0,
                           disabled: model.switchingSource || model.stopping) { model.toggle() }
            }
            if model.meetingMode {
                PillButton(title: "AI 回答", icon: "sparkles", prominent: true, showsTitle: level == 0) {
                    model.showAssistantPane = true
                    model.assistant.generate()
                }.help("根据当前转录回答 · ⌥⌘A")
            }
            if level < 2 {
                if !model.quizMode { Divider().frame(height: 16).padding(.horizontal, 2) }
                if model.meetingMode {
                    IconButton(icon: "sidebar.right", help: model.showAssistantPane ? "隐藏 AI 回答面板" : "显示 AI 回答面板",
                               active: model.showAssistantPane) { model.showAssistantPane.toggle() }
                }
                IconButton(icon: "gearshape", help: "设置") { model.showSettings?() }
            }
            moreMenu(includesWindowActions: level == 2)
        }
        .padding(.leading, 12).padding(.trailing, 10)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) { bar(level: 0); bar(level: 1); bar(level: 2) }
            .frame(height: model.quizMode ? 36 : Workspace.toolbarHeight)
            .stealthFade()
            .background(WindowDragRegion())
    }
}

/// Text-only stand-in for a segmented control: native segments always paint the
/// accent color, which defeats a transparent window.
private struct StealthSegments: View {
    let options: [(tag: String, icon: String?, title: String)]
    let selection: String
    let select: (String) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.tag) { option in
                let on = option.tag == selection
                Button { select(option.tag) } label: {
                    Group {
                        if let icon = option.icon { Image(systemName: icon).font(.system(size: 11)) }
                        else { Text(option.title).font(.system(size: 11.5, weight: on ? .semibold : .regular)) }
                    }
                    .foregroundStyle(on ? Color.primary : Color.secondary.opacity(0.7))
                    .padding(.horizontal, 7).frame(height: 20)
                    .overlay(alignment: .bottom) {
                        if on { Rectangle().fill(Color.primary.opacity(0.45)).frame(height: 1).padding(.horizontal, 6) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

// MARK: Transcript

/// Observes only LiveCaption, so ~10 Hz partial updates do not re-evaluate the history list.
private struct PartialCaption: View {
    @ObservedObject var live: LiveCaption
    @Environment(\.stealthChrome) private var stealth
    let showEnglish: Bool
    let showChinese: Bool
    let fontSize: Double
    /// Speaker of the last committed line, so a continuing speaker is not renamed.
    let lastSpeaker: Speaker?
    var body: some View {
        let visible = live.partials.filter { showEnglish || (showChinese && CaptionText.isMostlyChinese($0.text)) }
        if !visible.isEmpty {
            ForEach(Array(visible.enumerated()), id: \.offset) { index, line in
                if line.speaker != nil {
                    let previous = index == 0 ? lastSpeaker : visible[index - 1].speaker
                    SpeakerBlock(speaker: line.speaker, showsName: line.speaker != previous, live: true) {
                        Text(line.text).font(.system(size: fontSize)).foregroundStyle(.secondary)
                            .lineSpacing(fontSize * 0.2).captionTextSelection()
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(stealth ? Color.primary.opacity(0.3) : Color.green.opacity(0.8)).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                        Text(line.text).font(.system(size: fontSize)).foregroundStyle(.secondary)
                            .lineSpacing(fontSize * 0.2).captionTextSelection()
                    }
                }
            }
        }
    }
}

private struct LatestAnchor: View {
    @ObservedObject var live: LiveCaption
    let follow: Bool
    let proxy: ScrollViewProxy
    var body: some View {
        Color.clear.frame(height: 1).id("latest")
            .onChange(of: live.partials) { _, _ in if follow { proxy.scrollTo("latest", anchor: .bottom) } }
    }
}

/// Shown over the empty transcript; observes LiveCaption so the first partial hides it.
private struct TranscriptEmptyState: View {
    @ObservedObject var live: LiveCaption
    let hasEntries: Bool
    let running: Bool
    let busy: Bool
    let meeting: Bool
    let microphoneWarning: String
    let start: () -> Void
    var body: some View {
        if !hasEntries && live.partial.isEmpty {
            CenteredScroll {
            VStack(spacing: 10) {
                Image(systemName: running ? "waveform" : "waveform.slash")
                    .font(.system(size: 22, weight: .regular)).foregroundStyle(.tertiary)
                    .symbolEffect(.variableColor.iterative, isActive: running)
                if !microphoneWarning.isEmpty {
                    Text(microphoneWarning).font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                    // A message that already says what to do needs no second hint.
                    Text(microphoneWarning.hasSuffix("。") ? "对方的声音照常转录。" : "请打开上方音频来源菜单，检查所选麦克风。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(running ? "正在聆听" : "尚未开始转录").font(.system(size: 13, weight: .semibold))
                    Text(running ? "检测到语音后，英文原文与中文翻译会实时出现在这里。"
                         : meeting ? "会议模式会同时识别对方（系统音频）和我（麦克风），并标注是谁说的。不戴耳机时，麦克风录到的扬声器回声会被自动静音。"
                         : "开始后，实时识别的英文与中文翻译会显示在这里，完整记录自动保存。")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 260)
                }
                if !running && !busy {
                    PillButton(title: meeting ? "开始会议转录" : "开始转录", icon: "play.fill", action: start).padding(.top, 4)
                }
            }
            .padding(20)
            }
        }
    }
}

private struct TranscriptPane: View {
    @ObservedObject var model: AppModel

    private var showsBanner: Bool {
        model.stopping || model.busy || model.switchingSource || model.modelDownloadProgress != nil ||
            (!model.running && !model.status.hasPrefix("就绪") && !model.status.hasPrefix("已停止"))
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if model.stopping || model.busy || model.switchingSource { ProgressView().controlSize(.small) }
                else { Image(systemName: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.orange) }
                Text(model.switchingSource && !model.stopping ? "正在切换输入或识别服务…" : model.status)
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if let progress = model.modelDownloadProgress { ProgressView(value: progress).controlSize(.small) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Workspace.subtleFill))
        .padding(.horizontal, Workspace.gutter).padding(.bottom, 6)
    }

    private func entry(english: String, chinese: String?, speaker: Speaker? = nil, showsName: Bool = false) -> some View {
        SpeakerBlock(speaker: speaker, showsName: showsName) {
            VStack(alignment: .leading, spacing: 5) {
                if CaptionText.isMostlyChinese(english) {
                    // Chinese speech is shown once, as recognized, with no translation line.
                    if model.showEnglish || model.showChinese {
                        Text(english).font(.system(size: model.fontSize)).foregroundStyle(.primary)
                            .lineSpacing(model.fontSize * 0.18).captionTextSelection()
                    }
                } else {
                    if model.showEnglish {
                        Text(english).font(.system(size: model.englishFontSize)).foregroundStyle(.primary)
                            .lineSpacing(model.englishFontSize * 0.2).captionTextSelection()
                    }
                    if model.showChinese {
                        Text(chinese ?? "翻译中…").font(.system(size: model.fontSize))
                            .foregroundStyle(chinese == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                            .lineSpacing(model.fontSize * 0.18).captionTextSelection()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hasEntries: Bool {
        model.displayMode == "history" ? !model.history.entries.isEmpty : model.history.latestCompleted != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(icon: "text.bubble", title: "实时转录",
                       detail: model.displayMode == "history" && !model.history.entries.isEmpty ? "\(model.history.entries.count) 段" : "") {
                if !model.latency.isEmpty {
                    Text(model.latency).font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit()
                }
            }
            if showsBanner { banner }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if model.displayMode == "history" {
                            ForEach(Array(model.history.entries.enumerated()), id: \.element.id) { index, item in
                                let previous = index > 0 ? model.history.entries[index - 1].speaker : nil
                                entry(english: item.english, chinese: item.chinese, speaker: item.speaker,
                                      showsName: item.speaker != nil && item.speaker != previous).id(item.id)
                            }
                        } else if let item = model.history.latestCompleted {
                            entry(english: item.english, chinese: item.chinese, speaker: item.speaker, showsName: true)
                        }
                        PartialCaption(live: model.live, showEnglish: model.showEnglish, showChinese: model.showChinese,
                                       fontSize: model.englishFontSize, lastSpeaker: model.displayMode == "history"
                                       ? model.history.entries.last?.speaker : model.history.latestCompleted?.speaker)
                        LatestAnchor(live: model.live, follow: model.followLatest, proxy: proxy)
                    }
                    .padding(.horizontal, Workspace.gutter).padding(.top, 2).padding(.bottom, 18)
                }
                .scrollIndicators(.automatic)
                .background(ReadingScrollMonitor { if model.displayMode == "history" { model.followLatest = false } })
                .onChange(of: model.history.entries.last) { _, _ in if model.followLatest { proxy.scrollTo("latest", anchor: .bottom) } }
                .onChange(of: model.followLatest) { _, follow in if follow { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("latest", anchor: .bottom) } } }
                .onChange(of: model.displayMode) { _, _ in if model.followLatest { proxy.scrollTo("latest", anchor: .bottom) } }
                .overlay(TranscriptEmptyState(live: model.live, hasEntries: hasEntries, running: model.running,
                                              busy: model.busy || model.switchingSource, meeting: model.meetingMode,
                                              microphoneWarning: model.microphoneWarning) { model.toggle() })
                .overlay(alignment: .bottom) {
                    if !model.followLatest {
                        PillButton(title: "回到最新", icon: "arrow.down") { model.followLatest = true }
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.regularMaterial)
                                .opacity(model.chromeIsStealthy ? 0 : 1))
                            .shadow(color: .black.opacity(model.chromeIsStealthy ? 0 : 0.18), radius: 8, y: 2)
                            .stealthFade()
                            .padding(.bottom, 12)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(.easeOut(duration: 0.15), value: model.followLatest)
            }
        }
    }
}

// MARK: AI answer

private struct AnswerSkeleton: View {
    let phase: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(phase.isEmpty ? "正在生成…" : phase).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            TimelineView(.animation) { context in
                let pulse = 0.5 + 0.5 * sin(context.date.timeIntervalSinceReferenceDate * 2.4)
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(0..<3, id: \.self) { line in
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.05 + 0.04 * pulse))
                            .frame(height: 10)
                            .padding(.trailing, CGFloat([0, 36, 110][line]))
                    }
                }
            }
        }
        .accessibilityLabel(phase.isEmpty ? "正在生成" : phase)
    }
}

private struct AnswerEmptyState: View {
    let documentCount: Int
    let generate: () -> Void
    var body: some View {
        CenteredScroll {
            VStack(spacing: 10) {
                Image(systemName: "sparkles").font(.system(size: 22)).foregroundStyle(.tertiary)
                Text("等待提问").font(.system(size: 13, weight: .semibold))
                Text("对方提问后按 ⌥⌘A 或点击「AI 回答」。也可以在下方输入问题、粘贴图片。")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 270)
                PillButton(title: "根据转录回答", icon: "sparkles", prominent: true, action: generate).padding(.top, 4)
                Text(documentCount == 0 ? "未添加参考资料 · 可在设置中添加" : "已加载 \(documentCount) 份参考资料")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary).padding(.top, 2)
            }
            .padding(20)
        }
    }
}

/// Attachments are up to 1600 px JPEGs. Building an NSImage from that data inside
/// `body` decoded every attached image again on each keystroke in the composer
/// and on each streamed answer token; a small thumbnail is decoded once instead.
@MainActor
enum AttachmentThumbnails {
    private static let cache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>(); cache.countLimit = 64; return cache
    }()

    static func image(for attachment: ImageAttachment) -> NSImage? {
        let key = attachment.id as NSUUID
        if let cached = cache.object(forKey: key) { return cached }
        // 256 px on the long side still fills a 48 pt square at 2x for images up to 2.6:1.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
        ]
        guard let source = CGImageSourceCreateWithData(attachment.data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: thumbnail, size: NSSize(width: thumbnail.width, height: thumbnail.height))
        cache.setObject(image, forKey: key)
        return image
    }
}

private struct AttachmentThumbnail: View {
    let attachment: ImageAttachment
    var size: CGFloat = 48
    var remove: (() -> Void)? = nil
    var body: some View {
        Group {
            if let image = AttachmentThumbnails.image(for: attachment) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .contentShape(Rectangle())
        .onTapGesture { ImagePreview.show(attachment) }
        .help("点击放大查看")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { ImagePreview.show(attachment) }
        .overlay(alignment: .topTrailing) {
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(PressableStyle()).offset(x: 5, y: -5).help("移除图片")
            }
        }
    }
}

/// Click-to-enlarge for attachment thumbnails: a plain floating viewer at full
/// resolution (scaled to fit the screen). Esc, a click on the image, or clicking
/// anywhere else closes it. It follows the "hide from screen sharing" setting.
@MainActor
enum ImagePreview {
    static var hideFromCapture = true
    private static var panel: ViewerPanel?

    final class ViewerPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        private var closing = false
        override func close() { guard !closing else { return }; closing = true; super.close() }
        override func cancelOperation(_ sender: Any?) { close() }
        override func resignKey() { super.resignKey(); close() }
    }

    static func show(_ attachment: ImageAttachment) {
        guard let image = NSImage(data: attachment.data) else { return }
        panel?.close()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        // Pixel size shown at 1 point per pixel on a 2x screen, never beyond 85% of the screen.
        let scale = screen?.backingScaleFactor ?? 2
        var size = NSSize(width: max(image.size.width, 1), height: max(image.size.height, 1))
        if let rep = image.representations.first, rep.pixelsWide > 0 {
            size = NSSize(width: CGFloat(rep.pixelsWide) / scale, height: CGFloat(rep.pixelsHigh) / scale)
        }
        let fit = min(1, visible.width * 0.85 / size.width, visible.height * 0.85 / size.height)
        size = NSSize(width: max(160, (size.width * fit).rounded()), height: max(100, (size.height * fit).rounded()))

        let viewer = ViewerPanel(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        viewer.titleVisibility = .hidden
        viewer.titlebarAppearsTransparent = true
        viewer.isMovableByWindowBackground = true
        viewer.isReleasedWhenClosed = false
        viewer.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        viewer.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        viewer.sharingType = hideFromCapture ? .none : .readOnly
        viewer.contentAspectRatio = size
        viewer.contentView = NSHostingView(rootView:
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.85))
                .contentShape(Rectangle())
                .onTapGesture { panel?.close() }
                .accessibilityLabel("截图预览")
        )
        viewer.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                               width: size.width, height: size.height), display: false)
        panel = viewer
        NSApp.activate(ignoringOtherApps: true)
        viewer.makeKeyAndOrderFront(nil)
    }
}

/// Converts pasted or dropped images into downscaled JPEGs for Gemini.
enum ImageImport {
    static let maxPixel: CGFloat = 1600

    /// Cheap check without decoding, used to enable Paste for image-only clipboards.
    static func hasImages(in pasteboard: NSPasteboard) -> Bool {
        let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions) { return true }
        let types = pasteboard.types ?? []
        if types.contains(.fileURL) || pasteboard.string(forType: .string) != nil { return false }
        return pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Image files first (Finder copies also carry a filename string), then
    /// raw image data. Plain text without images returns nothing.
    static func attachments(from pasteboard: NSPasteboard) -> [ImageAttachment] {
        let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL], !urls.isEmpty {
            return urls.compactMap { NSImage(contentsOf: $0).flatMap(attachment(from:)) }
        }
        // Copied non-image files and rich text from Office apps also carry image
        // representations; those are pasted as text, not as pictures.
        let types = pasteboard.types ?? []
        if types.contains(.fileURL) || pasteboard.string(forType: .string) != nil { return [] }
        let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage] ?? []
        return images.compactMap(attachment(from:))
    }

    static func attachment(from image: NSImage) -> ImageAttachment? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return attachment(from: source, maxPixel: maxPixel)
    }

    /// Downscales (never upscales) and encodes in memory; nothing is written to disk.
    static func attachment(from source: CGImage, maxPixel: CGFloat) -> ImageAttachment? {
        let scale = min(1, maxPixel / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale)), height = max(1, Int(CGFloat(source.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Flatten transparency onto white so screenshots of dark-on-clear UI stay readable.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage(),
              let jpeg = NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return nil }
        return ImageAttachment(data: jpeg, mimeType: "image/jpeg")
    }
}

/// Multi-line input that grows with its text. Return sends, Shift-Return adds a
/// line, and Return while an input method is composing confirms the candidate.
/// Pasting or dropping images hands them to the composer instead of inserting text.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    let onSubmit: () -> Void
    let onImages: ([ImageAttachment]) -> Void
    var focusRequest: UUID? = nil

    final class TextView: NSTextView {
        var onImages: (([ImageAttachment]) -> Void)?
        /// A plain-text view disables Paste when the clipboard holds no text
        /// (e.g. a screenshot), so ⌘V would never reach `paste(_:)`.
        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(paste(_:)), ImageImport.hasImages(in: .general) { return true }
            return super.validateUserInterfaceItem(item)
        }
        override func paste(_ sender: Any?) {
            let images = ImageImport.attachments(from: .general)
            if !images.isEmpty { onImages?(images) } else { pasteAsPlainText(sender) }
        }
        private func droppedImages(_ info: NSDraggingInfo) -> [ImageAttachment] {
            ImageImport.attachments(from: info.draggingPasteboard)
        }
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self, NSImage.self], options: nil) ? .copy : super.draggingEntered(sender)
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self, NSImage.self], options: nil) ? .copy : super.draggingUpdated(sender)
        }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let images = droppedImages(sender)
            if !images.isEmpty { onImages?(images); return true }
            return super.performDragOperation(sender)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        var lastFocus: UUID?
        init(_ parent: ComposerTextView) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
            report(view)
        }
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                parent.onSubmit()
            }
            return true
        }
        func report(_ view: NSTextView) {
            guard let manager = view.layoutManager, let container = view.textContainer else { return }
            manager.ensureLayout(for: container)
            let measured = ceil(manager.usedRect(for: container).height + view.textContainerInset.height * 2)
            if abs(measured - parent.height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = measured }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        // No scroller: with "always show scroll bars" (or a mouse attached) AppKit draws a
        // gray knob at the right edge of this small field. Long input still scrolls.
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        let view = TextView()
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 13)
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 0, height: 3)
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.delegate = context.coordinator
        view.onImages = onImages
        view.registerForDraggedTypes([.fileURL, .png, .tiff])
        view.setAccessibilityLabel("向 AI 提问")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? TextView else { return }
        view.onImages = onImages
        if let focusRequest, context.coordinator.lastFocus != focusRequest {
            context.coordinator.lastFocus = focusRequest
            view.window?.makeFirstResponder(view)
        }
        if view.string != text {
            view.string = text
            context.coordinator.report(view)
        }
    }
}

final class ComposerMetrics: ObservableObject { @Published var height: CGFloat = 20 }

private struct Composer: View {
    @ObservedObject var assistant: AnswerAssistant
    @StateObject private var metrics = ComposerMetrics()
    @Environment(\.stealthChrome) private var stealth

    private var placeholder: String {
        if assistant.followUp != nil { return "输入你想追问的内容…" }
        return assistant.attachments.isEmpty ? "输入问题，或粘贴 / 拖入图片…" : "说明你想问什么（可留空，直接解释图片）"
    }

    private var canSend: Bool {
        !assistant.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !assistant.attachments.isEmpty
    }

    private func chooseImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            assistant.attach(panel.urls.compactMap { NSImage(contentsOf: $0).flatMap(ImageImport.attachment(from:)) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let ref = assistant.followUp {
                HStack(spacing: 6) {
                    Label("追问 \(ref.model.shortTitle)", systemImage: "arrowshape.turn.up.left")
                    Text(Markdown.preview(ref.answer)).lineLimit(1).foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    IconButton(icon: "xmark", help: "取消引用") { assistant.cancelFollowUp() }
                }.font(.caption)
            }
            if !assistant.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(assistant.attachments) { item in
                            AttachmentThumbnail(attachment: item) { assistant.removeAttachment(item.id) }
                        }
                    }
                    .padding(.top, 6).padding(.trailing, 6)
                }
                .scrollIndicators(.never)
            }
            ComposerTextView(text: $assistant.draft, height: $metrics.height,
                             onSubmit: { assistant.ask() }, onImages: { assistant.attach($0) }, focusRequest: assistant.followUp?.id)
                .frame(height: min(max(metrics.height, 20), 112))
                .overlay(alignment: .topLeading) {
                    if assistant.draft.isEmpty {
                        Text(placeholder)
                            .font(.system(size: 13)).foregroundStyle(.tertiary).padding(.top, 3).allowsHitTesting(false)
                    }
                }
            HStack(spacing: 6) {
                IconButton(icon: "photo.badge.plus", help: "添加图片") { chooseImages() }
                if assistant.composerMessage.isEmpty {
                    Menu {
                        ForEach(AnswerModel.allCases) { item in
                            Toggle(isOn: Binding(
                                get: { assistant.isSelected(item) },
                                set: { assistant.setModel(item, enabled: $0) }
                            )) {
                                Text("\(item.title) · \(item.speedNote)")
                            }
                            .disabled(assistant.isSelected(item) && assistant.selectedModels.count == 1)
                        }
                    } label: {
                        Text(footnote).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.visible)
                    .help("点击勾选一个或多个 AI 模型并行回答")
                    .layoutPriority(1)
                    ThinkingMenu(assistant: assistant)
                } else {
                    Text(assistant.composerMessage).font(.system(size: 10.5))
                        .foregroundStyle(stealth ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                        .lineLimit(1).truncationMode(.tail).help(assistant.composerMessage)
                }
                Spacer(minLength: 4)
                Button { assistant.ask() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(canSend && !stealth ? Color.white : (canSend ? Color.primary : Color.secondary))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(canSend && !stealth ? Color.accentColor : Color.primary.opacity(stealth ? 0.06 : 0.08)))
                }
                .buttonStyle(PressableStyle())
                .disabled(!canSend)
                .help("发送（Return）· Shift-Return 换行")
                .accessibilityLabel("发送问题")
            }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(stealth ? 0.02 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(stealth ? 0.08 : 0.1), lineWidth: 0.5))
        // Stay readable while a question is being written or a problem is shown, even if the pointer moves away.
        .stealthFade(resting: assistant.draft.isEmpty && assistant.attachments.isEmpty && assistant.composerMessage.isEmpty ? 0 : 1)
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    private var footnote: String {
        let backendTitle = assistant.backend == .studio ? "官方 API" : "Vertex AI"
        guard !assistant.replies.isEmpty else {
            return "\(assistant.selectedModelsSummary) · \(backendTitle)"
        }
        if assistant.replies.map(\.model) != assistant.selectedModels {
            return "下次改用 \(assistant.selectedModelsSummary)"
        }
        if assistant.replies.count == 1, let only = assistant.replies.first {
            guard let answered = only.answeredBy else { return "\(only.model.title) · \(backendTitle)" }
            let base = only.fellBack ? "本次由 \(answered.title) 回答（\(only.model.shortTitle) 繁忙）" : "本次由 \(answered.title) 回答"
            return base + " · " + only.model.thinkingLabel(only.thinking)
        }
        let done = assistant.replies.filter { !$0.generating }.count
        return "\(done)/\(assistant.replies.count) 已完成 · \(assistant.selectedModelsSummary)"
    }
}

/// Composer chip for the thinking level: one tap sets every selected model,
/// and per-model submenus allow mixing (e.g. Flash-Lite minimal + Neon high).
private struct ThinkingMenu: View {
    @ObservedObject var assistant: AnswerAssistant

    private var label: String {
        if let common = assistant.commonThinking { return "思考 \(common.title)" }
        return "思考 混合"
    }

    var body: some View {
        Menu {
            Section("全部已选模型") {
                ForEach(ThinkingLevel.allCases) { level in
                    Toggle(isOn: Binding(
                        get: { assistant.commonThinking == level },
                        set: { _ in assistant.setThinkingForSelected(level) }
                    )) {
                        Text("\(level.title) · \(level.detail)")
                    }
                    .disabled(!assistant.selectedModels.contains { $0.supportedThinking.contains(level) })
                }
            }
            if assistant.selectedModels.count > 1 {
                Section("按模型单独设置") {
                    ForEach(assistant.selectedModels) { model in
                        Picker("\(model.shortTitle) · \(model.thinkingLabel(assistant.thinking(for: model)))", selection: Binding(
                            get: { assistant.thinking(for: model) },
                            set: { assistant.setThinking($0, for: model) }
                        )) {
                            ForEach(model.supportedThinking) { Text(model.thinkingTitle($0)).tag($0) }
                        }
                    }
                }
            }
            Divider()
            Text("越高越慢、越周全；新设置从下一次回答生效")
        } label: {
            HStack(spacing: 3) {
                Image(systemName: assistant.commonThinking?.symbol ?? "gauge.with.dots.needle.67percent")
                    .font(.system(size: 10))
                Text(label).font(.system(size: 10.5))
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .help(assistant.thinkingSummary + "（点击切换思考强度）")
        .accessibilityLabel("思考强度：\(assistant.thinkingSummary)")
    }
}

extension NSTextView {
    /// SwiftUI probes multiple widths, including narrow ones after the final layout, so the container is put back.
    func height(fitting width: CGFloat) -> CGFloat? {
        guard let container = textContainer, let layout = layoutManager else { return nil }
        let originalSize = container.size
        defer { if container.size != originalSize { container.size = originalSize } }
        if originalSize.width != width {
            container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        return ceil(layout.usedRect(for: container).height)
    }
}

/// Code inside an answer, with its own copy button.
private struct CodeBlock: View {
    let part: AnswerPart
    let fontSize: Double
    /// False while the block is still arriving, so half a function cannot be copied.
    let complete: Bool
    @StateObject private var copied = HoverState()
    @Environment(\.stealthChrome) private var stealth

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(part.language ?? "").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
                Spacer(minLength: 4)
                IconButton(icon: copied.on ? "checkmark" : "doc.on.doc", help: "复制代码", active: copied.on, disabled: !complete) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(part.text, forType: .string)
                    copied.on = true
                    Task { try? await Task.sleep(nanoseconds: 1_200_000_000); copied.on = false }
                }
            }
            .stealthFade()
            CodeText(code: part.text, language: part.language ?? "", size: fontSize * 0.9).overlay(CursorRegion(cursor: .iBeam))
        }
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(stealth ? 0.02 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

/// Observes only AnswerAssistant, so streamed tokens never re-render the transcript.
private struct AnswerPane: View {
    @ObservedObject var assistant: AnswerAssistant
    let fontSize: Double
    @Environment(\.stealthChrome) private var stealth

    private var copyButton: some View {
        let target = assistant.primaryCopyTarget
        let helpText = assistant.replies.count > 1 && target != nil
            ? "复制 \(target!.model.shortTitle) 回答正文"
            : "复制回答正文"
        return IconButton(icon: assistant.copied ? "checkmark" : "doc.on.doc", help: helpText,
                          active: assistant.copied, disabled: target == nil) {
            guard let target else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(target.text, forType: .string)
            assistant.markCopied()
        }
    }

    private var pastMenu: some View {
        Menu {
            ForEach(assistant.pastAnswers.reversed()) { past in
                Button(past.title) { assistant.reopen(past) }
            }
        } label: {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 13)).foregroundStyle(.secondary)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        // A borderless menu draws its icon in the primary color, darker than the buttons beside it.
        .menuStyle(.button).buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("之前的回答")
        .accessibilityLabel("之前的回答")
    }

    private func header(compact: Bool) -> some View {
        PaneHeader(icon: "sparkles", title: "AI 回答", iconTint: .accentColor) {
            if assistant.generating && assistant.replies.contains(where: { !$0.text.isEmpty }) {
                ProgressView().controlSize(.mini).padding(.trailing, 2)
            }
            if compact {
                Menu {
                    Picker("回答长度", selection: Binding(get: { assistant.mode }, set: { assistant.selectMode($0) })) {
                        ForEach(AnswerMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: { Text(assistant.mode.title).font(.system(size: 11.5)) }
                .menuStyle(.borderlessButton).fixedSize()
            } else {
                Picker("回答长度", selection: Binding(get: { assistant.mode }, set: { assistant.selectMode($0) })) {
                    ForEach(AnswerMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                .help("Short 通常用 2–3 句回答并给出依据，Detailed 用 4–6 句展开解释")
            }
            if !assistant.pastAnswers.isEmpty { pastMenu }
            IconButton(icon: "arrow.clockwise", help: "重新生成") { assistant.regenerate() }
            copyButton
            IconButton(icon: "xmark", help: "清除回答", disabled: !assistant.hasContent) { assistant.dismiss() }
        }
    }

    private func questionBlock(_ question: ManualQuestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("你的问题").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary).kerning(0.6)
            if let ref = question.followUp {
                Text("追问 \(ref.model.shortTitle) · \(Markdown.preview(ref.answer))").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if !question.images.isEmpty {
                HStack(spacing: 8) {
                    ForEach(question.images) { AttachmentThumbnail(attachment: $0, size: 40) }
                }
            }
            if !question.text.isEmpty {
                Text(question.text).font(.system(size: 13)).foregroundStyle(.secondary).captionTextSelection()
            }
        }
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Workspace.separator).frame(height: 1) }
    }

    private func replyTextBlock(_ reply: ModelReply) -> some View {
        let parts = AnswerPrompt.parts(of: reply.text), finished = !reply.generating || !reply.translation.isEmpty
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if part.isCode {
                    CodeBlock(part: part, fontSize: fontSize, complete: finished || index < parts.count - 1)
                } else {
                    MarkdownText(prose: part.text, size: fontSize, lead: index == 0, finished: finished || index < parts.count - 1, dim: reply.isMeetingStatus)
                        .overlay(CursorRegion(cursor: .iBeam))
                }
            }
            if !reply.translation.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("中文翻译").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary).kerning(0.6)
                    MarkdownText(prose: reply.translation, size: fontSize * 0.94, finished: !reply.generating, dim: true)
                        .overlay(CursorRegion(cursor: .iBeam))
                }
                .padding(.top, 12)
                .overlay(alignment: .top) { Rectangle().fill(Workspace.separator).frame(height: 1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func errorBanner(_ message: String, retry: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.system(size: 12.5)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true).captionTextSelection()
                PillButton(title: "重试", icon: "arrow.clockwise", action: retry)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.08)))
    }

    @ViewBuilder private func followUpButton(_ reply: ModelReply) -> some View {
        if !reply.isMeetingStatus {
            Button { assistant.beginFollowUp(to: reply) } label: {
                Label("追问这条", systemImage: "arrowshape.turn.up.left")
            }.buttonStyle(.borderless).font(.caption)
        }
    }

    private func modelCard(_ reply: ModelReply) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(reply.effectiveTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(reply.model.thinkingLabel(reply.thinking))
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                if reply.firstTokenSeconds != nil {
                    ViewThatFits(in: .horizontal) {
                        Text(reply.timing).fixedSize()
                        if let seconds = reply.firstSentenceSeconds {
                            Text(String(format: "首句 %.1fs", seconds)).fixedSize()
                        }
                        EmptyView()
                    }
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary).monospacedDigit()
                    .help(reply.timing)
                }
                Spacer(minLength: 4)
                if reply.generating && !reply.text.isEmpty {
                    ProgressView().controlSize(.mini).scaleEffect(0.8)
                }
                IconButton(icon: reply.copied ? "checkmark" : "doc.on.doc",
                           help: "复制 \(reply.model.shortTitle) 回答正文",
                           active: reply.copied, disabled: reply.text.isEmpty || reply.isMeetingStatus) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(reply.text, forType: .string)
                    assistant.markCopied(model: reply.model)
                }
            }
            if !reply.text.isEmpty {
                replyTextBlock(reply)
                followUpButton(reply)
            }
            if !reply.errorMessage.isEmpty {
                errorBanner(reply.errorMessage) { assistant.retryModel(reply.model) }
            } else if reply.text.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(assistant.phase(for: reply))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private func jumpBar(scrollTo: @escaping (AnswerModel) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(assistant.replies) { reply in
                    Button { scrollTo(reply.model) } label: {
                        HStack(spacing: 5) {
                            if !reply.errorMessage.isEmpty {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .font(.system(size: 10)).foregroundStyle(.orange)
                            } else if reply.generating && reply.text.isEmpty {
                                ProgressView().controlSize(.mini).scaleEffect(0.65).frame(width: 11, height: 11)
                            } else if reply.generating {
                                Circle().fill(stealth ? Color.primary.opacity(0.5) : Color.accentColor).frame(width: 6, height: 6)
                            } else {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 10)).foregroundStyle(stealth ? Color.secondary : Color.accentColor)
                            }
                            Text(reply.model.shortTitle).font(.system(size: 11, weight: .medium))
                            if let sec = reply.finishedSeconds ?? reply.firstTokenSeconds {
                                Text(String(format: "%.1fs", sec))
                                    .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(PressableStyle())
                    .help("跳转到 \(reply.model.title)")
                }
            }
            .padding(.horizontal, Workspace.gutter).padding(.bottom, 8)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                // The native segmented control paints the accent color; stealth uses the text menu.
                if stealth { header(compact: true) }
                else { ViewThatFits(in: .horizontal) { header(compact: false); header(compact: true) } }
            }
            .stealthFade()
            Group {
                if !assistant.hasContent {
                    AnswerEmptyState(documentCount: assistant.documents.count) { assistant.generate() }
                } else {
                    ScrollViewReader { proxy in
                        VStack(spacing: 0) {
                            if assistant.replies.count > 1 {
                                jumpBar { model in
                                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(model, anchor: .top) }
                                }
                                .stealthFade()
                            }
                            ScrollView {
                                VStack(alignment: .leading, spacing: 14) {
                                    if let question = assistant.question { questionBlock(question) }
                                    if !assistant.errorMessage.isEmpty {
                                        errorBanner(assistant.errorMessage) { assistant.regenerate() }
                                    } else if !assistant.meetingNotice.isEmpty {
                                        Label(assistant.meetingNotice, systemImage: "waveform")
                                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                                    } else if assistant.replies.isEmpty {
                                        AnswerSkeleton(phase: assistant.phase)
                                    } else if assistant.replies.count == 1, let only = assistant.replies.first {
                                        if !only.text.isEmpty {
                                            replyTextBlock(only)
                                            if !only.timing.isEmpty && !only.isMeetingStatus {
                                                Text(only.timing).font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                                            }
                                            followUpButton(only)
                                        }
                                        if !only.errorMessage.isEmpty {
                                            errorBanner(only.errorMessage) { assistant.retryModel(only.model) }
                                        } else if only.text.isEmpty {
                                            AnswerSkeleton(phase: assistant.phase(for: only))
                                        }
                                    } else {
                                        ForEach(assistant.replies) { reply in
                                            modelCard(reply).id(reply.model)
                                        }
                                    }
                                }
                                .padding(.horizontal, Workspace.gutter).padding(.top, 4).padding(.bottom, 18)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            Composer(assistant: assistant)
        }
        .background(Color.primary.opacity(0.025))
    }
}

// MARK: Quiz

/// Quiz mode: a bare display area for the final answer over one slim input line.
/// No headers, cards, model menus or thinking chips; those live in Settings.
private struct QuizPane: View {
    @ObservedObject var assistant: AnswerAssistant
    @StateObject private var metrics = ComposerMetrics()
    @Environment(\.stealthChrome) private var stealth

    private var hasDraft: Bool {
        !assistant.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !assistant.attachments.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            display
            inputBar
        }
    }

    // MARK: Display

    private var display: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) { answers }
                    // Anti-shoulder-surfing: the answer row is invisible until the pointer
                    // comes within a few points of it, and fades out again when it leaves.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .approachReveal(ramp: 28, peak: 1)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .topLeading)
                    // Empty space moves the window (there is no toolbar in quiz mode).
                    .background(WindowDragRegion(paintsHitArea: true))
            }
            .scrollIndicators(.never)
        }
        .frame(maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if assistant.hasContent { actions }
        }
    }

    private static let answerSize: CGFloat = 11.5
    private static let ink = Color.primary.opacity(0.36)
    private static let faint = Color.primary.opacity(0.2)

    @ViewBuilder
    private var answers: some View {
        let results = assistant.quizResults
        if !results.lines.isEmpty {
            let column = VStack(alignment: .leading, spacing: 4) {
                ForEach(results.lines.indices, id: \.self) { i in answerLine(results.lines[i]) }
            }
            Group {
                if results.lines.contains(where: { $0.answer.contains("\n") }) { column }
                else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            ForEach(results.lines.indices, id: \.self) { i in
                                if i > 0 { Text("·").font(.caption).foregroundStyle(Self.faint) }
                                answerLine(results.lines[i])
                            }
                        }.fixedSize()
                        column
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(results.lines.map(\.value).joined(separator: " · "))
        } else if !assistant.errorMessage.isEmpty {
            Text("!").font(.system(size: Self.answerSize, weight: .light)).foregroundStyle(Self.faint)
                .accessibilityLabel("回答失败")
        }
    }

    private func answerLine(_ line: QuizResults.Line) -> some View {
        Text(line.value).font(.system(size: Self.answerSize, weight: .light)).monospacedDigit()
            .foregroundStyle(line.answer.isEmpty ? Self.faint : Self.ink).lineSpacing(2).captionTextSelection()
    }

    /// Refresh / copy / clear: invisible until the pointer nears the top-right corner.
    private var actions: some View {
        HStack(spacing: 0) {
            IconButton(icon: "arrow.clockwise", help: "重新回答", disabled: assistant.question == nil) { assistant.regenerate() }
            IconButton(icon: assistant.copied ? "checkmark" : "doc.on.doc", help: "复制答案",
                       active: assistant.copied, disabled: assistant.primaryCopyTarget == nil) {
                guard let target = assistant.primaryCopyTarget else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(target.text, forType: .string)
                assistant.markCopied()
            }
            IconButton(icon: "xmark", help: "清空") { assistant.dismiss() }
        }
        .scaleEffect(0.85, anchor: .topTrailing)
        .padding(.top, 2).padding(.trailing, 4)
        .approachReveal(ramp: 50, peak: 0.75)
    }

    // MARK: Input

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !assistant.composerMessage.isEmpty { Text(assistant.composerMessage).font(.caption).foregroundStyle(.secondary) }
            if !assistant.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(assistant.attachments) { item in
                            AttachmentThumbnail(attachment: item, size: 26) { assistant.removeAttachment(item.id) }
                        }
                    }
                    .padding(.top, 6).padding(.trailing, 6)
                }
                .scrollIndicators(.never)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ComposerTextView(text: $assistant.draft, height: $metrics.height,
                                 onSubmit: { assistant.ask() }, onImages: { assistant.attach($0) })
                    .frame(height: min(max(metrics.height, 18), 84))
                if hasDraft {
                    Button { assistant.ask() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 16))
                            .foregroundStyle(stealth ? Color.secondary : Color.accentColor)
                    }
                    .buttonStyle(PressableStyle())
                    .help("发送（Return）· Shift-Return 换行")
                    .accessibilityLabel("发送题目")
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(stealth ? 0.02 : 0.03)))
        }
        .padding(.horizontal, 6).padding(.bottom, 6)
        // Anti-shoulder-surfing: the bar, its screenshot queue and send button stay invisible
        // at any window opacity (even with a draft) until the pointer comes near.
        .approachReveal(ramp: 40, peak: 1)
    }

}
