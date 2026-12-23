import AppKit
import Combine
import SwiftUI

/// Status-item icon. The system-looking ones let the item pass for a built-in
/// macOS menu extra; the last one is the app's own icon.
enum MenuBarIcon: String, CaseIterable, Identifiable {
    case spotlight, controlCenter, wifi, clock, app
    static let defaultsKey = "menuBarIcon"
    static let fallback = MenuBarIcon.spotlight
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .spotlight: return "magnifyingglass"
        case .controlCenter: return "switch.2"
        case .wifi: return "wifi"
        case .clock: return "clock"
        case .app: return "captions.bubble"
        }
    }
    var title: String {
        switch self {
        case .spotlight: return "聚焦搜索"
        case .controlCenter: return "控制中心"
        case .wifi: return "Wi-Fi"
        case .clock: return "时钟"
        case .app: return "雪笺原图标"
        }
    }
    static var current: MenuBarIcon {
        MenuBarIcon(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? fallback
    }
}

/// Mirrors the current AI answer into the macOS menu bar: a one-line snippet
/// next to the status icon (streams live), and the full answer with its
/// translation at the top of the status menu.
@MainActor
final class MenuBarAnswerController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let assistant: AnswerAssistant
    private let menu: NSMenu
    private let answerItem = NSMenuItem()
    private let answerSeparator = NSMenuItem.separator()
    private let settingsItem = NSMenuItem(title: "菜单栏显示回答", action: nil, keyEquivalent: "")
    private let hosting: CaptureAwareHostingView<MenuBarAnswerView>
    private var observation: AnyCancellable?
    private var currentSymbol = ""
    private var refreshPending = false
    private var menuOpen = false
    private var hideFromCapture = true
    /// Opens the floating window, e.g. from the menu's "显示窗口" button.
    var showWindow: () -> Void = {}

    static let menuWidth: CGFloat = 400

    private var defaultsObservation: NSObjectProtocol?

    init(item: NSStatusItem, menu: NSMenu, assistant: AnswerAssistant) {
        self.item = item
        self.menu = menu
        self.assistant = assistant
        hosting = CaptureAwareHostingView(rootView: MenuBarAnswerView(assistant: assistant, scrollHeight: nil, actions: .init()))
        super.init()
        hosting.rootView = MenuBarAnswerView(assistant: assistant, scrollHeight: nil, actions: actions)
        answerItem.view = hosting
        menu.insertItem(answerItem, at: 0)
        menu.insertItem(answerSeparator, at: 1)
        menu.delegate = self
        buildSettingsMenu()
        item.button?.imagePosition = .imageLeading
        item.button?.lineBreakMode = .byTruncatingTail
        // objectWillChange fires before the value changes; refresh on the next main-queue turn,
        // which also runs while the menu is tracking (unlike RunLoop.main in default mode).
        observation = assistant.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }
        // The icon can also be changed from the Settings window.
        defaultsObservation = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        refresh()
    }

    private var actions: MenuBarAnswerView.Actions {
        .init(
            copy: { [weak self] text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self?.menu.cancelTracking()
            },
            regenerate: { [weak self] in self?.assistant.regenerate() },
            open: { [weak self] in self?.menu.cancelTracking(); self?.showWindow() },
            clear: { [weak self] in self?.menu.cancelTracking(); self?.assistant.dismiss() }
        )
    }

    /// Keeps the status item and menu out of screen sharing when the user asked for it.
    func apply(hideFromCapture hide: Bool) {
        hideFromCapture = hide
        hosting.sharingType = hide ? .none : .readOnly
        item.button?.window?.sharingType = hide ? .none : .readOnly
    }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.refresh()
        }
    }

    private func refresh() {
        let length = assistant.menuBarLength
        let showsAnswer = length != .off && (assistant.hasContent || !assistant.composerMessage.isEmpty)
        answerItem.isHidden = !showsAnswer
        answerSeparator.isHidden = !showsAnswer
        updateButton(length: length)
        if menuOpen && showsAnswer { resize() }
    }

    private func updateButton(length: MenuBarAnswerLength) {
        guard let button = item.button else { return }
        // Always the chosen disguise icon: no bubble/sparkle variants that would give it away.
        let symbol = MenuBarIcon.current.symbol
        var title = ""
        var tooltip = ""
        if length != .off, assistant.hasContent || !assistant.composerMessage.isEmpty {
            let notice = assistant.composerMessage.isEmpty ? assistant.errorMessage : assistant.composerMessage
            if assistant.profile == .quiz {
                title = assistant.quizResults.menuTitle(budget: length.widthBudget, notice: !notice.isEmpty)
            } else {
                let reply = assistant.menuBarReply
                let status = assistant.replies.first(where: { $0.isMeetingStatus })?.text ?? assistant.meetingNotice
                let answer = reply.map { Markdown.preview(assistant.menuBarPrefersTranslation && !$0.translation.isEmpty ? $0.translation : $0.text) } ?? status
                title = MenuBarAnswerLength.statusTitle(answer: answer, pending: assistant.generating,
                    failed: !notice.isEmpty || assistant.replies.contains { !$0.errorMessage.isEmpty }, budget: length.widthBudget)
                // A whole solution would make a tooltip that covers the screen; the approach is enough.
                tooltip = notice.isEmpty ? reply.map { Markdown.preview($0.text) } ?? status : notice
            }
        }
        if button.title != title { button.title = title }
        let tip: String? = tooltip.isEmpty ? nil : tooltip
        if button.toolTip != tip { button.toolTip = tip }
        // While text is showing it stands alone (no icon next to it); the icon only
        // returns when there is nothing to say, so the status item never vanishes.
        let wanted = title.isEmpty ? symbol : ""
        if currentSymbol != wanted {
            currentSymbol = wanted
            if wanted.isEmpty {
                button.image = nil
            } else {
                let image = NSImage(systemSymbolName: wanted, accessibilityDescription: MenuBarIcon.current.title)
                image?.isTemplate = true
                button.image = image
            }
        }
        let spoken = assistant.profile == .quiz ? title : tooltip
        button.setAccessibilityLabel(title.isEmpty ? MenuBarIcon.current.title : spoken)
    }

    /// Measures the answer at full height; very long answers scroll inside the menu instead.
    private func resize() {
        let cap = max(240, ((item.button?.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) * 0.6)
        hosting.rootView = MenuBarAnswerView(assistant: assistant, scrollHeight: nil, actions: actions)
        let natural = hosting.fittingSize.height
        let scrolls = natural > cap
        if scrolls { hosting.rootView = MenuBarAnswerView(assistant: assistant, scrollHeight: cap, actions: actions) }
        let size = NSSize(width: Self.menuWidth, height: scrolls ? cap : natural)
        if hosting.frame.size != size { hosting.frame = NSRect(origin: .zero, size: size) }
    }

    // MARK: Settings submenu

    private func buildSettingsMenu() {
        let submenu = NSMenu()
        for length in MenuBarAnswerLength.allCases {
            let entry = NSMenuItem(title: lengthTitle(length), action: #selector(selectLength(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = length.rawValue
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        let translation = NSMenuItem(title: "优先显示中文翻译", action: #selector(toggleTranslation), keyEquivalent: "")
        translation.target = self
        submenu.addItem(translation)
        submenu.addItem(.separator())
        let header = NSMenuItem(title: "菜单栏图标", action: nil, keyEquivalent: "")
        header.isEnabled = false
        submenu.addItem(header)
        for icon in MenuBarIcon.allCases {
            let entry = NSMenuItem(title: icon.title, action: #selector(selectIcon(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = icon
            entry.image = NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil)
            submenu.addItem(entry)
        }
        settingsItem.submenu = submenu
        // Sits just above the settings entry of the existing status menu.
        let index = menu.items.firstIndex { $0.title.hasPrefix("设置") } ?? menu.items.count
        menu.insertItem(settingsItem, at: index)
    }

    private func lengthTitle(_ length: MenuBarAnswerLength) -> String {
        switch length {
        case .off: return "关闭（不显示回答）"
        case .iconOnly: return "仅图标（点开菜单查看）"
        case .short: return "短摘要"
        case .medium: return "中等摘要"
        case .long: return "长摘要"
        }
    }

    @objc private func selectLength(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let length = MenuBarAnswerLength(rawValue: raw) else { return }
        assistant.menuBarLength = length
    }

    @objc private func toggleTranslation() { assistant.menuBarPrefersTranslation.toggle() }

    @objc private func selectIcon(_ sender: NSMenuItem) {
        guard let icon = sender.representedObject as? MenuBarIcon else { return }
        UserDefaults.standard.set(icon.rawValue, forKey: MenuBarIcon.defaultsKey)
        refresh()
    }

    private func syncSettingsStates() {
        for entry in settingsItem.submenu?.items ?? [] {
            if let icon = entry.representedObject as? MenuBarIcon {
                entry.state = icon == MenuBarIcon.current ? .on : .off
            } else if let raw = entry.representedObject as? String {
                entry.state = raw == assistant.menuBarLength.rawValue ? .on : .off
            } else if entry.action == #selector(toggleTranslation) {
                entry.state = assistant.menuBarPrefersTranslation ? .on : .off
                entry.isEnabled = assistant.menuBarLength != .off
            }
        }
    }

    // MARK: NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        syncSettingsStates()
        refresh()
        if !answerItem.isHidden { resize() }
    }

    func menuDidClose(_ menu: NSMenu) { menuOpen = false }
}

/// Applies the window sharing type as soon as the menu creates its window.
final class CaptureAwareHostingView<Content: View>: NSHostingView<Content> {
    var sharingType: NSWindow.SharingType = .none {
        didSet { window?.sharingType = sharingType }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.sharingType = sharingType
    }
}

/// The answer card shown at the top of the status menu.
struct MenuBarAnswerView: View {
    struct Actions {
        var copy: (String) -> Void = { _ in }
        var regenerate: () -> Void = {}
        var open: () -> Void = {}
        var clear: () -> Void = {}
    }
    @ObservedObject var assistant: AnswerAssistant
    let scrollHeight: CGFloat?
    let actions: Actions

    var body: some View {
        Group {
            if let scrollHeight {
                ScrollView { content }.frame(height: scrollHeight)
            } else {
                content
            }
        }
        .frame(width: MenuBarAnswerController.menuWidth, alignment: .leading)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !assistant.composerMessage.isEmpty { Text(assistant.composerMessage).font(.caption).foregroundStyle(.orange) }
            if let question = assistant.question {
                Text(question.text.isEmpty ? "（\(question.images.count) 张图片）" : "问：\(question.text)")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
            }
            if !assistant.errorMessage.isEmpty {
                Label(assistant.errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !assistant.meetingNotice.isEmpty { Text(assistant.meetingNotice).foregroundStyle(.secondary) }
            let primary = assistant.menuBarReply?.model
            ForEach(assistant.profile == .quiz ? assistant.quizResults.replies : assistant.replies) { reply in
                replyBlock(reply, primary: reply.model == primary || assistant.replies.count == 1)
            }
            footer
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(width: MenuBarAnswerController.menuWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
            Text("AI 回答").font(.system(size: 12, weight: .semibold))
            Text("\(assistant.mode.title) · \(assistant.thinkingSummary)")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
            Spacer(minLength: 4)
            if assistant.generating { ProgressView().controlSize(.mini) }
        }
    }

    private func answerText(_ text: String, size: Double, finished: Bool, dim: Bool = false) -> some View {
        let parts = AnswerPrompt.parts(of: text)
        return VStack(alignment: .leading, spacing: size * 0.8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if part.isCode { CodeText(code: part.text, language: part.language ?? "", size: size - 1.5, selectable: false) }
                else { MarkdownText(prose: part.text, size: size, lineSpacing: 2 / size, finished: finished || index < parts.count - 1, selectable: false, dim: dim) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func replyBlock(_ reply: ModelReply, primary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(reply.effectiveTitle).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                Text(reply.model.thinkingLabel(reply.thinking)).font(.system(size: 10)).foregroundStyle(.tertiary)
                if let seconds = reply.finishedSeconds ?? reply.firstTokenSeconds {
                    Text(String(format: "%.1fs", seconds)).font(.system(size: 10)).foregroundStyle(.tertiary).monospacedDigit()
                }
                Spacer(minLength: 4)
                if !reply.text.isEmpty && !reply.isMeetingStatus {
                    Button { actions.copy(reply.text) } label: { Image(systemName: "doc.on.doc").font(.system(size: 11)) }
                        .buttonStyle(.borderless).help("复制回答并关闭菜单")
                }
            }
            if !reply.errorMessage.isEmpty {
                Button("重试这条") { assistant.retryModel(reply.model) }.buttonStyle(.borderless).font(.caption)
                Text(reply.errorMessage).font(.system(size: 11.5)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if reply.text.isEmpty {
                Text(assistant.phase(for: reply)).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if !reply.text.isEmpty {
                if primary { answerText(reply.text, size: 13, finished: !reply.generating || !reply.translation.isEmpty) }
                else {
                    Text(Markdown.preview(reply.text)).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(3).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
                if primary && !reply.translation.isEmpty {
                    answerText(reply.translation, size: 12, finished: !reply.generating, dim: true).padding(.top, 2)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(primary ? 0.06 : 0.03)))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button { actions.regenerate() } label: { Label("重新生成", systemImage: "arrow.clockwise") }
            Button { actions.open() } label: { Label("显示窗口", systemImage: "macwindow") }
            Spacer()
            Button { actions.clear() } label: { Label("清除", systemImage: "xmark") }
        }
        .buttonStyle(.borderless).font(.system(size: 11.5)).labelStyle(.titleAndIcon)
    }
}
