import AppKit
import SwiftUI
import Carbon
import UniformTypeIdentifiers

final class SubtitlePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct FontSizeControl: View {
    let title:String
    @Binding var size:Double
    var body: some View {
        LabeledContent(title) {
            HStack(spacing:8) {
                Slider(value:Binding(get:{ size },set:{ size = $0.rounded() }),in:8...72).accessibilityLabel(title)
                Text("\(Int(size.rounded())) pt").monospacedDigit().foregroundStyle(.secondary).frame(width:44,alignment:.trailing)
                Stepper(title,value:$size,in:8...72,step:1).labelsHidden()
            }
        }
    }
}

/// Small secondary explanation under a settings section; wraps instead of widening the window.
struct SettingsNote: View {
    let text:String
    init(_ text:String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
}

/// Use the settings page's scroll view for both reading and editing long prompts.
struct PromptEditor: NSViewRepresentable {
    @Binding var text: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
            // Reveal the insertion point after SwiftUI has expanded the editor.
            DispatchQueue.main.async { [weak view] in
                guard let view, view.window?.firstResponder === view else { return }
                view.scrollRangeToVisible(view.selectedRange())
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView()
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 13)
        view.textColor = .labelColor
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.text = $text
        if view.string != text && !view.hasMarkedText() { view.string = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let height = view.height(fitting: width) else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// Settings window: one tab per topic, each a grouped form that follows the window width.
struct PreferencesView: View {
    @ObservedObject var model:AppModel
    var body: some View {
        TabView {
            GeneralSettings(model:model).tabItem { Label("通用",systemImage:"gearshape") }
            CaptionSettings(model:model).tabItem { Label("字幕",systemImage:"captions.bubble") }
            AssistantSettings(assistant:model.assistant).tabItem { Label("AI 回答",systemImage:"sparkles") }
            KnowledgeSettings(assistant:model.assistant).tabItem { Label("参考资料",systemImage:"doc.text") }
            PromptPreferences(assistant:model.assistant).tabItem { Label("Prompt",systemImage:"text.bubble") }
            QuizSettings(capture:model.quickCapture,assistant:model.assistant).tabItem { Label("问答与截图",systemImage:"checklist") }
        }
        .padding(.top,6)
        .frame(minWidth:600,idealWidth:660,minHeight:520,idealHeight:680)
    }
}

struct GeneralSettings: View {
    @ObservedObject var model:AppModel
    @AppStorage(MenuBarIcon.defaultsKey) private var menuBarIcon = MenuBarIcon.fallback.rawValue
    private var modeNote: String {
        switch model.appMode {
        case "meeting": return "同时识别系统音频（对方）和麦克风（我）并标注说话人，可随时让 AI 生成回答。不戴耳机也可以：扬声器回声会被自动静音。"
        case "quiz": return "不采集音频，窗口只剩答案区和一条输入栏。输入题目或截图后只返回最终答案；切回其他模式自动恢复布局，进入前若在转录会自动继续。"
        default: return "只识别一路音频（麦克风或系统音频），显示双语字幕。"
        }
    }
    var body: some View {
        Form {
            Section {
                HStack(spacing:14) {
                    Image(nsImage:NSApp.applicationIconImage).resizable().scaledToFit().frame(width:44,height:44)
                        .accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:2) {
                        HStack(alignment:.firstTextBaseline,spacing:8) {
                            Text("雪笺").font(.system(size:20,weight:.semibold))
                            Text("XueScribe").font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                        }
                        Text("Turn speech into text, quietly.").font(.system(size:12)).foregroundStyle(.secondary)
                        Text("作者 · 吕宣谊　微信 · yukiyah").font(.system(size:11)).foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical,2)
            }
            Section {
                Picker("模式",selection:Binding(get:{ model.appMode },set:{ model.selectAppMode($0) })) {
                    Text("转录").tag("transcription")
                    Text("会议").tag("meeting")
                    Text("问答（极简）").tag("quiz")
                }
                .pickerStyle(.segmented)
                .disabled(model.busy || model.switchingSource || model.stopping)
            } footer: { SettingsNote(modeNote) }
            Section {
                LabeledContent("背景不透明度") {
                    HStack(spacing:8) {
                        Slider(value:$model.opacity,in:0...1)
                        Text("\(Int(model.opacity*100))%").monospacedDigit().foregroundStyle(.secondary).frame(width:40,alignment:.trailing)
                    }
                }
                Toggle("低透明度时隐蔽控件",isOn:$model.stealthChrome)
                Picker("外观",selection:$model.appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                Toggle("始终置顶",isOn:$model.onTop)
                Toggle("点击穿透（从菜单栏关闭）",isOn:$model.clickThrough)
                Toggle("屏幕共享 / 截屏时隐藏窗口",isOn:$model.hideFromCapture)
                Picker("菜单栏图标",selection:$menuBarIcon) {
                    ForEach(MenuBarIcon.allCases) { icon in Label(icon.title,systemImage:icon.symbol).tag(icon.rawValue) }
                }
            } header: { Text("窗口") } footer: {
                SettingsNote("不透明度低于 \(Int(AppModel.stealthOpacityThreshold*100))% 时，按钮等控件去色并隐藏，鼠标靠近才逐渐浮现。共享隐藏使用 macOS 的窗口捕获排除，是否生效取决于会议软件；最稳妥的是只共享某个窗口。")
            }
            Section {
                LabeledContent("显示 / 隐藏窗口",value:"⌥⌘S")
                LabeledContent("会议 · 根据当前转录回答",value:"⌥⌘A")
                if !model.answerHotKeyMessage.isEmpty { SettingsNote(model.answerHotKeyMessage) }
                LabeledContent("截图提问 · 追加 · 清空",value:"⌥1 · ⌥2 · ⌥3")
            } header: { Text("快捷键") } footer: { SettingsNote("截图快捷键在「问答与截图」中设置。拖动窗口空白处移动，拖动边缘缩放。") }
        }
        .formStyle(.grouped)
    }
}

struct CaptionSettings: View {
    @ObservedObject var model:AppModel
    private var providerNote: String {
        switch model.provider {
        case .local: return "英文识别与中文翻译均在本机处理。"
        case .bilingual: return "中英文混合识别与翻译均在本机处理；英文句子译为中文，中文句子直接显示。"
        case .assemblyAI: return "音频实时发送至 AssemblyAI；中文仍由本机 Hy-MT3 翻译。"
        }
    }
    var body: some View {
        Form {
            Section {
                Picker("显示模式",selection:$model.displayMode) { Text("单句字幕").tag("single"); Text("长段转录与翻译").tag("history") }
                if model.displayMode == "history" {
                    Picker("窗口保留记录",selection:$model.historyLimit) { Text("50 段").tag(50); Text("100 段").tag(100); Text("300 段").tag(300); Text("1000 段").tag(1000) }
                }
                FontSizeControl(title:"中文字号",size:$model.fontSize)
                FontSizeControl(title:"英文字号",size:$model.englishFontSize)
                Toggle("显示识别原文（含实时字幕）",isOn:$model.showEnglish)
                Toggle("显示简体中文",isOn:$model.showChinese)
                if model.meetingMode {
                    FontSizeControl(title:"AI 回答字号",size:$model.answerFontSize)
                    Toggle("显示 AI 回答面板",isOn:$model.showAssistantPane)
                }
            } header: { Text("显示") } footer: {
                if model.displayMode == "history" { SettingsNote("上滚暂停跟随，可回看英中记录；完整记录始终保存。") }
            }
            Section {
                Picker("识别服务",selection:Binding(get:{ model.provider },set:{ model.selectProvider($0) })) {
                    ForEach(ASRProviderKind.allCases) { kind in Text(kind.title).tag(kind) }
                }.disabled(model.busy || model.switchingSource || model.stopping)
                if model.appMode == "transcription" {
                    Picker("音频来源",selection:Binding(get:{ model.source },set:{ model.selectSource($0) })) {
                        Text("麦克风").tag("microphone"); Text("Mac 系统音频").tag("system")
                    }.disabled(model.busy || model.switchingSource || model.stopping)
                }
                if model.meetingMode || model.source == "microphone" {
                    MicrophonePicker(model: model)
                }
                LabeledContent("本地模型") {
                    Label(model.modelsReady ? "已下载并通过校验" : "首次开始时自动下载 \(ModelStore.summary(for:model.provider))",
                          systemImage:model.modelsReady ? "checkmark.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(model.modelsReady ? Color.green : Color.secondary)
                }
                if let progress = model.modelDownloadProgress {
                    ProgressView(value:progress) { Text(model.modelDownloadStatus).font(.caption) }
                }
                if model.provider == .assemblyAI || model.hasAssemblyAIKey {
                    LabeledContent("AssemblyAI Key") {
                        HStack {
                            SecureField(model.hasAssemblyAIKey ? "已保存；输入新 Key 可替换" : "粘贴 API Key",text:$model.assemblyAIKeyDraft)
                                .textFieldStyle(.roundedBorder).labelsHidden()
                            Button("保存") {
                                do { try model.saveAssemblyAIKey(model.assemblyAIKeyDraft) }
                                catch { model.assemblyAIKeyMessage = error.localizedDescription }
                            }.disabled(model.assemblyAIKeyDraft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                            if model.hasAssemblyAIKey {
                                Button("删除",role:.destructive) {
                                    do { try model.deleteAssemblyAIKey() }
                                    catch { model.assemblyAIKeyMessage = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
            } header: { Text("语音识别") } footer: {
                SettingsNote(providerNote + (model.assemblyAIKeyMessage.isEmpty ? "" : " " + model.assemblyAIKeyMessage) + " 模型保存在 Application Support/XueScribe/Models，删除后下次开始时重新下载。")
            }
            Section {
                TextEditor(text:$model.glossary)
                    .font(.system(size:12,design:.monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight:120,maxHeight:200)
                    .padding(6)
                    .background(.quaternary.opacity(0.6),in:RoundedRectangle(cornerRadius:6))
            } header: { Text("课程术语表") } footer: { SettingsNote("每行：English = 中文。只有当前英文里出现的术语才会发送给本地翻译模型。") }
            Section {
                HStack {
                    Button("打开双语记录") { model.openTranscripts() }
                    Button("测试示例音频") { model.start(sampleSeconds:24) }.disabled(model.running || model.busy || model.quizMode)
                    Spacer()
                    Button(model.running || model.busy ? "停止" : "开始字幕") { model.toggle() }
                        .buttonStyle(.borderedProminent).disabled(model.quizMode)
                }
            } footer: { SettingsNote("系统音频开始时请选择屏幕并确认共享；只处理音频，不保存画面。") }
        }
        .formStyle(.grouped)
    }
}

struct AssistantSettings: View {
    @ObservedObject var assistant: AnswerAssistant
    var body: some View {
        Form {
            Section {
                Picker("调用方式",selection:$assistant.backend) {
                    ForEach(GeminiBackend.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                if assistant.backend == .studio {
                    LabeledContent("API Key") {
                        HStack {
                            SecureField(assistant.hasKey ? "已保存；输入新 Key 可替换" : "粘贴 Gemini API Key",text:$assistant.keyDraft)
                                .textFieldStyle(.roundedBorder).labelsHidden()
                            Button("保存") { assistant.saveKey() }
                                .disabled(assistant.keyDraft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                            if assistant.hasKey { Button("删除",role:.destructive) { assistant.deleteKey() } }
                        }
                    }
                } else {
                    LabeledContent("GCP 项目") {
                        TextField(assistant.detectedProject.isEmpty ? "留空则使用 gcloud 当前项目" : "留空则使用：\(assistant.detectedProject)",text:$assistant.project)
                            .textFieldStyle(.roundedBorder).labelsHidden()
                    }
                }
                HStack(alignment:.top) {
                    if !assistant.connectionStatus.isEmpty {
                        Text(assistant.connectionStatus).font(.caption)
                            .foregroundStyle(assistant.connectionStatus.hasPrefix("✗") ? Color.red : Color.secondary)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    Spacer()
                    Button("测试连接") { assistant.testConnection() }
                        .disabled(assistant.testingConnection || (assistant.backend == .studio && !assistant.hasKey))
                }
            } header: { Text("连接") } footer: {
                SettingsNote(assistant.backend == .studio
                    ? (assistant.keyMessage.isEmpty ? "费用从 AI Studio Key 所在账号扣除。Key 保存在仅当前账户可读的本机文件中。" : assistant.keyMessage)
                    : "计入 GCP 项目的结算账号（可用教育额度），使用终端里 gcloud auth login 登录的账号。")
            }
            Section {
                ForEach(AnswerModel.allCases) { item in
                    HStack(spacing:12) {
                        Toggle(isOn:Binding(get:{ assistant.isSelected(item) },set:{ assistant.setModel(item,enabled:$0) })) {
                            VStack(alignment:.leading,spacing:1) {
                                Text(item.title)
                                Text(item.speedNote).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled((assistant.isSelected(item) && assistant.selectedModels.count == 1)
                                  || (item.isPartner && assistant.backend == .studio))
                        .help(item.isPartner && assistant.backend == .studio ? "DeepSeek 只能通过 Vertex AI 调用" : "")
                        Spacer(minLength:8)
                        Picker("思考强度",selection:Binding(get:{ assistant.thinking(for:item) },set:{ assistant.setThinking($0,for:item) })) {
                            ForEach(item.supportedThinking) { Text(item.thinkingTitle($0)).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                        .help("思考强度会影响等待时间，复杂问题可尝试提高一档")
                    }
                }
                if assistant.selectedModels.contains(where:\.isDeepReasoning) {
                    Toggle("Helium / Neon 繁忙时自动改用 3.8 Flash",isOn:$assistant.flashFallback)
                }
            } header: { Text("回答模型") } footer: {
                SettingsNote("可多选并行回答。实时会议可先用低思考，复杂问题再提高强度。Helium 和 3.5 系列支持极简。Flash 系列支持资料预读缓存。DeepSeek 走 Vertex 的第三方模型服务（用 GCP 项目结算），官方 API 方式下不可选；它能看截图，参考资料会在本机转成文字后发送（音视频跳过）；关掉思考更快但容易答错。")
            }
            Section {
                Picker("默认回答长度",selection:$assistant.mode) {
                    ForEach(AnswerMode.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                Picker("菜单栏显示回答",selection:$assistant.menuBarLength) {
                    ForEach(MenuBarAnswerLength.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                if assistant.menuBarLength != .off {
                    Toggle("菜单栏摘要优先显示中文翻译",isOn:$assistant.menuBarPrefersTranslation)
                }
            } header: { Text("回答显示") } footer: {
                SettingsNote("回答会实时显示在菜单栏的雪笺图标旁，点击图标可查看完整回答、复制或重新生成。英文回答会附简体中文翻译。")
            }
        }
        .formStyle(.grouped)
    }
}

struct PromptPreferences: View {
    @ObservedObject var assistant: AnswerAssistant
    private final class Selection: ObservableObject {
        @Published var group = PromptField.Group.meeting
        @Published var confirmingReset = false
    }
    @StateObject private var selection = Selection()
    private var group: PromptField.Group { selection.group }

    private var note: String {
        switch group {
        case .meeting: return "基础指令和自定义偏好用于所有会议回答。Short 与 Detailed 二选一。算法题规则在发送截图、文字或对方提到写代码时附加。需要单独显示译文时，请保留【中文翻译】。"
        case .live: return "点击「AI 回答」时根据提问语言附加对应提示。语种不明确时沿用基础指令。转录标签也用于手动提问附带的对话。"
        case .manual: return "手动提问沿用会议基础指令、长度设置和算法题规则。问题、图片和引用内容会自动带入。"
        case .quiz: return "仅用于问答模式。题目和截图会自动带入。菜单栏适合显示简短答案。"
        case .translation: return "仅用于本地字幕翻译。术语表在「字幕」中编辑，匹配时才附加术语。"
        case .documents: return "文件名和正文会自动带入。修改资料提示后会更新资料缓存。"
        case .connection: return "仅在「AI 回答」中测试连接时发送。建议让模型只回复一个词。"
        }
    }

    private func editor(_ field: PromptField) -> some View {
        let definition = field.definition
        let text = Binding(get: { assistant.prompts[field] }, set: { assistant.prompts[field] = $0 })
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(definition.title).fontWeight(.medium)
                Spacer()
                if text.wrappedValue != definition.text {
                    Button("恢复默认") { text.wrappedValue = definition.text }
                        .buttonStyle(.link).controlSize(.small)
                }
            }
            PromptEditor(text:text)
                .accessibilityLabel(definition.title)
                .padding(6)
                .background(.quaternary.opacity(0.6),in:RoundedRectangle(cornerRadius:6))
            if text.wrappedValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                if field == .custom {
                    SettingsNote("可选。填写你的角色、课程背景或表达偏好。")
                } else {
                    SettingsNote(field.required ? "留空时使用默认指令。" : "已停用这条提示。")
                }
            }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Picker("场景",selection:$selection.group) {
                ForEach(PromptField.Group.allCases,id:\.self) { item in Text(item.rawValue).tag(item) }
            }
            .labelsHidden().pickerStyle(.segmented)
            .padding(.horizontal,20).padding(.top,12)
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal,22)
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    ForEach(PromptField.allCases.filter { $0.definition.group == group },id:\.self) { field in
                        editor(field)
                    }
                }.padding(.horizontal,20).padding(.vertical,8)
            }.id(group)
            HStack {
                Text("修改自动保存，下次请求生效。").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("全部恢复默认…") { selection.confirmingReset = true }
                    .disabled(assistant.prompts == PromptSettings())
                    .confirmationDialog("恢复所有 Prompt 的默认值？",isPresented:$selection.confirmingReset) {
                        Button("全部恢复默认",role:.destructive) { assistant.prompts = PromptSettings() }
                        Button("取消",role:.cancel) {}
                    } message: {
                        Text("所有场景的修改和自定义偏好都会清除。参考资料和术语表会保留。")
                    }
            }.padding(.horizontal,20).padding(.bottom,14)
        }
    }
}

struct KnowledgeSettings: View {
    @ObservedObject var assistant: AnswerAssistant
    var body: some View {
        Form {
            Section {
                if assistant.documents.isEmpty {
                    Text("尚未添加参考资料").foregroundStyle(.secondary)
                }
                ForEach(assistant.documents) { document in
                    HStack(spacing:10) {
                        Image(systemName:document.symbol).foregroundStyle(.secondary).frame(width:18)
                        VStack(alignment:.leading,spacing:1) {
                            Text(document.name).lineLimit(1).truncationMode(.middle)
                            Text(assistant.status(of:document)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { NSWorkspace.shared.open(assistant.localURL(document)) } label: { Image(systemName:"eye") }
                            .buttonStyle(.borderless).help("查看")
                        Button(role:.destructive) { assistant.remove(document) } label: { Image(systemName:"trash") }
                            .buttonStyle(.borderless).help("删除")
                    }
                }
                if !assistant.libraryMessage.isEmpty {
                    HStack {
                        Text(assistant.libraryMessage).font(.caption).foregroundStyle(Color.red)
                        Spacer()
                        Button("添加文件…") { chooseFiles() }.controlSize(.small)
                    }
                }
                if !assistant.cacheStatus.isEmpty {
                    Label(assistant.cacheStatus,systemImage:assistant.cacheStatus.contains("已预读") ? "bolt.fill" : "info.circle")
                        .font(.caption).foregroundStyle(assistant.cacheStatus.contains("失败") ? Color.orange : Color.secondary)
                }
            } header: {
                HStack {
                    Text("参考资料 · \(assistant.documents.count) 个")
                    Spacer()
                    Button("添加文件…") { chooseFiles() }.controlSize(.small)
                }
            } footer: {
                SettingsNote("支持 PDF、Office、Markdown、代码、图片和音视频。旧版 .xls 请先转存为 .xlsx。Office 和 Markdown 等在本机转换。官方 API 对原生文件使用上传引用；Vertex 内联文件合计上限 18 MB。")
            }
        }
        .formStyle(.grouped)
    }
    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = KnowledgeFormat.openPanelTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { assistant.add(panel.urls) }
    }
}

struct QuizSettings: View {
    @ObservedObject var capture: QuickCapture
    @ObservedObject var assistant: AnswerAssistant
    var body: some View {
        Form {
            Section {
                Toggle("启用（会议模式与问答模式下生效）",isOn:$capture.enabled)
                LabeledContent("⌥1",value:"截屏并立即提问（连同队列中的截图）")
                LabeledContent("⌥2",value:"截屏加入队列，不提问")
                LabeledContent("⌥3",value:"清空答案与截图队列")
                if !capture.hotKeyMessage.isEmpty {
                    Text(capture.hotKeyMessage).font(.caption).foregroundStyle(Color.orange)
                }
            } header: { Text("截图快捷键") } footer: {
                SettingsNote("截图在内存中完成：不抢焦点、不改剪贴板、不写入磁盘；队列最多 \(AnswerAssistant.maxAttachments) 张。首次使用需在「系统设置 › 隐私与安全性 › 屏幕与系统录音」中允许雪笺。")
            }
            Section {
                Picker("区域",selection:$capture.mode) {
                    ForEach(QuickCapture.Mode.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                if capture.mode == .frontWindow {
                    Toggle("浏览器裁去顶部标签栏和地址栏",isOn:$capture.cropsBrowserBar)
                    if capture.cropsBrowserBar {
                        LabeledContent("裁去高度") {
                            HStack(spacing:8) {
                                Slider(value:Binding(get:{ capture.browserTopInset },set:{ capture.browserTopInset = ($0/2).rounded()*2 }),in:0...200)
                                Text("\(Int(capture.browserTopInset)) 点").monospacedDigit().foregroundStyle(.secondary).frame(width:48,alignment:.trailing)
                            }
                        }
                    }
                } else {
                    LabeledContent("预设区域",value:capture.regionSummary)
                    HStack {
                        Spacer()
                        if capture.region != nil { Button("清除",role:.destructive) { capture.forgetRegion() } }
                        Button(capture.region == nil ? "框选区域…" : "重新框选…") { capture.pickRegion() }
                    }
                }
            } header: { Text("截取区域") } footer: {
                SettingsNote(capture.mode == .frontWindow
                    ? "截取前台窗口本身，被遮挡的部分也能截全。Chrome / Edge 顶部约 80–90 点，开书签栏再加约 28；Safari 约 50–90 点。"
                    : "框选一次后固定截取该区域；雪笺自己的窗口不会被截进去，可以直接盖在题目上方。")
            }
            Section {
                LabeledContent("答案从左到右", value: assistant.selectedModels.reversed().map(\.shortTitle).joined(separator: " → "))
            } footer: {
                SettingsNote("每题开始时固定顺序，首选模型在最左边。全部答完且一致时只显示一个答案。… 表示等待，! 表示失败，答案右上角的 ′ 表示由 3.8 Flash 代答。")
            }
            Section {
                Toggle("附带参考资料（会变慢）",isOn:$assistant.quizUsesDocuments)
            } header: { Text("问答上下文") } footer: {
                SettingsNote("问答不带会议转录。可在「Prompt › 问答」中修改回答规则。")
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate {
    lazy var model = AppModel()
    var panel:SubtitlePanel!
    var settings:NSWindow?
    var item:NSStatusItem!
    /// Status-menu mode entries; quiz mode has no toolbar, so this is where modes switch.
    private var modeItems:[(mode:String,item:NSMenuItem)] = []
    var menuBarAnswer:MenuBarAnswerController?
    var hotKey:EventHotKeyRef?
    private var answerHotKey: EventHotKeyRef?
    private var wantsAnswerHotKey = false
    /// ⌥1 send · ⌥2 queue · ⌥3 clear; registered only while capture hotkeys are active.
    var captureHotKeys:[EventHotKeyRef] = []
    var handler:EventHandlerRef?
    var terminationSignals:[DispatchSourceSignal] = []
    private var preZoomFrame: NSRect?
    /// Quiz mode keeps its own compact frame, so switching modes restores each layout.
    private var layoutIsQuiz = false
    private var frameName: String { layoutIsQuiz ? "XueScribe.Quiz" : "XueScribe.Subtitles" }
    func applicationDidFinishLaunching(_ notification:Notification) {
        if CommandLine.arguments.contains("--mic-selftest") { runMicrophoneSelfTest(); return }
        if CommandLine.arguments.contains("--capture-selftest") { runCaptureSelfTest(); return }
        if let i = CommandLine.arguments.firstIndex(of:"--settings-snapshot"), i+1 < CommandLine.arguments.count {
            renderSettingsSnapshots(to:URL(fileURLWithPath:CommandLine.arguments[i+1])); return
        }
        migrateLegacyPreferences()
        CaptureShield.enabled = model.hideFromCapture
        CaptureShield.install()
        let model = self.model
        NSApp.setActivationPolicy(.accessory)
        // A normal key-capable borderless panel lets selected SwiftUI text receive
        // standard keyboard commands such as Command-C.
        panel = SubtitlePanel(contentRect:NSRect(x:160,y:120,width:980,height:580),styleMask:[.borderless,.resizable],backing:.buffered,defer:false)
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        panel.acceptsMouseMovedEvents = true; panel.isMovableByWindowBackground = false; panel.hidesOnDeactivate = false; panel.isFloatingPanel = true
        panel.level = .floating; panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.minSize = NSSize(width:Workspace.minWindowWidth,height:Workspace.minHeightWithAnswer); panel.delegate = self
        panel.contentView = NSHostingView(rootView:WorkspaceView(model:model))
        if !panel.setFrameUsingName("XueScribe.Subtitles"), !panel.setFrameUsingName("LumaCaption.Subtitles") { panel.center(); if let screen = panel.screen { var f = panel.frame; f.origin.y = screen.visibleFrame.minY+70; panel.setFrame(f,display:false) } }
        if !NSScreen.screens.contains(where:{$0.visibleFrame.intersects(panel.frame)}) { panel.center() }
        panel.setFrameAutosaveName("XueScribe.Subtitles")
        model.windowChange = { [weak self] in self?.updatePanel() }
        model.showSettings = { [weak self] in self?.openSettings() }
        model.hideWindow = { [weak self] in self?.panel.orderOut(nil) }
        model.toggleZoom = { [weak self] in self?.toggleZoom() }
        model.quitApp = { [weak self] in self?.quit() }
        updatePanel()
        if !CommandLine.arguments.contains("--headless") { panel.orderFrontRegardless() }
        item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName:MenuBarIcon.current.symbol,accessibilityDescription:MenuBarIcon.current.title)
        let menu = NSMenu()
        add(menu,"显示 / 隐藏窗口  ⌥⌘S",#selector(togglePanel))
        let modeRoot = NSMenuItem(title:"模式",action:nil,keyEquivalent:"")
        let modeMenu = NSMenu()
        for (mode,title) in [("transcription","转录"),("meeting","会议"),("quiz","问答（极简）")] {
            let entry = NSMenuItem(title:title,action:#selector(selectModeFromMenu(_:)),keyEquivalent:"")
            entry.target = self; entry.representedObject = mode
            modeMenu.addItem(entry); modeItems.append((mode,entry))
        }
        modeRoot.submenu = modeMenu
        menu.addItem(modeRoot)
        for entry in modeItems { entry.item.state = entry.mode == model.appMode ? .on : .off }
        add(menu,"开始 / 停止字幕",#selector(toggleRecording))
        add(menu,"AI 回答",#selector(generateAnswer))
        add(menu,"框选截图区域…",#selector(pickCaptureRegion))
        add(menu,"设置与术语表…",#selector(openSettings))
        add(menu,"切换点击穿透",#selector(toggleThrough))
        add(menu,"打开双语记录",#selector(openTranscripts))
        menu.addItem(.separator()); add(menu,"关于雪笺",#selector(showAbout)); add(menu,"退出雪笺",#selector(quit),key:"q")
        item.menu = menu
        menuBarAnswer = MenuBarAnswerController(item:item,menu:menu,assistant:model.assistant)
        menuBarAnswer?.showWindow = { [weak self] in
            guard let self else { return }
            self.panel.orderFrontRegardless()
            if self.model.meetingMode { self.model.showAssistantPane = true }
        }
        menuBarAnswer?.apply(hideFromCapture:model.hideFromCapture)
        if CommandLine.arguments.contains("--headless") { NSStatusBar.system.removeStatusItem(item) }
        let appMenu = NSMenu(); let root = NSMenuItem(); appMenu.addItem(root)
        let submenu = NSMenu(); root.submenu = submenu
        add(submenu,"关于雪笺",#selector(showAbout)); submenu.addItem(.separator())
        add(submenu,"设置…",#selector(openSettings),key:",")
        add(submenu,"退出雪笺",#selector(quit),key:"q")
        // Text fields only receive ⌘ shortcuts through main-menu items, so every
        // standard edit command needs one; nil targets reach the focused field.
        let editRoot = NSMenuItem(title:"编辑",action:nil,keyEquivalent:"")
        let editMenu = NSMenu(title:"编辑")
        let editItems: [(String,Selector,String,NSEvent.ModifierFlags)] = [
            ("撤销",Selector(("undo:")),"z",[.command]),
            ("重做",Selector(("redo:")),"z",[.command,.shift]),
            ("",Selector(("separator")),"",[]),
            ("剪切",#selector(NSText.cut(_:)),"x",[.command]),
            ("复制",#selector(NSText.copy(_:)),"c",[.command]),
            ("粘贴",#selector(NSText.paste(_:)),"v",[.command]),
            ("粘贴并匹配样式",#selector(NSTextView.pasteAsPlainText(_:)),"v",[.command,.option,.shift]),
            ("删除",#selector(NSText.delete(_:)),"",[]),
            ("全选",#selector(NSText.selectAll(_:)),"a",[.command]),
        ]
        for (title,action,key,modifiers) in editItems {
            if title.isEmpty { editMenu.addItem(.separator()); continue }
            let entry = NSMenuItem(title:title,action:action,keyEquivalent:key)
            entry.keyEquivalentModifierMask = modifiers; entry.target = nil
            editMenu.addItem(entry)
        }
        editRoot.submenu = editMenu; appMenu.addItem(editRoot)
        NSApp.mainMenu = appMenu
        var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _,event,userData in
            guard let userData else { return noErr }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            var pressed = EventHotKeyID()
            GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&pressed)
            let id = pressed.id
            Task { @MainActor in delegate.hotKeyPressed(id) }; return noErr
        },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&handler)
        let result = CommandLine.arguments.contains("--headless") ? noErr : RegisterEventHotKey(UInt32(kVK_ANSI_S),UInt32(cmdKey | optionKey),EventHotKeyID(signature:0x4C554D41,id:1),GetApplicationEventTarget(),0,&hotKey)
        if result != noErr { model.status = "全局快捷键注册失败，请使用菜单栏显示字幕" }
        model.quickCapture.onHotKeysChange = { [weak self] in self?.updateCaptureHotKeys() }
        updateCaptureHotKeys()
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal:sig,queue:.main)
            source.setEventHandler { [weak self] in self?.quit() }; source.resume(); terminationSignals.append(source)
        }
        let args = CommandLine.arguments
        // --sample-file PATH plays mono f32le 16 kHz audio instead of the bundled English sample.
        let file = args.firstIndex(of:"--sample-file").flatMap { args.count > $0+1 ? URL(fileURLWithPath:args[$0+1]) : nil }
        let local = args.firstIndex(of:"--sample-local").flatMap { args.count > $0+1 ? URL(fileURLWithPath:args[$0+1]) : nil }
        if let index = args.firstIndex(of:"--sample-seconds"),args.count > index+1,let seconds = Double(args[index+1]) {
            model.start(sampleSeconds:seconds,sampleFile:file,sampleLocal:local)
        }
    }
    /// `--capture-selftest`: takes one in-memory screenshot of the front window (and of the
    /// preset region when one is saved), prints the sizes, then quits. Nothing is saved.
    func runCaptureSelfTest() {
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in
            let capture = QuickCapture()
            let front = ScreenGrabber.frontWindow()
            print("capture-selftest: front window \(front.map { "\($0.id) · \($0.bundleID ?? "?")" } ?? "none")")
            do {
                let image = try await ScreenGrabber.captureFrontWindow(browserTopInset: capture.cropsBrowserBar ? capture.browserTopInset : nil)
                let encoded = ImageImport.attachment(from: image, maxPixel: QuickCapture.maxPixel)
                print("capture-selftest: front ok · \(image.width)×\(image.height) px · jpeg \(encoded?.data.count ?? 0) bytes")
            } catch { print("capture-selftest: front failed · \(error.localizedDescription)") }
            if let region = capture.region {
                do {
                    let image = try await ScreenGrabber.capture(region: region)
                    print("capture-selftest: region ok · \(image.width)×\(image.height) px")
                } catch { print("capture-selftest: region failed · \(error.localizedDescription)") }
            }
            fflush(stdout)
            exit(0)
        }
    }
    /// `--mic-selftest`: starts the microphone for ~1.5 s, prints whether audio
    /// arrived, then quits. Nothing is recorded or saved.
    func runMicrophoneSelfTest() {
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in
            let audio = AudioCapture()
            let uid = UserDefaults.standard.string(forKey: Microphone.preference) ?? ""
            do {
                try await audio.startMicrophone(uid: uid)
                try await Task.sleep(nanoseconds: 1_500_000_000)
                let signal = audio.signal
                let result = signal.frames == 0 ? "no audio" : signal.peak > 0.000001 ? "ok" : "silent"
                print("mic-selftest: \(result) · \(audio.microphoneName) · frames=\(signal.frames) · peak=\(signal.peak)")
            } catch {
                print("mic-selftest: failed · \(error.localizedDescription)")
            }
            await audio.stop()
            fflush(stdout)
            exit(0)
        }
    }
    func migrateLegacyPreferences() {
        let defaults = UserDefaults.standard
        guard let legacy = defaults.persistentDomain(forName:"local.lumacaption.mac") else { return }
        let keys = ["displayMode","historyLimit","asrProvider","source","opacity","textTone","englishFontSize","fontSize","showEnglish","showChinese","glossary"]
        for key in keys where defaults.object(forKey:key) == nil {
            if let value = legacy[key] { defaults.set(value,forKey:key) }
        }
    }
    func add(_ menu:NSMenu,_ title:String,_ action:Selector,key:String = "") { let entry = NSMenuItem(title:title,action:action,keyEquivalent:key);entry.target = self;menu.addItem(entry) }
    func updatePanel() {
        panel.ignoresMouseEvents = model.clickThrough
        panel.level = model.onTop ? .floating : .normal
        let appearance: NSAppearance? = model.appearance == "light" ? NSAppearance(named:.aqua) : model.appearance == "dark" ? NSAppearance(named:.darkAqua) : nil
        panel.appearance = appearance; settings?.appearance = appearance
        // A shadow outlines the window's alpha shape; on a mostly see-through window that
        // outline is all that shows, as a dark rim. Only solid-looking windows get one.
        let wantsShadow = model.opacity >= 0.5
        if panel.hasShadow != wantsShadow { panel.hasShadow = wantsShadow; panel.invalidateShadow() }
        applyLayout()
        updateCaptureHotKeys()
        for entry in modeItems { entry.item.state = entry.mode == model.appMode ? .on : .off }
        // Narrow windows stack the panes; a frame below the minimum (e.g. saved by the old
        // subtitle strip) is enlarged in place with the top edge fixed.
        panel.minSize = model.quizMode
            ? NSSize(width:Workspace.quizMinWidth,height:Workspace.quizMinHeight)
            : NSSize(width:Workspace.minWindowWidth,height:model.assistantVisible ? Workspace.minHeightWithAnswer : Workspace.minHeightTranscriptOnly)
        var frame = panel.frame
        if frame.width < panel.minSize.width || frame.height < panel.minSize.height {
            let top = frame.maxY
            frame.size.width = max(frame.width,panel.minSize.width)
            frame.size.height = max(frame.height,panel.minSize.height)
            frame.origin.y = top - frame.height
            if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame { frame.origin.x = min(frame.origin.x,visible.maxX-frame.width); frame.origin.y = max(frame.origin.y,visible.minY) }
            panel.setFrame(frame,display:true)
        }
        // Native capture exclusion: the windows stay fully visible and interactive
        // locally. Whether a given screen-sharing app honors it is up to its capture path.
        let sharing: NSWindow.SharingType = model.hideFromCapture ? .none : .readOnly
        panel.sharingType = sharing
        settings?.sharingType = sharing
        ImagePreview.hideFromCapture = model.hideFromCapture
        CaptureShield.enabled = model.hideFromCapture
        menuBarAnswer?.apply(hideFromCapture:model.hideFromCapture)
    }
    @objc func togglePanel() { if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() } }
    func toggleZoom() {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let target = visible.insetBy(dx: 24, dy: 24)
        if let saved = preZoomFrame,
           abs(panel.frame.width - target.width) < 12,
           abs(panel.frame.height - target.height) < 12 {
            preZoomFrame = nil
            panel.setFrame(saved, display: true, animate: true)
        } else {
            preZoomFrame = panel.frame
            panel.setFrame(target, display: true, animate: true)
        }
    }
    @objc func toggleRecording() { model.toggle() }
    @objc func generateAnswer() {
        panel.orderFrontRegardless()
        if model.quizMode { if model.assistant.question != nil { model.assistant.regenerate() }; return }
        guard model.meetingMode else { model.status = "AI 回答只在会议模式和极简问答模式下可用，可在工具栏切换"; return }
        model.showAssistantPane = true; model.assistant.generate()
    }
    @objc func toggleThrough() { model.clickThrough.toggle() }
    @objc func pickCaptureRegion() { model.quickCapture.pickRegion() }
    @objc func selectModeFromMenu(_ sender:NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        model.selectAppMode(mode)
    }
    @objc func openTranscripts() { model.openTranscripts() }
    @objc func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options:[
            .applicationName:"雪笺",
            .credits:NSAttributedString(string:"作者：吕宣谊\n微信：yukiyah")
        ])
        NSApp.activate(ignoringOtherApps:true)
    }
    @objc func openSettings() {
        if settings == nil { settings = NSWindow(contentRect:NSRect(x:0,y:0,width:660,height:680),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false);settings!.contentMinSize = NSSize(width:600,height:520);settings!.title = "雪笺设置";settings!.isReleasedWhenClosed = false; settings!.level = NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue+1); settings!.contentView = NSHostingView(rootView:PreferencesView(model:model));settings!.center(); updatePanel() }
        settings!.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
    }
    /// Debug aid: renders every settings tab off-screen to PNG (own views only, no screen recording needed).
    private func renderSettingsSnapshots(to dir:URL) {
        try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let pages: [(String,AnyView)] = [
            ("1-general",AnyView(GeneralSettings(model:model))),
            ("2-caption",AnyView(CaptionSettings(model:model))),
            ("3-assistant",AnyView(AssistantSettings(assistant:model.assistant))),
            ("4-knowledge",AnyView(KnowledgeSettings(assistant:model.assistant))),
            ("5-quiz",AnyView(QuizSettings(capture:model.quickCapture,assistant:model.assistant))),
            ("6-prompts",AnyView(PromptPreferences(assistant:model.assistant))),
        ]
        var windows: [NSWindow] = []
        for (name,view) in pages {
            let window = NSWindow(contentRect:NSRect(x:-4000,y:0,width:660,height:1400),styleMask:[.titled],backing:.buffered,defer:false)
            window.contentView = NSHostingView(rootView:view.frame(width:660,height:1400))
            window.orderFrontRegardless(); windows.append(window)
            DispatchQueue.main.asyncAfter(deadline:.now()+1.5) {
                guard let content = window.contentView, let rep = content.bitmapImageRepForCachingDisplay(in:content.bounds) else { return }
                content.cacheDisplay(in:content.bounds,to:rep)
                try? rep.representation(using:.png,properties:[:])?.write(to:dir.appendingPathComponent(name+".png"))
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+2.5) { _ = windows; exit(0) }
    }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.busy || model.running || model.stopping else { return .terminateNow }
        Task {
            await model.stopForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification:Notification) { model.shutdown(); if let answerHotKey { UnregisterEventHotKey(answerHotKey) }; if let hotKey { UnregisterEventHotKey(hotKey) }; captureHotKeys.forEach { UnregisterEventHotKey($0) }; if let handler { RemoveEventHandler(handler) } }
    func hotKeyPressed(_ id:UInt32) {
        let assistant = model.assistant
        switch id {
        case 1: togglePanel()
        case 2:
            if model.meetingMode { model.showAssistantPane = true }
            model.quickCapture.sendNow(to:assistant)
        case 3: model.quickCapture.append(to:assistant)
        case 4: model.quickCapture.clear(assistant)
        case 5 where model.meetingMode:
            if !model.showAssistantPane { model.showAssistantPane = true }
            // Without a menu bar summary, a hidden window would leave the keystroke with no visible effect.
            if !panel.isVisible, assistant.menuBarLength.widthBudget == 0 { panel.orderFrontRegardless() }
            assistant.generate()
        default: break
        }
    }
    /// Carbon hotkeys are system-wide and swallow the keystroke, so ⌥1–⌥3 are only
    /// taken while they do something (meeting or quiz mode, feature switched on).
    func updateCaptureHotKeys() {
        let interactive = !CommandLine.arguments.contains("--headless")
        let meeting = interactive && model.meetingMode
        if wantsAnswerHotKey != meeting {
            wantsAnswerHotKey = meeting
            if let answerHotKey { UnregisterEventHotKey(answerHotKey); self.answerHotKey = nil }
            model.answerHotKeyMessage = ""
            if meeting {
                let result = RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(cmdKey | optionKey),
                    EventHotKeyID(signature: 0x4C554D41, id: 5), GetApplicationEventTarget(), 0, &answerHotKey)
                if result != noErr { model.answerHotKeyMessage = "⌥⌘A 已被占用，可用工具栏的「AI 回答」" }
            }
        }
        let wanted = model.captureHotKeysActive && interactive
        guard wanted != !captureHotKeys.isEmpty else { return }
        captureHotKeys.forEach { UnregisterEventHotKey($0) }
        captureHotKeys = []
        guard wanted else { model.quickCapture.hotKeyMessage = ""; return }
        var failed: [String] = []
        for (id,key,name) in [(UInt32(2),kVK_ANSI_1,"⌥1"),(3,kVK_ANSI_2,"⌥2"),(4,kVK_ANSI_3,"⌥3")] {
            var ref:EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key),UInt32(optionKey),EventHotKeyID(signature:0x4C554D41,id:id),GetApplicationEventTarget(),0,&ref)
            if status == noErr, let ref { captureHotKeys.append(ref) } else { failed.append(name) }
        }
        model.quickCapture.hotKeyMessage = failed.isEmpty ? "" : "\(failed.joined(separator:"、")) 已被其他应用占用，注册失败"
    }
    func windowDidMove(_ notification:Notification) { panel.saveFrame(usingName:frameName) }
    func windowDidResize(_ notification:Notification) { panel.saveFrame(usingName:frameName); panel.invalidateShadow() }
    /// Swaps between the full workspace frame and the compact quiz frame. The first quiz
    /// window opens small at the top-right corner of the current window.
    private func applyLayout() {
        let quiz = model.quizMode
        guard quiz != layoutIsQuiz else { return }
        panel.saveFrame(usingName:frameName)
        let previous = panel.frame
        layoutIsQuiz = quiz
        preZoomFrame = nil
        panel.setFrameAutosaveName("")
        panel.minSize = quiz ? NSSize(width:Workspace.quizMinWidth,height:Workspace.quizMinHeight)
                             : NSSize(width:Workspace.minWindowWidth,height:Workspace.minHeightWithAnswer)
        if !panel.setFrameUsingName(frameName) {
            let size = quiz ? NSSize(width:Workspace.quizDefaultWidth,height:Workspace.quizDefaultHeight) : NSSize(width:980,height:580)
            var frame = NSRect(x:previous.maxX-size.width,y:previous.maxY-size.height,width:size.width,height:size.height)
            if !quiz { frame.origin.x = previous.midX-size.width/2 }
            if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
                frame.origin.x = min(max(frame.origin.x,visible.minX),visible.maxX-frame.width)
                frame.origin.y = min(max(frame.origin.y,visible.minY),visible.maxY-frame.height)
            }
            panel.setFrame(frame,display:true,animate:false)
        }
        panel.setFrameAutosaveName(frameName)
    }
}

@main
struct XueScribeMain {
    @MainActor static func main() { let app = NSApplication.shared; let delegate = AppDelegate();app.delegate = delegate;withExtendedLifetime(delegate) { app.run() } }
}
