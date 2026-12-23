import Foundation
import SwiftUI
import AppKit

struct LivePartial: Equatable {
    let speaker: Speaker?
    let text: String
}

/// The live hypothesis changes with every ASR update (~10 Hz). Keeping it in its
/// own object means those updates re-render only the partial lines, not the
/// history list or the Settings window that observe AppModel.
@MainActor
final class LiveCaption: ObservableObject {
    /// One unfinished line per channel (meeting mode can have both sides talking).
    @Published var partials: [LivePartial] = []
    var partial: String { partials.map(\.text).joined(separator: " ") }
}

/// One capture → recognizer → segmenter pipeline. Transcription mode runs one;
/// meeting mode runs two (system audio = 对方, microphone = 我) so the AI knows
/// who said what.
@MainActor
final class SpeechChannel {
    let id = UUID()
    let clock = CaptureTimebase()
    let speaker: Speaker?
    let source: String
    var capture: AudioCapture?
    var asr: (any ASRProvider)?
    var segmenter = Segmenter()
    var ready = false
    var drained = false
    var lastAudio = 0.0
    var firstPartial = true
    init(speaker: Speaker?, source: String) { self.speaker = speaker; self.source = source }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var displayMode = UserDefaults.standard.string(forKey:"displayMode") ?? "history" { didSet { save("displayMode",displayMode); windowChange?() } }
    @Published var historyLimit = UserDefaults.standard.object(forKey:"historyLimit") as? Int ?? 300 { didSet { save("historyLimit",historyLimit); history.trim(to:historyLimit) } }
    @Published var followLatest = true
    @Published var history = CaptionHistory()
    @Published var status = "就绪"
    @Published var running = false
    @Published var busy = false
    @Published var latency = ""
    @Published var provider = ASRProviderKind.initialSelection {
        didSet { modelsReady = ModelStore.modelsAreReady(in:modelDirectory,for:provider) }
    }
    @Published private(set) var hasAssemblyAIKey = CredentialStore.hasAssemblyAIKey
    @Published private(set) var modelsReady = false
    @Published private(set) var modelDownloadProgress: Double?
    @Published private(set) var modelDownloadStatus = ""
    @Published var assemblyAIKeyDraft = ""
    @Published var assemblyAIKeyMessage = ""
    /// "transcription": one source, captions only. "meeting": system audio and
    /// microphone together, speaker labels and the AI answer pane.
    /// "quiz": AI question-and-answer only (self-testing). No audio is captured.
    @Published private(set) var appMode = UserDefaults.standard.string(forKey:"appMode") ?? "meeting" {
        didSet {
            save("appMode", appMode)
            if oldValue != appMode {
                resetAnswerContext()
                assistant.profile = quizMode ? .quiz : .conversation
                provider = ASRProviderKind.selection(for: appMode)
            }
            windowChange?()
        }
    }
    static let appModes = ["transcription","meeting","quiz"]
    /// Transcription mode only; meeting mode always captures both.
    @Published var source = UserDefaults.standard.string(forKey:"source") ?? "microphone" { didSet { save("source",source) } }
    @Published private(set) var microphoneUID = UserDefaults.standard.string(forKey: Microphone.preference) ?? ""
    @Published private(set) var microphoneWarning = ""
    @Published var opacity = UserDefaults.standard.object(forKey:"opacity") as? Double ?? 0.78 { didSet { save("opacity",opacity); windowChange?() } }
    /// "system", "light" or "dark"; applied as the window appearance so AppKit and SwiftUI agree.
    @Published var appearance = UserDefaults.standard.string(forKey:"appearance") ?? "system" { didSet { save("appearance",appearance); windowChange?() } }
    @Published var showAssistantPane = UserDefaults.standard.object(forKey:"showAssistantPane") as? Bool ?? true { didSet { save("showAssistantPane",showAssistantPane); windowChange?() } }
    @Published var answerFontSize = UserDefaults.standard.object(forKey:"answerFontSize") as? Double ?? 14 { didSet { save("answerFontSize",answerFontSize) } }
    @Published var englishFontSize = UserDefaults.standard.object(forKey:"englishFontSize") as? Double ?? max(8, (UserDefaults.standard.object(forKey:"fontSize") as? Double ?? 28) * 0.68) { didSet { save("englishFontSize",englishFontSize) } }
    @Published var switchingSource = false
    @Published var fontSize = UserDefaults.standard.object(forKey:"fontSize") as? Double ?? 28 { didSet { save("fontSize",fontSize) } }
    @Published var showEnglish = UserDefaults.standard.object(forKey:"showEnglish") as? Bool ?? true { didSet { save("showEnglish",showEnglish) } }
    @Published var showChinese = UserDefaults.standard.object(forKey:"showChinese") as? Bool ?? true { didSet { save("showChinese",showChinese) } }
    @Published var clickThrough = false { didSet { windowChange?() } }
    @Published var onTop = true { didSet { windowChange?() } }
    /// Marks our windows as excluded from screen capture (NSWindow.sharingType).
    @Published var hideFromCapture = UserDefaults.standard.object(forKey:"hideFromCapture") as? Bool ?? true { didSet { save("hideFromCapture",hideFromCapture); windowChange?() } }
    /// Below this background opacity the window chrome goes colorless and fades, so only text stands out.
    static let stealthOpacityThreshold = 0.2
    @Published var stealthChrome = UserDefaults.standard.object(forKey:"stealthChrome") as? Bool ?? true { didSet { save("stealthChrome",stealthChrome) } }
    var chromeIsStealthy: Bool { stealthChrome && opacity < Self.stealthOpacityThreshold }
    @Published var glossary = UserDefaults.standard.string(forKey:"glossary") ?? DefaultGlossary.text { didSet { save("glossary",glossary) } }
    let live = LiveCaption()
    let assistant: AnswerAssistant
    /// ⌥1 / ⌥2 / ⌥3 screenshot questions.
    let quickCapture = QuickCapture()
    /// Screenshot hotkeys stay registered only where answers are shown (meeting and quiz modes).
    var captureHotKeysActive: Bool { quickCapture.enabled && appMode != "transcription" }
    var windowChange: (() -> Void)?
    var showSettings: (() -> Void)?
    var hideWindow: (() -> Void)?
    var toggleZoom: (() -> Void)?
    var quitApp: (() -> Void)?
    let support: URL
    let transcripts: URL
    var meetingMode: Bool { appMode == "meeting" }
    var quizMode: Bool { appMode == "quiz" }
    /// Capture that was running when quiz mode suspended it, resumed on leaving quiz mode.
    private var resumeAfterQuiz = false
    private var modelDirectory: URL { support.appendingPathComponent("Models",isDirectory:true) }
    /// The AI pane exists in meeting mode (optional) and is the whole window in quiz mode.
    var assistantVisible: Bool { (meetingMode && showAssistantPane) || quizMode }
    private let modelStore: ModelStore
    private let resources: URL
    private var channels: [SpeechChannel] = []
    private let translator: Translator
    private var journal: TranscriptJournal?
    private var acceptASREvents = false
    private var versions: [UUID: Int] = [:]
    private var pending: [CaptionSegment] = []
    private var translationTask: Task<Void,Never>?
    private var activeTranslation: CaptionSegment?
    private var translationWorkerID: UUID?
    private var startupTask: Task<Void,Never>?
    private var timer: Timer?
    private var sampleTimer: Timer?
    private var keepAwake: NSObjectProtocol?
    private var generation = UUID()
    private var stopTask: Task<Void, Never>?
    private(set) var quitting = false
    @Published var answerHotKeyMessage = ""
    var stopping: Bool { stopTask != nil }
    private var captureStarted: Date?
    private var conversation = ConversationTranscript()
    private var echoGate: EchoGate?
    /// `supportDirectory` lets offscreen UI renders use a scratch folder instead of the real library.
    init(supportDirectory: URL? = nil, resources: URL? = nil, translator: Translator? = nil) {
        self.resources = resources ?? Bundle.main.resourceURL!
        self.translator = translator ?? Translator()
        let applicationSupport = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        let newSupport = supportDirectory ?? applicationSupport.appendingPathComponent("XueScribe")
        let legacySupport = applicationSupport.appendingPathComponent("LumaCaption")
        // Migrate the pre-rename folder only for the real library, never into a test folder.
        if supportDirectory == nil, !FileManager.default.fileExists(atPath:newSupport.path),
           FileManager.default.fileExists(atPath:legacySupport.path) {
            try? FileManager.default.copyItem(at:legacySupport,to:newSupport)
        }
        support = newSupport
        transcripts = support.appendingPathComponent("Transcripts")
        let modelDirectory = support.appendingPathComponent("Models",isDirectory:true)
        modelStore = ModelStore(directory:modelDirectory)
        modelsReady = ModelStore.modelsAreReady(in:modelDirectory,for:ASRProviderKind.initialSelection)
        assistant = AnswerAssistant(support:newSupport)
        try? FileManager.default.createDirectory(at:transcripts,withIntermediateDirectories:true)
        let defaults = UserDefaults.standard
        if defaults.integer(forKey:"courseGlossaryVersion") < DefaultGlossary.version {
            glossary = DefaultGlossary.merging(into:glossary)
            defaults.set(glossary,forKey:"glossary")
            defaults.set(DefaultGlossary.version,forKey:"courseGlossaryVersion")
        }
        if !Self.appModes.contains(appMode) { appMode = "meeting" }
        assistant.profile = quizMode ? .quiz : .conversation
        assistant.transcriptProvider = { [weak self] in self?.conversation.snapshot(markPartial: true) ?? "" }
        assistant.onAnswer = { [weak self] reply, question in self?.saveAnswer(reply, to: question) }
    }
    private func resetAnswerContext() {
        quickCapture.invalidate()
        assistant.dismiss()
        assistant.clearComposer()
    }
    private func save(_ key:String,_ value:Any) { UserDefaults.standard.set(value,forKey:key) }
    func toggle() {
        guard !switchingSource else { return }
        if running || busy { Task { await stop() } }
        else if quizMode { status = "极简问答模式不转录音频，切换到转录或会议模式后再开始" }
        else { start() }
    }
    /// Changing mode while listening restarts capture with the new channel set.
    /// Quiz mode suspends capture entirely; leaving it resumes what was running.
    func selectAppMode(_ next:String) {
        guard Self.appModes.contains(next), next != appMode, !busy, !switchingSource, !stopping else { return }
        if next == "quiz" {
            guard running else { resumeAfterQuiz = false; appMode = next; return }
            switchingSource = true
            Task {
                await stop()
                resumeAfterQuiz = true
                appMode = next
                switchingSource = false
                status = "转录已暂停 · 极简问答模式"
            }
            return
        }
        if quizMode {
            let resume = resumeAfterQuiz
            resumeAfterQuiz = false
            appMode = next
            if resume { start(preserveHistory:true) } else { status = "就绪" }
            return
        }
        guard running else { appMode = next; return }
        switchingSource = true
        Task {
            await stop()
            appMode = next
            switchingSource = false
            start(preserveHistory:true)
        }
    }
    func selectSource(_ next:String) {
        guard ["system","microphone"].contains(next), next != source, !busy, !switchingSource, !stopping else { return }
        guard running, !meetingMode else { source = next; return }
        switchingSource = true
        Task {
            await stop()
            source = next
            switchingSource = false
            start(preserveHistory:true)
        }
    }
    func selectMicrophone(_ uid: String) {
        // Choosing the same input again retries one that did not open or went silent.
        guard uid != microphoneUID || !microphoneWarning.isEmpty, !busy, !switchingSource, !stopping else { return }
        microphoneUID = uid
        save(Microphone.preference, uid)
        guard running, channels.contains(where: { $0.source == "microphone" }) else { return }
        switchingSource = true
        Task {
            await stop()
            switchingSource = false
            start(preserveHistory: true)
        }
    }
    func selectProvider(_ next: ASRProviderKind) {
        guard !busy, !switchingSource, !stopping else { return }
        if next == .assemblyAI, running, !hasAssemblyAIKey {
            status = "请先在设置中保存你的 AssemblyAI API Key"
            return
        }
        save("asrProvider", next.rawValue)
        guard next != provider else { return }
        guard running else { provider = next; return }
        switchingSource = true
        Task {
            await stop()
            provider = next
            switchingSource = false
            start(preserveHistory:true)
        }
    }
    /// Routes captured audio to a channel's recognizer. In meeting mode system audio
    /// also informs the echo gate, and microphone audio passes through it first.
    nonisolated private static func feeder(for channel: SpeechChannel, gate: EchoGate?,
                                           clock: @escaping @Sendable () -> Double) -> (Data) -> Void {
        let bridge = MainActor.assumeIsolated { channel.asr }
        let speaker = MainActor.assumeIsolated { channel.speaker }
        let timebase = channel.clock
        return { [weak bridge] data in
            let time = clock()
            timebase.noteBuffer(bytes: data.count, endingAt: time)
            guard let gate, let speaker else { bridge?.send(data); return }
            if speaker == .remote { gate.noteFar(data, at: time); bridge?.send(data) }
            else { for frame in gate.filterNear(data, at: time) { bridge?.send(frame) } }
        }
    }
    private var listeningStatus: String {
        if meetingMode { return "正在聆听 · 对方（系统音频）+ 我（麦克风）" }
        return "正在聆听 · \(source == "system" ? "系统音频" : "麦克风")"
    }
    /// `sampleSeconds` plays the bundled sample instead of capturing. In meeting mode the
    /// sample is the other side; `sampleLocal` (or silence) plays as the microphone.
    func start(sampleSeconds: Double? = nil, sampleFile: URL? = nil, sampleLocal: URL? = nil, preserveHistory:Bool = false) {
        guard !busy, !running, !stopping, !quitting else { return }
        guard !quizMode else { status = "极简问答模式不转录音频"; return }
        let assemblyAIKey: String?
        if provider == .assemblyAI {
            assemblyAIKey = CredentialStore.assemblyAIKey()
            guard assemblyAIKey != nil else {
                hasAssemblyAIKey = false
                status = "请先在设置中保存你的 AssemblyAI API Key"
                return
            }
        } else { assemblyAIKey = nil }
        let channels: [SpeechChannel]
        if sampleSeconds != nil {
            channels = meetingMode ? [SpeechChannel(speaker:.remote,source:"test_fixture"),SpeechChannel(speaker:.local,source:"test_fixture_local")]
                                   : [SpeechChannel(speaker:nil,source:"test_fixture")]
        }
        else if meetingMode { channels = [SpeechChannel(speaker:.remote,source:"system"),SpeechChannel(speaker:.local,source:"microphone")] }
        else { channels = [SpeechChannel(speaker:nil,source:source)] }
        prepareSession(channels, preserveHistory: preserveHistory)
        if meetingMode, sampleSeconds == nil { assistant.refreshUploads() }
        let sessionID = generation
        startupTask = Task { [self] in
            do {
                try Task.checkCancellation()
                let provider = self.provider
                status = modelsReady ? "正在检查本地模型" : "准备下载本地模型 · \(ModelStore.summary(for:provider))"
                let models = try await modelStore.ensureModels(for:provider) { [weak self] update in
                    Task { @MainActor in
                        guard let self, self.generation == sessionID, self.busy, !self.stopping else { return }
                        self.modelDownloadProgress = update.fraction
                        self.modelDownloadStatus = "\(update.phase) · \(update.modelName) · \(Int((update.fraction * 100).rounded()))%"
                        self.status = self.modelDownloadStatus
                    }
                }
                try Task.checkCancellation()
                guard generation == sessionID else { return }
                modelsReady = true; modelDownloadProgress = nil; modelDownloadStatus = "本地模型已就绪"
                journal = try TranscriptJournal(root:transcripts)
                try journal?.record(["type":"session_start","mode":sampleSeconds == nil ? appMode : "test_fixture",
                                     "source":channels.map(\.source).joined(separator:"+"),
                                     "sample_seconds":sampleSeconds ?? 0,"asr_provider":provider.rawValue])
                status = "正在加载 Hy-MT3 · Metal"
                try await translator.start(resources:resources,model:models.translation,log:journal!.directory.appendingPathComponent("llama.log"))
                try Task.checkCancellation()
                guard generation == sessionID else { return }
                status = provider.loadingStatus
                for channel in channels {
                    let bridge: any ASRProvider
                    switch provider {
                    case .local, .bilingual:
                        let log = channel.speaker.map { "asr-\($0.rawValue).log" } ?? "asr.log"
                        bridge = try ASRProcess(provider:provider,resources:resources,models:models.asr,log:journal!.directory.appendingPathComponent(log))
                    case .assemblyAI: bridge = AssemblyAIProvider(apiKey:assemblyAIKey!)
                    }
                    bridge.event = { [weak self, weak channel] event in DispatchQueue.main.async {
                        guard let self, let channel, self.generation == sessionID else { return }
                        self.receive(event, from: channel)
                    } }
                    bridge.failure = { [weak self] message in DispatchQueue.main.async {
                        guard let self, self.generation == sessionID else { return }
                        if self.stopping { self.record(["type":"asr_drain_error","message":message]) }
                        else { self.fail(message) }
                    } }
                    channel.asr = bridge; try bridge.start()
                }
                // Poll finely: the ready events arrive asynchronously and every
                // interval of slack here delays the first caption.
                for _ in 0..<1800 {
                    if running { break }; try await Task.sleep(nanoseconds:50_000_000); try Task.checkCancellation()
                }
                guard running else { throw CaptureError(message:"ASR 启动超时") }
                try Task.checkCancellation()
                captureStarted = Date()
                if let duration = sampleSeconds { try startSample(seconds:duration, file:sampleFile, local:sampleLocal) }
                else {
                    // System audio first: its picker needs the user, and the microphone
                    // should not start recording before the user confirms sharing.
                    for channel in channels.filter({ $0.source == "system" }) + channels.filter({ $0.source != "system" }) {
                        try Task.checkCancellation()
                        let audio = AudioCapture(); channel.capture = audio
                        audio.onPCM = Self.feeder(for: channel, gate: echoGate) { ProcessInfo.processInfo.systemUptime }
                        audio.onError = { [weak self] message in Task { @MainActor in
                            guard let self, self.generation == sessionID, !self.stopping else { return }; self.fail(message)
                        } }
                        if channel.source == "system" {
                            status = "请在系统选择器中选择屏幕并确认共享"
                            try await audio.startSystem()
                        } else {
                            do { try await audio.startMicrophone(uid: microphoneUID) }
                            catch where meetingMode && !(error is CancellationError) {
                                // Keep listening to the other side; the toolbar says what is missing.
                                await audio.stop(); channel.capture = nil
                                microphoneWarning = "麦克风没打开 · \(error.localizedDescription)"
                                record(["type":"microphone_unavailable","message":error.localizedDescription])
                                continue
                            }
                        }
                        record(["type":"capture_started","source":channel.source,"speaker":channel.speaker?.rawValue ?? ""])
                    }
                }
                try Task.checkCancellation()
                busy = false; status = sampleSeconds == nil ? listeningStatus : "真实模型测试 · 示例音频"
                keepAwake = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleSystemSleepDisabled],reason:"实时本地字幕")
                let stabilityTimer = Timer(timeInterval:0.15,repeats:true) { [weak self] _ in
                    Task { @MainActor in self?.checkStable() }
                }
                timer = stabilityTimer
                RunLoop.main.add(stabilityTimer,forMode:.common)
            } catch is CancellationError {
                modelDownloadProgress = nil; modelDownloadStatus = ""
                // stop() owns the drain, including recognizers started before cancellation.
            }
            catch {
                modelDownloadProgress = nil
                modelsReady = ModelStore.modelsAreReady(in:modelDirectory,for:provider)
                if generation == sessionID, !stopping { fail(error.localizedDescription) }
            }
        }
    }
    func saveAssemblyAIKey(_ key:String) throws {
        try CredentialStore.saveAssemblyAIKey(key)
        hasAssemblyAIKey = true
        assemblyAIKeyDraft = ""
        assemblyAIKeyMessage = "已保存到本机，不会弹出钥匙串窗口"
        status = "AssemblyAI API Key 已保存到本机"
    }
    func deleteAssemblyAIKey() throws {
        try CredentialStore.deleteAssemblyAIKey()
        hasAssemblyAIKey = false
        assemblyAIKeyDraft = ""
        assemblyAIKeyMessage = "已从本机删除"
        if provider == .assemblyAI { status = "AssemblyAI API Key 已删除；本地模式仍可直接使用" }
    }
    func prepareSession(_ channels: [SpeechChannel], preserveHistory: Bool) {
        self.channels = channels
        busy = true; generation = UUID()
        captureStarted = nil
        if !preserveHistory {
            history = CaptionHistory(); conversation = ConversationTranscript(); followLatest = true
            resetAnswerContext(); assistant.forgetPastAnswers()
        }
        live.partials = []; latency = ""; pending = []; activeTranslation = nil; translationWorkerID = nil
        acceptASREvents = true; versions = [:]
        echoGate = meetingMode ? EchoGate() : nil
    }
    func receive(_ e:ASREvent, from channel:SpeechChannel) {
        if e.type == "drained" { channel.drained = true; return }
        guard acceptASREvents else { return }
        if e.type == "ready" {
            channel.ready = true
            if channels.allSatisfy(\.ready) { running = true }
            return
        }
        guard let text = e.text else { return }; channel.lastAudio = e.audio ?? channel.lastAudio
        guard e.type == "partial" || e.type == "final" else { return }
        let utterance = e.utterance ?? 0
        let time = e.audio.flatMap { channel.clock.time(at: $0) }
        let gate = echoGate
        guard let accepted = conversation.ingest(channel: channel.id, number: utterance, speaker: channel.speaker,
                  text: text, final: e.type == "final", time: time ?? ProcessInfo.processInfo.systemUptime,
                  hasEcho: { time != nil && gate?.hasEcho(during: $0) == true }) else { return }
        let speaker = channel.speaker?.rawValue ?? ""
        let elapsed = captureStarted.map { Date().timeIntervalSince($0) } ?? 0
        if e.type == "partial" {
            if channel.firstPartial && !text.isEmpty {
                record(["type":"asr_first_partial","speaker":speaker,"text":text,"audio_seconds":channel.lastAudio,"capture_elapsed":elapsed]); channel.firstPartial = false
            }
            apply(channel.segmenter.ingest(accepted, final:false, audio:channel.lastAudio, utterance:e.utterance ?? 0), from:channel)
        }
        if e.type == "final" {
            if accepted != text {
                record(["type":"echo_dropped","speaker":speaker,"utterance":utterance,"audio_seconds":channel.lastAudio,"text":text])
            }
            record(["type":"asr_final","speaker":speaker,"text":text,"audio_seconds":channel.lastAudio,"capture_elapsed":elapsed])
            channel.firstPartial = true
            apply(channel.segmenter.ingest(accepted, final:true, audio:channel.lastAudio, utterance:e.utterance ?? 0), from:channel)
        }
    }
    private func checkStable() {
        if let mic = channels.first(where: { $0.source == "microphone" })?.capture,
           let start = mic.microphoneStarted {
            let signal = mic.signal
            let quiet = signal.silent(since: start, now: ProcessInfo.processInfo.systemUptime)
            let warning = quiet ? "麦克风无信号 · \(mic.microphoneName)" : ""
            if warning != microphoneWarning { microphoneWarning = warning }
        }
        for channel in channels { apply(channel.segmenter.tick(), from:channel) }
    }

    /// Drops a committed line from every place it was published.
    private func discard(_ id: UUID, reason: String) {
        versions.removeValue(forKey:id)
        pending.removeAll { $0.id == id }
        cancelActiveTranslation(for:id,reason:reason)
        history.remove(id)
        record(["type":"segment_removed", "id":id.uuidString, "reason":reason])
        do { try journal?.remove(id) } catch { fail(error.localizedDescription) }
    }

    private func apply(_ changes: [SegmentChange], from channel: SpeechChannel) {
        for change in changes {
            switch change {
            case .remove(let id):
                discard(id, reason:"segment_removed")
            case .upsert(let segment):
                let alreadyTranslating = activeTranslation?.id == segment.id &&
                    activeTranslation?.revision == segment.revision
                if activeTranslation?.id == segment.id && !alreadyTranslating {
                    cancelActiveTranslation(for:segment.id,reason:"newer_revision")
                }
                versions[segment.id] = segment.revision
                pending.removeAll { $0.id == segment.id }
                history.upsert(segment, speaker:channel.speaker, limit:historyLimit)
                record(["type":"english_segment", "id":segment.id.uuidString, "speaker":channel.speaker?.rawValue ?? "",
                        "revision":segment.revision, "text":segment.english, "audio_seconds":channel.lastAudio])
                do { try journal?.upsert(segment, speaker:channel.speaker?.label) } catch { fail(error.localizedDescription) }
                if CaptionText.isMostlyChinese(segment.english) {
                    // Chinese speech needs no translation; only English is translated into Chinese.
                    if alreadyTranslating { cancelActiveTranslation(for:segment.id,reason:"chinese_source") }
                    keepUntranslated(segment)
                } else if !alreadyTranslating { pending.append(segment) }
            }
        }
        let partials = channels.compactMap { channel -> LivePartial? in
            let text = channel.segmenter.preview
            return text.isEmpty ? nil : LivePartial(speaker:channel.speaker, text:text)
        }
        if live.partials != partials { live.partials = partials }
        let capacity = 12 * max(1, channels.count) - (activeTranslation == nil ? 0 : 1)
        let overflow = max(0, pending.count - capacity)
        if overflow > 0 {
            for skipped in pending.prefix(overflow) { markUntranslated(skipped, reason: "backlog") }
            pending.removeFirst(overflow)
        }
        let backlog = pending.count + (activeTranslation == nil ? 0 : 1)
        let backlogStatus = "翻译积压 \(backlog) 段"
        if !stopping {
            if backlog > 2, status != backlogStatus { status = backlogStatus }
            else if backlog <= 2, status.hasPrefix("翻译积压"), running { status = listeningStatus }
        }
        if translationTask == nil && !pending.isEmpty { translateQueue() }
    }
    private func markUntranslated(_ segment: CaptionSegment, reason: String) {
        history.translate(id: segment.id, chinese: "暂未翻译")
        record(["type":"translation_skipped", "id":segment.id.uuidString, "revision":segment.revision, "reason":reason])
    }
    /// A Chinese line is complete as recognized: publish it as a finished entry.
    private func keepUntranslated(_ segment: CaptionSegment) {
        do { try journal?.translated(segment,chinese:"",latency:0) } catch { fail(error.localizedDescription) }
        history.translate(id:segment.id,chinese:"")
    }
    private func cancelActiveTranslation(for id: UUID, reason: String) {
        guard let active = activeTranslation, active.id == id else { return }
        record(["type":"translation_cancelled","id":id.uuidString,
                "revision":active.revision,"reason":reason])
        // URLSession.data(for:) observes structured-concurrency cancellation and
        // closes the obsolete request. The worker token prevents its late cleanup
        // from clearing a replacement worker that has already started.
        translationTask?.cancel()
        translationTask = nil
        activeTranslation = nil
        translationWorkerID = nil
    }
    private func translateQueue() {
        let sessionID = generation
        let workerID = UUID()
        translationWorkerID = workerID
        translationTask = Task {
            while !pending.isEmpty, !Task.isCancelled, generation == sessionID {
                let segment = pending.removeFirst()
                activeTranslation = segment
                do {
                    let translated = try await translator.translate(segment.english,glossary:glossary,prompts:assistant.prompts)
                    guard translationWorkerID == workerID else { break }
                    guard generation == sessionID, !Task.isCancelled else { break }
                    guard versions[segment.id] == segment.revision else { continue }
                    let elapsed = Date().timeIntervalSince(segment.created)
                    try journal?.translated(segment,chinese:translated,latency:elapsed)
                    // Publish one complete bilingual pair atomically, never per Chinese token.
                    history.translate(id:segment.id,chinese:translated)
                    latency = String(format:"翻译 %.2f s",elapsed)
                } catch {
                    guard translationWorkerID == workerID else { break }
                    if Task.isCancelled { break }
                    guard generation == sessionID, versions[segment.id] == segment.revision else { continue }
                    record(["type":"translation_error","id":segment.id.uuidString,"english":segment.english,"error":error.localizedDescription])
                    history.translate(id:segment.id,chinese:"翻译暂不可用 · 英文已保存")
                }
                if translationWorkerID == workerID { activeTranslation = nil }
            }
            guard translationWorkerID == workerID else { return }
            activeTranslation = nil
            translationWorkerID = nil
            if generation == sessionID { translationTask = nil }
        }
    }
    func stopForQuit() async {
        quitting = true
        await stop()
    }
    func stop() async {
        if let stopTask { await stopTask.value; return }
        guard busy || running || journal != nil else { return }
        status = "正在保存最后几句…"
        startupTask?.cancel()
        let drain = Task { await self.drainSession() }
        stopTask = drain
        await drain.value
    }
    private func drainSession() async {
        await startupTask?.value
        startupTask = nil
        let hadJournal = journal != nil
        sampleTimer?.invalidate(); sampleTimer = nil
        timer?.invalidate(); timer = nil
        microphoneWarning = ""
        for channel in channels {
            guard let audio = channel.capture else { continue }
            await audio.stop()
            if channel.source == "microphone" {
                let signal = audio.signal
                record(["type":"mic_signal","frames":signal.frames,"peak":signal.peak])
            }
            channel.capture = nil
        }
        if let gate = echoGate {
            // Microphone audio held for late far-end frames still belongs to the session.
            let held = gate.flush()
            for channel in channels where channel.speaker == .local { held.forEach { channel.asr?.send($0) } }
            let stats = gate.stats()
            record(["type":"echo_gate","muted_seconds":stats.muted,"passed_while_far_active_seconds":stats.passed])
        }
        for channel in channels { channel.asr?.finish() }
        // Let EOF flush every streaming recognizer and drain its final translation.
        for _ in 0..<100 {
            if channels.allSatisfy({ $0.asr == nil || $0.drained }) { break }
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        acceptASREvents = false
        for channel in channels {
            channel.asr?.terminate(); channel.asr = nil
            apply(channel.segmenter.tick(force:true), from:channel)
        }
        live.partials = []
        for _ in 0..<150 { if translationTask == nil { break }; try? await Task.sleep(nanoseconds:100_000_000) }
        if translationTask != nil {
            for segment in pending + [activeTranslation].compactMap({ $0 }) { markUntranslated(segment, reason: "drain_timeout") }
            record(["type":"translation_drain_timeout","remaining":pending.map(\.english)])
            translationTask?.cancel(); translationTask = nil
            activeTranslation = nil; translationWorkerID = nil
        }
        translator.stop(); pending = []
        record(["type":"session_end","audio_seconds":channels.map(\.lastAudio).max() ?? 0])
        channels = []
        var journalFailure: String?
        do { try journal?.finish() }
        catch { journalFailure = "记录保存失败：\(error.localizedDescription)" }
        journal = nil
        modelDownloadProgress = nil
        if !modelsReady { modelDownloadStatus = "" }
        if let keepAwake { ProcessInfo.processInfo.endActivity(keepAwake) }; keepAwake = nil
        busy = false; running = false; stopTask = nil
        status = journalFailure ?? (hadJournal ? "已停止 · 双语记录已保存" : "已停止")
        if !quitting, CommandLine.arguments.contains("--headless") { NSApp.terminate(nil) }
    }
    private func record(_ row:[String:Any]) {
        do { try journal?.record(row) } catch { status = "记录保存失败：\(error.localizedDescription)"; if !stopping { Task { await self.stop() } } }
    }
    private func saveAnswer(_ reply: ModelReply, to question: ManualQuestion?) {
        let asked = question.map { $0.text.isEmpty ? "（\($0.images.count) 张图片）" : $0.text } ?? ""
        do { try journal?.answer(reply.text, translation: reply.translation, question: asked, model: reply.sourceModel.title) }
        catch { fail(error.localizedDescription) }
    }
    private func fail(_ message:String) {
        record(["type":"error","message":message]); status = message
        let id = generation
        Task { await stop(); if generation == id { status = message } }
    }
    func shutdown() {
        sampleTimer?.invalidate(); timer?.invalidate(); startupTask?.cancel(); translationTask?.cancel()
        translationTask = nil; activeTranslation = nil; translationWorkerID = nil
        for channel in channels { channel.asr?.terminate() }
        translator.stop(); try? journal?.finish(); journal = nil
    }
    func openTranscripts() { NSWorkspace.shared.open(transcripts) }
    private func startSample(seconds:Double, file:URL?, local:URL?) throws {
        let sample = try Data(contentsOf:file ?? resources.appendingPathComponent("sample.f32"))
        guard !sample.isEmpty else { throw CaptureError(message:"测试音频缺失") }
        // One looping source per channel; a meeting's microphone defaults to silence.
        var sources = [sample]
        if channels.count > 1 { sources.append(try local.map { try Data(contentsOf:$0) } ?? Data(count:sample.count)) }
        var cursors = Array(repeating:0,count:sources.count)
        let sampleClock = ManualClock(), origin = ProcessInfo.processInfo.systemUptime
        sampleClock.set(origin)
        let feeders = channels.map { Self.feeder(for:$0, gate:echoGate) { sampleClock.now } }
        let began = Date(); var sent = 0
        let playbackTimer = Timer(timeInterval:0.02,repeats:true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let elapsed = Date().timeIntervalSince(began)
                if elapsed >= seconds { self.sampleTimer?.invalidate(); self.sampleTimer = nil; Task { await self.stop() }; return }
                let target = Int(elapsed * 16000) / 320
                // Catch up moderate scheduling jitter; backpressure protection remains active.
                for _ in 0..<max(0,min(10,target-sent)) {
                    for (index,data) in sources.enumerated() where index < self.channels.count {
                        var cursor = cursors[index]
                        var frame = Data(); let count = min(1280,data.count-cursor)
                        frame.append(data[cursor..<cursor+count]);cursor += count
                        if cursor == data.count { cursor = 0 }
                        if frame.count < 1280 { frame.append(data[0..<1280-frame.count]);cursor = 1280-count }
                        cursors[index] = cursor
                        feeders[index](frame)
                    }
                    sent += 1; sampleClock.set(origin + Double(sent) * 0.02)
                }
            }
        }
        sampleTimer = playbackTimer
        RunLoop.main.add(playbackTimer,forMode:.common)
    }
}
