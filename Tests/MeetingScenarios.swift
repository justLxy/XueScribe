import Foundation

/// Drives the actual request builder, streaming reader and local translation queue without credentials or a network.
private final class MeetingTransport: URLProtocol {
    struct AnswerRequest {
        let texts: [String]
        let images: Int
        let cache: String?
    }
    private static let lock = NSLock()
    private static var requests: [AnswerRequest] = []
    private static var waitingCaches: [MeetingTransport] = []
    private static var uploads = 0
    private static var rejectCached = false
    static var observed: [AnswerRequest] { lock.withLock { requests } }
    static var uploadCount: Int { lock.withLock { uploads } }
    static var cacheBuildCount: Int { lock.withLock { waitingCaches.count } }
    static func expireNextCache() { lock.withLock { rejectCached = true } }
    static func releaseCaches() {
        let waiting = lock.withLock { let copy = waitingCaches; waitingCaches = []; return copy }
        for handler in waiting {
            handler.reply(#"{"name":"cachedContents/fixture","expireTime":"2099-01-01T00:00:00Z"}"#)
        }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func reply(_ body: String, status: Int = 200, mime: String = "application/json") {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    private func requestBody() -> Data {
        if let data = request.httpBody { return data }
        guard let input = request.httpBodyStream else { return Data() }
        input.open(); defer { input.close() }
        var data = Data(), buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = input.read(&buf, maxLength: buf.count)
            if count <= 0 { return data }
            data.append(contentsOf: buf.prefix(count))
        }
    }
    override func startLoading() {
        guard let url = request.url else { return }
        if url.host == "127.0.0.1" {
            reply(#"{"choices":[{"finish_reason":"stop","message":{"content":"测试译文"}}]}"#)
        } else if url.path.hasSuffix("/cachedContents") {
            Self.lock.withLock { Self.waitingCaches.append(self) }
        } else if url.path.contains("/upload/") {
            Self.lock.withLock { Self.uploads += 1 }
            reply("{}", status: 503)
        } else if url.path.contains("streamGenerateContent") {
            let json = (try? JSONSerialization.jsonObject(with: requestBody())) as? [String: Any]
            let parts = (json?["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]] ?? []
            let answer = AnswerRequest(texts: parts.compactMap { $0["text"] as? String },
                                       images: parts.filter { $0["inlineData"] != nil }.count,
                                       cache: json?["cachedContent"] as? String)
            let expired = Self.lock.withLock {
                Self.requests.append(answer)
                guard Self.rejectCached, answer.cache != nil else { return false }
                Self.rejectCached = false; return true
            }
            if expired { reply(#"{"error":{"message":"CachedContent not found"}}"#, status: 404); return }
            if answer.texts.contains(where: { $0.contains("quiz-source-fixture") }) {
                if url.path.contains(AnswerModel.neon.rawValue + ":") {
                    reply(#"{"error":{"message":"busy"}}"#, status: 429); return
                }
                let letter = url.path.contains(AnswerModel.hydrogen.rawValue + ":") ? "C" :
                    (url.path.contains(AnswerModel.flash.rawValue + ":") ? "B" : "D")
                let event = #"{"candidates":[{"content":{"parts":[{"text":"\#(letter)"}]},"finishReason":"STOP"}]}"#
                reply("data: \(event)\n\n", mime: "text/event-stream")
                return
            }
            let partial = url.path.contains(AnswerModel.flash.rawValue + ":")
            let event = partial
                ? #"{"candidates":[{"content":{"parts":[{"text":"Unfinished words"}]},"finishReason":"MAX_TOKENS"}]}"#
                : #"{"candidates":[{"content":{"parts":[{"text":"A complete answer."}]},"finishReason":"STOP"}]}"#
            reply("data: \(event)\n\n", mime: "text/event-stream")
        } else {
            reply("{}", status: 404)
        }
    }
    override func stopLoading() {}
}

private final class DrainingRecognizer: ASRProvider {
    var event: ((ASREvent) -> Void)?
    var failure: ((String) -> Void)?
    var finishes = 0
    func start() throws {}
    func send(_ data: Data) {}
    func finish() { finishes += 1 }
    func terminate() {}
}

@MainActor private func until(_ message: String, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
    expect(condition(), message)
}

@MainActor func meetingScenarios(root: URL) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MeetingTransport.self]
    let transport = URLSession(configuration: config)
    defer { MeetingTransport.releaseCaches(); transport.invalidateAndCancel() }

    let local = UUID(), remote = UUID()
    for (a, b) in [("We should ship on Friday.", "We should not ship on Friday."),
                   ("我们周五可以上线。", "我们周五不可以上线。"), ("Ship exactly 15 units.", "Ship exactly 50 units."),
                   ("We expect -15 percent.", "We expect 15 percent."), ("You ask, I answer.", "I ask, you answer.")] {
        expect(!EchoFilter.isEcho(local: b, recentRemote: [a]), "meaning-changing words survive: \(b)")
    }
    expect(!EchoFilter.isEcho(local:"we should ship Friday", recentRemote:["we should", "ship Friday"]), "different remote turns cannot combine into evidence")
    var dialog = ConversationTranscript()
    func hear(_ who: Speaker, _ n: Int, _ t: Double, _ words: String, final: Bool, echo: Bool = false) {
        _ = dialog.ingest(channel: who == .local ? local : remote, number: n, speaker: who, text: words,
                          final: final, time: t, hasEcho: { _ in echo })
    }
    hear(.remote, 0, 1, "Why now.", final: true)
    hear(.local, 0, 2, "Because demand rose.", final: true)
    expect(dialog.snapshot == "对方：Why now.\n我：Because demand rose.", "AI preserves turn order despite subtitle holdback")
    hear(.remote, 1, 3, "We used Kafka.", final: false)
    hear(.remote, 1, 4, "We used Redis. Why?", final: false)
    expect(dialog.snapshot.hasSuffix("对方：We used Redis. Why?") && !dialog.snapshot.contains("Kafka"), "correction replaces the entire live turn once")
    expect(dialog.snapshot(markPartial:true).hasSuffix("对方（识别中）：We used Redis. Why?"), "meeting requests distinguish unstable ASR")
    hear(.remote, 1, 5, "We used Redis. Why?", final: true)
    expect(dialog.snapshot(markPartial:true) == dialog.snapshot, "final turn drops the partial label")
    hear(.local, 1, 3.4, "We used Redis. Why?", final: true)
    hear(.local, 2, 3.5, "We used Redis. Why?", final: true, echo: true)
    hear(.local, 3, 12, "We used Redis. Why?", final: true, echo: true)
    expect(dialog.snapshot.components(separatedBy: "我：We used Redis").count == 3, "only a co-timed exact copy with correlated audio is suppressed")
    hear(.remote, 0, 20, "obsolete", final: true)
    expect(!dialog.snapshot.contains("obsolete"), "late ASR finals cannot reappear")

    // A continuous system utterance can outlive several microphone endpoints.
    // Reproduce both the early partial and the two leaked fragments of one sentence.
    let lead = "So we don't do live streams as much anymore."
    let fragment = "This one felt like one of these moments."
    let tail = "Show it to you live in real."
    let systemLine = lead + " Um but this one felt like one of these moments where we had to show it to you live in real time."
    hear(.remote, 2, 31, lead, final: false)
    hear(.remote, 2, 57, lead + " Um but this one felt like one of these moments", final: false)
    hear(.local, 4, 57.3, fragment, final: false, echo: true)
    expect(!dialog.snapshot.contains(fragment), "a fragment of live system speech stays out of the AI context")
    hear(.remote, 2, 60.6, systemLine, final: true)
    hear(.local, 4, 60.8, fragment + " " + tail, final: false, echo: true)
    hear(.local, 4, 63, fragment + " " + tail, final: true, echo: true)
    expect(dialog.snapshot.hasSuffix("对方：" + systemLine), "delayed local final does not restore either leaked sentence")
    let invitation = "And then of course we hope you'll just try it for yourself."
    hear(.remote, 3, 64, invitation, final: false)
    hear(.local, 5, 64.2, "Just try it for yourself. Can I share my screen?", final: true, echo: true)
    expect(dialog.snapshot.hasSuffix("我：Can I share my screen?"), "remove only playback when the user cuts in")
    hear(.local, 6, 64.4, "Just try it for yourself.", final: true)
    expect(dialog.snapshot.hasSuffix("我：Just try it for yourself."), "headphones: a matching substring alone is insufficient")
    hear(.remote, 3, 71, invitation + " Let's continue.", final: false)
    hear(.local, 7, 71.2, "Just try it for yourself.", final: true, echo: true)
    expect(dialog.snapshot.components(separatedBy: "我：Just try it for yourself.").count == 3, "new system speech does not refresh an old phrase")
    hear(.remote, 4, 74, "接下来我们需要重新测试这个方案。", final: false)
    hear(.local, 8, 74.4, "重新测试这个方案。我不同意。", final: true, echo: true)
    expect(dialog.snapshot.hasSuffix("我：我不同意。"), "preserve a Chinese reply after playback")
    expect(!EchoFilter.isEcho(local: "deploy this on Friday", recentRemote: ["Please don't deploy this on Friday."]), "do not match across a negation")
    var cut = Segmenter()
    _ = feed(&cut, "不行。", 0, final: true)
    _ = feed(&cut, "需要", 1, u: 1); _ = feed(&cut, "", 2, u: 1)
    let kept = texts(feed(&cut, "需要再测。", 3, final: true, u: 1)) + texts(cut.tick(now: 4, force: true))
    expect(kept.joined() == "不行。需要再测。", "empty partial does not erase cross-utterance carry")

    let journal = try TranscriptJournal(root: root)
    let pending = CaptionSegment(english: "Can we roll back?")
    let untranslated = journal.directory.appendingPathComponent("transcript.txt")
    try journal.upsert(pending, speaker: "对方")
    let disk = try String(contentsOf: untranslated, encoding: .utf8)
    expect(disk.contains(pending.english) && disk.contains("暂未翻译") && disk.contains("对方"), "untranslated original is immediately readable on disk")
    try journal.remove(pending.id); try journal.finish()
    let empty = try Data(contentsOf: untranslated)
    expect(empty.isEmpty, "removing an untranslated segment rewrites the saved original")

    let prefs = UserDefaults(suiteName: UUID().uuidString)!
    expect(ASRProviderKind.selection(for: "meeting", defaults: prefs) == .bilingual &&
           ASRProviderKind.selection(for: "transcription", defaults: prefs) == .local, "new meeting and transcription defaults match their languages")
    prefs.set("assemblyAI", forKey: "asrProvider")
    expect(ASRProviderKind.selection(for: "meeting", defaults: prefs) == .assemblyAI, "an explicit ASR choice wins")
    prefs.removeObject(forKey: "asrProvider")

    let app = AppModel(supportDirectory: root.appendingPathComponent("meeting"), translator: Translator(session: transport))
    let far = SpeechChannel(speaker: .remote, source: "system"), near = SpeechChannel(speaker: .local, source: "mic")
    let bridge = DrainingRecognizer()
    far.asr = bridge
    app.prepareSession([far, near], preserveHistory: false)
    for channel in [far, near] { app.receive(ASREvent(type:"ready",text:nil,audio:nil,utterance:nil), from: channel) }
    for n in 0..<30 {
        app.receive(ASREvent(type:"final",text:"Please explain item \(n).",audio:Double(n),utterance:n), from: far)
    }
    app.receive(ASREvent(type:"final",text:"现在先确认时间。",audio:31,utterance:0), from: near)
    expect(app.running && app.history.entries.count == 31 && app.history.entries.filter { $0.chinese == "暂未翻译" }.count == 6, "queue sheds old translations and continues transcribing")
    let stop = Task { await app.stop() }
    try await until("drain started") { bridge.finishes == 1 }
    var quitFinished = false
    let quit = Task { await app.stopForQuit(); quitFinished = true }
    try await Task.sleep(nanoseconds: 30_000_000)
    expect(!quitFinished && app.status.contains("保存"), "quit waits for the existing drain")
    app.receive(ASREvent(type:"drained",text:nil,audio:nil,utterance:nil), from: far)
    await stop.value; await quit.value
    expect(bridge.finishes == 1 && !app.running && app.history.entries.contains { $0.chinese == "测试译文" }, "one capture drain completes pending translations before quitting")
    expect(app.history.latestCompleted?.english == "现在先确认时间。", "an older English translation cannot replace the newest Chinese caption")

    app.selectAppMode("meeting")
    app.assistant.draft = "上一场的问题"
    app.assistant.ask()
    let next = SpeechChannel(speaker: .remote, source: "system")
    app.prepareSession([next], preserveHistory: false)
    expect(app.assistant.question == nil && !app.assistant.generating && app.assistant.transcriptProvider?() == "",
           "fresh session clears a running answer and its context")
    await app.stop()

    let assistant = AnswerAssistant(support: root.appendingPathComponent("questions"),
                                    client: GeminiClient(endpoint: .studio(key: "fixture"), session: transport))
    assistant.backend = .studio
    assistant.selectedModels = [.flashLite, .flash]
    var transcript = "对方：First question?"
    assistant.transcriptProvider = { transcript }
    transcript = "对方（识别中）：What happens if we remove the…"
    let previous = MeetingTransport.observed.count
    assistant.generate()
    expect(assistant.meetingNotice == "问题尚未说完" && !assistant.generating && assistant.replies.isEmpty && MeetingTransport.observed.count == previous, "dangling ASR stops before any request")
    transcript = "对方：First question?"
    let markdown = root.appendingPathComponent("notes.md")
    try "local fixture knowledge".write(to: markdown, atomically: true, encoding: .utf8)
    let legacy = root.appendingPathComponent("old.xls")
    assistant.add([markdown, legacy])
    assistant.generate()
    try await until("answer starts before cache creation is released") { !assistant.generating }
    try await until("background cache is warming") { MeetingTransport.cacheBuildCount == 2 }
    expect(assistant.documents.count == 1 && assistant.libraryMessage.contains(".xlsx"), "legacy XLS rejected and reason survives background sync")
    expect(MeetingTransport.uploadCount == 0 && MeetingTransport.observed.contains { $0.cache == nil && $0.texts.joined().contains("local fixture knowledge") }, "locally converted Markdown never requires an upload")
    let complete = assistant.replies.first { $0.model == .flashLite }!
    expect(assistant.meetingNotice.isEmpty && complete.firstSentenceSeconds != nil, "first sentence timed on completion and status cleared")
    expect(MeetingTransport.observed.contains { $0.texts.last?.contains("answer in ENGLISH") == true }, "dynamic rule survives request construction")
    let interrupted = assistant.replies.first { $0.model == .flash }!
    expect(!complete.text.isEmpty && complete.errorMessage.isEmpty && interrupted.text == "Unfinished words" && !interrupted.errorMessage.isEmpty, "stream truncation preserves visible words and flags the card")
    expect(assistant.primaryCopyTarget?.model == .flashLite && assistant.menuBarReply?.model == .flashLite, "clipboard and status item prefer a complete reply")
    MeetingTransport.releaseCaches()
    try await until("cache becomes available") { assistant.cacheStates[.flashLite] == .ready && assistant.cacheStates[.flash] == .ready }

    transcript = "对方：Second question?"
    MeetingTransport.expireNextCache()
    assistant.retryModel(.flashLite)
    try await until("card retry completed") { !assistant.generating }
    expect(MeetingTransport.observed.last?.texts.joined().contains("First question?") == true && MeetingTransport.observed.last?.cache == nil, "expired cache retries directly with original transcript")
    assistant.selectMode(assistant.mode == .short ? .detailed : .short)
    try await until("length switch completed") { !assistant.generating }
    expect(MeetingTransport.observed.last?.texts.joined().contains("First question?") == true, "changing length keeps the original question")
    assistant.beginFollowUp(to: complete)
    assistant.draft = "能举个例子吗？"; assistant.ask()
    try await until("follow-up completed") { !assistant.generating }
    let reference = MeetingTransport.observed.last!.texts.joined()
    expect(reference.contains("First question?") && reference.contains("A complete answer.") && reference.contains("能举个例子") && !reference.contains("Unfinished words"), "follow-up sends exactly the chosen answer and its frozen question")
    assistant.generate()
    try await until("fresh transcript answer completed") { !assistant.generating }
    expect(MeetingTransport.observed.last?.texts.joined().contains("Second question?") == true, "explicit transcript generation reads the latest turn")

    for n in 0..<AnswerAssistant.maxAttachments {
        assistant.attach([ImageAttachment(data: Data([UInt8(n)]), mimeType: "image/jpeg")])
    }
    let capture = QuickCapture()
    capture.sendNow(to: assistant)
    try await until("full screenshot queue reports capacity") { !assistant.composerMessage.isEmpty }
    expect(assistant.question == nil && assistant.attachments.count == 6 && !assistant.generating, "full queue cannot send an older set of images")
    assistant.clearComposer()
    assistant.draft = "请解释图上的数值"; assistant.attach([ImageAttachment(data: Data([7]), mimeType: "image/jpeg")])
    assistant.ask()
    try await until("image answer completed") { !assistant.generating }
    assistant.beginFollowUp(to: assistant.replies.first!)
    assistant.draft = "这个数怎么来的？"; assistant.ask()
    try await until("image follow-up completed") { !assistant.generating }
    expect(MeetingTransport.observed.last?.images == 1 && MeetingTransport.observed.last?.texts.joined().contains("请解释图上的数值") == true, "follow-up retains the original image and question")
    assistant.generate()
    assistant.profile = .quiz
    await Task.yield()
    expect(!assistant.generating && assistant.replies.isEmpty && assistant.question == nil && assistant.menuBarReply == nil, "switching modes cancels a running meeting answer")
    assistant.quizUsesDocuments = false
    assistant.flashFallback = true
    assistant.selectedModels = [.flashLite, .hydrogen, .neon]
    assistant.draft = "quiz-source-fixture"
    assistant.ask()
    try await until("quiz finishes after a 429 fallback") { !assistant.generating }
    expect(assistant.quizResults.menuTitle(budget: 44) == "B′ · C · D",
           "a real 429 response in the fixture marks the original quiz position without showing model names")
    expect(assistant.primaryCopyTarget?.text == "C" && assistant.menuBarReply?.model == .hydrogen,
           "primary answer matches the preferred actual model after fallback")
    MeetingTransport.releaseCaches()
}
