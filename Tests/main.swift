import AppKit
import SwaTex
import SwiftUI
var checks = 0
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() { fatalError(message) }
}
func segments(_ changes: [SegmentChange]) -> [CaptionSegment] {
    changes.compactMap { if case .upsert(let s) = $0 { return s }; return nil }
}
func texts(_ changes: [SegmentChange]) -> [String] { segments(changes).map(\.english) }
func feed(_ s: inout Segmenter, _ text: String, _ time: Double, final: Bool = false, u: Int = 0) -> [SegmentChange] {
    s.ingest(text, final: final, audio: time, utterance:u, now:time)
}
var s = Segmenter()
expect(texts(feed(&s,"The value is fifteen. Next",0)).isEmpty,"first partial must wait")
expect(s.tick(now:10).isEmpty,"timer must never confirm cached partial")
expect(feed(&s,"The value is fifteen. Next",0).isEmpty,"duplicate audio is not evidence")
let original = segments(feed(&s,"The value is fifteen. Next",0.6))
expect(original.map(\.english) == ["The value is fifteen."],"real repeated ASR update confirms prefix")
let correction = segments(feed(&s,"The value is fifty. Next example.",1,final:true))
expect(correction.count == 1 && correction[0].id == original[0].id && correction[0].revision == 1,"final correction retains ID")
expect(correction[0].english == "The value is fifty. Next example.","correction replaces suffix without duplicates")
expect(feed(&s,"The value is fifty. Next example.",1,final:true).isEmpty,"duplicate final ignored")

s = Segmenter()
expect(texts(feed(&s,"Well, I feel like if you're going to invest",0,final:true)).isEmpty,"unpunctuated endpoint held")
expect(texts(feed(&s,"So much in building AI",0.5,final:true,u:1)).isEmpty,"merge across endpoint")
let merged = texts(feed(&s,"then people should understand your values.",1,final:true,u:2))
expect(merged == ["Well, I feel like if you're going to invest So much in building AI then people should understand your values."],"carry must be lossless")
for input in ["Yes.","No!","Why?","The result is correct. We can proceed.","The signal drops. We should stop.","The value is 3. Next example.","The value is 3.14. Next example."] {
    var t = Segmenter()
    // Short "." sentences are held for the next utterance and saved on stop.
    let result = texts(feed(&t,input,0,final:true)) + texts(t.tick(now:1,force:true))
    expect(result.joined(separator:" ") == input,"no loss for \(input)")
    expect(result.count == (input.contains("Next") || input.contains("We ") ? 2 : 1),"natural boundaries: \(input) -> \(result)")
}
s = Segmenter()
_ = feed(&s,"Well",0,final:true)
expect(texts(feed(&s,"well, this works.",1,final:true,u:1)) == ["Well well, this works."],"do not delete real repeated words")
s = Segmenter()
_ = feed(&s,"A longer phrase that never gets any punctuation at all",0,final:true)
expect(s.tick(now:3).isEmpty,"endpoint waits for continuation")
expect(texts(s.tick(now:4.1)) == ["A longer phrase that never gets any punctuation at all"],"endpoint bounded flush")
expect(s.tick(now:5).isEmpty,"flush once")
s = Segmenter()
_ = feed(&s,"An unfinished hypothesis",0)
expect(texts(s.tick(now:1,force:true)) == ["An unfinished hypothesis"],"stop saves last partial")
expect(s.tick(now:2,force:true).isEmpty,"stop idempotent")
s = Segmenter()
_ = feed(&s,"First full sentence. Second full sentence. Third",0)
let first = segments(feed(&s,"First full sentence. Second full sentence. Third",0.6))
let second = segments(feed(&s,"First full sentence. Second full sentence. Third",1.2))
expect(first.count == 1 && second.count == 1,"multiple stable sentences")
let changes = feed(&s,"Replacement.",1.4,final:true)
expect(segments(changes).first?.id == first.first?.id,"cross-boundary correction keeps earliest ID")
expect(changes.contains { if case .remove(let id) = $0 { return id == second.first?.id }; return false },"obsolete suffix removed")

s = Segmenter()
_ = feed(&s,"The derivative tells us how quickly",0)
expect(feed(&s,"The derivative tells us how quickly a function",2.1).isEmpty,"never cut unpunctuated speech on a timer budget")
expect(texts(feed(&s,"The derivative tells us how quickly a function changes.",3,final:true)) == ["The derivative tells us how quickly a function changes."],"complete context reaches translator")
s = Segmenter()
_ = feed(&s,"When we train the model with a judge as reward, the",0)
expect(feed(&s,"When we train the model with a judge as reward, the model",2.1).isEmpty,"short budget never splits at a comma")
expect(texts(feed(&s,"When we train the model with a judge as reward, the model learns",4.1)) == ["When we train the model with a judge as reward,"],"stable clause boundary is a latency fallback")
s = Segmenter()
_ = feed(&s,"The judge's reward keeps rising, but the",0)
expect(feed(&s,"The judge's reward keeps rising, but the real",4.1).isEmpty,"a short clause is not a translation unit")
s = Segmenter()
_ = feed(&s,"We can proceed with the plan, and this is fine for now, so the",0)
expect(texts(feed(&s,"We can proceed with the plan, and this is fine for now, so the rest",4.1)) == ["We can proceed with the plan, and this is fine for now,"],"latest stable clause gives the most context")
s = Segmenter()
expect(texts(feed(&s,"Um. And that gap is reward hacking. So",0,final:true)) == ["Um. And that gap is reward hacking."],"filler sentence joins the next one")
s = Segmenter()
expect(texts(feed(&s,"Okay. Next slide. From the previous paper.",0,final:true)) == ["Okay. Next slide.","From the previous paper."],"short fillers merge until the unit is long enough")
s = Segmenter()
expect(texts(feed(&s,"Is that okay? Right? Now our question.",0,final:true)) == ["Is that okay?","Right?","Now our question."],"questions always stand alone")
s = Segmenter()
_ = feed(&s,"So. Having flaws is different. Next",0)
expect(texts(feed(&s,"So. Having flaws is different. Next",0.6)) == ["So. Having flaws is different."],"live partials merge a filler forward too")
s = Segmenter()
expect(texts(feed(&s,"What are the issues you're having? So",0,final:true)) == ["What are the issues you're having?"],"sentence released at endpoint")
expect(s.tick(now:5).isEmpty,"dangling function word is not translated alone")
expect(texts(feed(&s,"please start early.",6,final:true,u:1)) == ["So please start early."],"dangling word joins its continuation")
s = Segmenter()
_ = feed(&s,"Right? And",0,final:true)
expect(texts(s.tick(now:1,force:true)) == ["And"],"stop still saves a short carry")
for input in ["Dr. Smith is here.", "The value is 3.14.", "She said \"Yes.\" Next example."] {
    var t = Segmenter()
    expect((texts(feed(&t,input,0,final:true)) + texts(t.tick(now:1,force:true))).joined(separator:" ") == input,"abbreviations/quotes preserved")
}
// Long runs without punctuation must translate before the recognizer's final.
// Replay public changes in the same order used by history and the journal.
do {
    let firstClause = "the previous system worked well with smaller batches on this machine"
    let nextClause = "but we found a different result when we repeated the same experiment under a higher load"
    let line = firstClause + " " + nextClause
    var live = Segmenter()
    _ = feed(&live, line, 0)
    expect(live.tick(now: 8).isEmpty && feed(&live, line, 0).isEmpty, "a timer or stalled audio cannot confirm unpunctuated speech")
    let early = segments(feed(&live, line, 4.2))
    expect(early.map(\.english) == [firstClause] && live.preview == nextClause, "break before a contrast and keep its subject")
    let revision = line.replacingOccurrences(of: "smaller", with: "larger")
    expect(feed(&live, revision, 4.3).isEmpty, "a changed partial must stabilize again")
    let corrected = segments(feed(&live, revision, 5))
    expect(corrected.first?.id == early.first?.id && corrected.first?.revision == 1 &&
           corrected.first?.english.contains("larger") == true && live.preview == nextClause, "stable edits resume translation before final")

    let long = Array(repeating: line, count: 7).joined(separator: " ") + "."
    let chinese = String(repeating: "我们先在相同的硬件和输入长度下比较两种方法然后我们检查延迟的变化是否来自批次大小的差异", count: 4)
    func verify(_ input: String, step: Int, limit: Int, stop: Bool = false) {
        var stream = Segmenter()
        var output: [CaptionSegment] = []
        func consume(_ changes: [SegmentChange]) {
            for change in changes {
                switch change {
                case .remove(let id): output.removeAll { $0.id == id }
                case .upsert(let segment):
                    if let i = output.firstIndex(where: { $0.id == segment.id }) { output[i] = segment }
                    else { output.append(segment) }
                }
            }
        }
        let tokens = CaptionText.tokenize(input)
        if step > 0 {
            for i in stride(from: step, to: tokens.count, by: step) {
                consume(feed(&stream, CaptionText.render(tokens.prefix(i)), Double(i) / 4))
            }
            expect(output.count > 2, "long partials produce multiple translations in flight")
        }
        consume(feed(&stream, input, Double(tokens.count) / 4, final: !stop))
        consume(stream.tick(now: 100, force: true))
        expect(output.allSatisfy { (1...limit).contains(CaptionText.tokenize($0.english).count) }, "bounded caption size")
        expect(output.flatMap { CaptionText.tokenize($0.english) } == tokens, "no missing, invented or duplicate tokens on long input")
    }
    verify(long, step: 0, limit: 28)
    verify(long, step: 2, limit: 28)
    verify(long, step: 9, limit: 28, stop: true)
    verify(String(long.dropLast()), step: 0, limit: 28, stop: true)
    verify(chinese, step: 3, limit: 48)
    verify(chinese + "。", step: 0, limit: 48)
    let replaced = segments(feed(&live, long, 10, final: true))
    expect(replaced.first?.id == early.first?.id && replaced.first?.revision == 2 &&
           replaced.count > 5 && replaced.map(\.english).joined(separator: " ") == long, "a revised final cannot collapse the whole suffix into a single block")
}

// Deterministic edit cases after two committed sentences: replay the public
// changes exactly as the UI would, then compare against the authoritative final.
for final in ["", "First sentence.", "First sentence. Revised tail.",
              "Inserted first sentence. Second sentence. Third.",
              "First changed sentence. Third.",
              "First sentence. Second sentence. Third sentence."] {
    var t = Segmenter()
    var visible: [CaptionSegment] = []
    func apply(_ updates: [SegmentChange]) {
        for update in updates {
            switch update {
            case .upsert(let segment):
                if let index = visible.firstIndex(where: { $0.id == segment.id }) { visible[index] = segment }
                else { visible.append(segment) }
            case .remove(let id): visible.removeAll { $0.id == id }
            }
        }
    }
    apply(feed(&t,"First sentence. Second sentence. Third",0))
    apply(feed(&t,"First sentence. Second sentence. Third",0.6))
    apply(feed(&t,"First sentence. Second sentence. Third",1.2))
    apply(feed(&t,final,1.8,final:true))
    apply(t.tick(now:4,force:true))
    expect(visible.map(\.english).joined(separator:" ") == final,"authoritative edit must be lossless: \(final)")
}
s = Segmenter()
_ = feed(&s,"First unfinished phrase",0,final:true)
_ = feed(&s,"and its continuation",1,u:1)
expect(s.tick(now:3).isEmpty,"timer cannot flush carry separately from active continuation")
expect(texts(s.tick(now:3,force:true)) == ["First unfinished phrase and its continuation"],"stop retains cross-utterance carry")
expect(feed(&s,"late event",4,u:0).isEmpty,"old utterance cannot reappear")

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at:root) }
let journal = try TranscriptJournal(root:root)
let before = CaptionSegment(english:"Wrong.")
try journal.upsert(before); try journal.translated(before,chinese:"错误。",latency:0.1)
let after = CaptionSegment(id:before.id,english:"Right.",revision:1)
try journal.upsert(after)
try journal.translated(before,chinese:"迟到的旧译文",latency:0.2)
try journal.translated(after,chinese:"正确。",latency:0.2)
let saved = try String(contentsOf:journal.directory.appendingPathComponent("transcript.txt"),encoding:.utf8)
expect(saved.contains("Right.") && !saved.contains("Wrong.") && !saved.contains("迟到"),"journal rejects stale revisions")
// Suffix rewrite must equal a full rebuild in order, including removals and
// an earlier segment translated after a later one.
let ordered = try TranscriptJournal(root:root)
let a = CaptionSegment(english:"A."), b = CaptionSegment(english:"B."), c = CaptionSegment(english:"C.")
for x in [a,b,c] { try ordered.upsert(x) }
try ordered.translated(a,chinese:"甲",latency:0); try ordered.translated(c,chinese:"丙",latency:0)
try ordered.translated(b,chinese:"乙",latency:0)
let b1 = CaptionSegment(id:b.id,english:"B revised.",revision:1)
try ordered.upsert(b1); try ordered.translated(b1,chinese:"乙改",latency:0)
try ordered.remove(c.id)
let d = CaptionSegment(english:"D."); try ordered.upsert(d); try ordered.translated(d,chinese:"丁",latency:0)
try ordered.finish()
let orderedText = try String(contentsOf:ordered.directory.appendingPathComponent("transcript.txt"),encoding:.utf8)
let lines = orderedText.split(separator:"\n").filter { $0.hasPrefix("中文") }
expect(lines == ["中文: 甲","中文: 乙改","中文: 丁"],"journal suffix rewrite keeps order: \(lines)")
expect(!orderedText.contains("English: B.\n") && !orderedText.contains("C."),"journal drops revised and removed pairs")
var history = CaptionHistory()
history.upsert(before,limit:3); history.translate(id:before.id,chinese:"旧译文")
history.upsert(after,limit:3)
expect(history.entries.count == 1 && history.entries[0].chinese == nil && history.entries[0].english == "Right.","history revision invalidates Chinese")
// v3 cloud events use the same segmenter contract as the local bridge.
let cloudPartial = try JSONDecoder().decode(AssemblyAIMessage.self,from:Data(#"{"type":"Turn","turn_order":3,"end_of_turn":false,"transcript":"A new turn","words":[{"end":1200}]}"#.utf8))
expect(cloudPartial.turn?.type == "partial" && cloudPartial.turn?.utterance == 3 && cloudPartial.turn?.audio == 1.2,"cloud partial and word time mapping")
let cloudFinal = try JSONDecoder().decode(AssemblyAIMessage.self,from:Data(#"{"type":"Turn","turn_order":3,"end_of_turn":true,"turn_is_formatted":true,"transcript":"A new turn.","words":[{"end":1500}]}"#.utf8))
expect(cloudFinal.turn?.type == "final","cloud end_of_turn authoritative")
var cloudSegments = Segmenter()
let cp = cloudPartial.turn!, cf = cloudFinal.turn!
_ = cloudSegments.ingest(cp.text!,final:false,audio:cp.audio!,utterance:cp.utterance!,now:0)
expect(texts(cloudSegments.ingest(cf.text!,final:true,audio:cf.audio!,utterance:cf.utterance!,now:1)) == ["A new turn."],"cloud events use existing segmenter")
let heartbeat = try JSONDecoder().decode(AssemblyAIMessage.self,from:Data(#"{"type":"Heartbeat","total_audio_received_ms":3000}"#.utf8))
expect(heartbeat.turn == nil,"heartbeat never confirms partial")
let begin = try JSONDecoder().decode(AssemblyAIMessage.self,from:Data(#"{"type":"Begin","configuration":{"model":"universal-3-5-pro"}}"#.utf8))
expect(begin.configuration?.model == "universal-3-5-pro","model echo decoded")
var packer = PCM16Packetizer()
let floats: [Float] = Array(repeating:0,count:320)
let bytes = floats.withUnsafeBytes { Data($0) }
expect(packer.append(bytes).isEmpty,"20ms buffered, no undersized wire frames")
expect(packer.append(bytes).isEmpty,"40ms buffered")
let packet = packer.append(bytes)
expect(packet.count == 1 && packet[0].count == 1600,"60ms produces one 50ms packet")
expect(packer.finish()?.count == 1600 && packer.finish() == nil,"10ms tail flushed exactly once with zero padding")
let extreme: [Float] = [-2,-1,0,1,2,.nan,.infinity]
var clipping = PCM16Packetizer()
_ = clipping.append(extreme.withUnsafeBytes { Data($0) })
let clipped = clipping.finish()!
let samples = clipped.withUnsafeBytes { raw in (0..<7).map { Int16(littleEndian:raw.loadUnaligned(fromByteOffset:$0*2,as:Int16.self)) } }
expect(samples == [-32768,-32768,0,32767,32767,0,0],"PCM clipping and nonfinite protection")
let request = AssemblyAIProvider.request(key:"test-key-not-real")
expect(request.value(forHTTPHeaderField:"Authorization") == "test-key-not-real","raw header auth, no Bearer")
expect(request.url!.path == "/v3/ws" && !request.url!.absoluteString.contains("test-key"),"v3 endpoint, key never in URL")
expect(request.url!.absoluteString.contains("universal-3-5-pro"),"exact current model ID")
let cloudError = try JSONDecoder().decode(AssemblyAIMessage.self,from:Data(#"{"type":"Error","error_code":3008,"error":"Session expired"}"#.utf8))
expect(cloudError.error_code == 3008,"official error_code field")
expect(ModelStore.required(for:.local).map(\.sha256) == ["d9a01898d2a611c8764e23a1c2f45e70bbd5a425dc4de93692ac951dd603812d","bae6e591103654ff43ef0de7d1492f6e6df1f955505f6bb2cc52e86fc399a942"] && ModelStore.downloadBytes(for:.local) == 2_048_305_120,"English recognizer downloads Nemotron and Hy-MT3 only")
expect(ModelStore.required(for:.bilingual).map(\.fileName) == ["x-asr-zh-en-480ms-encoder.onnx","x-asr-zh-en-480ms-decoder.onnx","x-asr-zh-en-480ms-joiner.onnx","x-asr-zh-en-480ms-tokens.txt","Hy-MT3-1.8B-Q4_K_M.gguf"] && ModelStore.downloadBytes(for:.bilingual) == 1_963_028_878,"bilingual recognizer downloads X-ASR files in bridge argument order plus Hy-MT3")
expect(ModelStore.required(for:.assemblyAI).map(\.kind) == [.translation],"cloud recognition downloads only the translation model")
expect(ModelStore.catalog.allSatisfy { $0.sha256.count == 64 && $0.url.absoluteString.contains("/resolve/") && !$0.url.absoluteString.contains("/main/") },"every download is pinned to a revision and checksum")
// Chinese / mixed text from the bilingual recognizer.
expect(CaptionText.tokenize("The value is 3.14. Next") == ["The","value","is","3.14.","Next"],"English tokenizes as a whitespace split")
expect(CaptionText.tokenize("我们用 Python 写的。好吗？") == ["我","们","用","Python","写","的。","好","吗？"],"Chinese tokenizes per character with trailing marks attached")
expect(CaptionText.tokenize("他说“你好”，OK，下周") == ["他","说","“你","好”，","OK，","下","周"],"quotes and commas attach to neighbors")
for text in ["The value is 3.14. Next example.","我们用 Python 写的。好吗？","他说“你好”，OK，下周交 demo。"] {
    expect(CaptionText.render(CaptionText.tokenize(text)) == text,"render(tokenize) round-trips \(text)")
}
expect(CaptionText.isMostlyChinese("下周要交一个 demo") && !CaptionText.isMostlyChinese("Let's ship the demo 下周") && !CaptionText.isMostlyChinese("Hello"),"translation direction follows the dominant language")
var zh = Segmenter()
expect(texts(feed(&zh,"今天我们讨论一下这个 project 的进度。下周",0)).isEmpty,"Chinese first partial waits")
expect(texts(feed(&zh,"今天我们讨论一下这个 project 的进度。下周要交",0.6)) == ["今天我们讨论一下这个 project 的进度。"],"stable Chinese sentence commits at 。")
expect(zh.preview == "下周要交","Chinese preview shows the uncommitted tail without spaces")
let zhFinal = texts(feed(&zh,"今天我们讨论一下这个 project 的进度。下周要交一个 demo，大家有没有问题？",1.2,final:true))
expect(zhFinal == ["下周要交一个 demo，大家有没有问题？"],"final splits the remaining Chinese sentence")
zh = Segmenter()
expect(texts(feed(&zh,"好的。那我们开始吧",0,final:true)).isEmpty,"short Chinese filler sentence and unpunctuated tail are held")
expect(texts(zh.tick(now:1,force:true)) == ["好的。那我们开始吧"],"held Chinese text flushes losslessly")
zh = Segmenter()
expect(texts(feed(&zh,"请 Dr. Wang 讲一下。然后",0,final:true)) == ["请 Dr. Wang 讲一下。"],"English abbreviation inside Chinese does not close the sentence")
expect(EchoFilter.isEcho(local:"我们下周要交这个项目。", recentRemote:["我们下周要交这个项目"]),"Chinese echo of the other side is detected")
expect(!EchoFilter.isEcho(local:"我觉得这个方案不太行", recentRemote:["我们下周要交这个项目的 demo"]),"different Chinese speech is not echo")
var revisedPartial = Segmenter()
_ = revisedPartial.ingest("An old hypothesis",final:false,audio:1,utterance:0,now:0)
expect(revisedPartial.ingest("A revised hypothesis",final:false,audio:1,utterance:0,now:1).isEmpty,"same word timestamp cannot establish stability")
expect(revisedPartial.preview == "A revised hypothesis","latest cloud partial displayed even if word time unchanged")
let glossaryMatcher = GlossaryMatcher("AI = 人工智能\nmachine learning = 机器学习\nin = 错误匹配")
expect(glossaryMatcher.instructions(for:"Machine learning uses AI.").split(separator:"\n").count == 2,"compiled glossary matches case-insensitively with word boundaries")
expect(glossaryMatcher.instructions(for:"A thin model.").isEmpty,"glossary does not match inside a larger word")
let customGlossary = "machine learning = 自定义机器学习\ncourse-specific term = 课程专用译法"
let mergedGlossary = DefaultGlossary.merging(into:customGlossary)
expect(mergedGlossary.contains("course-specific term = 课程专用译法"),"glossary migration preserves custom entries")
expect(mergedGlossary.contains("FlashAttention = 闪速注意力") && mergedGlossary.contains("bounded concurrency = 有界并发"),"course glossary terms are appended")
expect(mergedGlossary.split(separator:"\n").filter { $0.lowercased().hasPrefix("machine learning =") }.count == 1,"glossary migration does not duplicate existing terms")
let transcriptTail = AnswerPrompt.recentTranscript(lines:["old line","", "So tell me about","a project you built"],partial:"recently",maxCharacters:50)
expect(transcriptTail == "So tell me about\na project you built\nrecently","assistant context keeps newest lines oldest-first within budget")
expect(AnswerPrompt.recentTranscript(lines:[],partial:"").isEmpty,"assistant context empty without transcript")
let longMeeting = (0..<600).map { "对方：这是会议里的第 \($0) 句话，说的是上线标准。" }
expect(AnswerPrompt.recentTranscript(lines:longMeeting,partial:"") == longMeeting.joined(separator:"\n"),"a long meeting reaches the assistant from its first line")
var geminiStream = GeminiClient.StreamState(chat: false), chatStream = GeminiClient.StreamState(chat: true)
expect((try? geminiStream.consume(#"{"candidates":[{"content":{"parts":[{"text":"hidden","thought":true},{"text":"I built "},{"text":"XueScribe."}]}}]}"#)) == "I built XueScribe.","SSE skips thought parts")
expect((try? geminiStream.consume(#"{"error":{"code":403,"message":"File x may not exist"}}"#)) == nil,"SSE error throws")
expect((try? chatStream.consume(#"{"choices":[{"delta":{"content":"34"}}]}"#)) == "34","chat visible delta")
expect((try? chatStream.consume(#"{"choices":[{"delta":{"reasoning_content":"let me think"}}]}"#)) == "","chat reasoning skipped")
expect((try? chatStream.consume(#"{"error":{"code":429,"message":"busy"}}"#)) == nil,"chat errors throw")
for (chat, payload, completed) in [
    (true, #"{"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}"#, true),
    (true, #"{"choices":[{"delta":{"content":"half"},"finish_reason":"length"}]}"#, false),
    (true, #"{"choices":[{"delta":{"content":"half"}}]}"#, false),
    (false, #"{"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}]}"#, true),
    (false, #"{"candidates":[{"content":{"parts":[{"text":"half"}]},"finishReason":"MAX_TOKENS"}]}"#, false),
    (false, #"{"candidates":[{"content":{"parts":[{"text":"half"}]}}]}"#, false),
    (false, #"{"promptFeedback":{"blockReason":"SAFETY"}}"#, false)
] {
    var state = GeminiClient.StreamState(chat: chat)
    _ = try state.consume(payload)
    expect(((try? state.finish()) != nil) == completed, "explicit stream finish: \(payload)")
}
var doneStream = GeminiClient.StreamState(chat:true)
_ = try doneStream.consume(#"{"choices":[{"delta":{"content":"ok"}}]}"#)
_ = try doneStream.consume("[DONE]")
expect((try? doneStream.finish()) != nil,"chat DONE is a protocol terminator")
expect((try? geminiStream.consume("{broken")) == nil,"malformed SSE payload cannot complete an answer")
expect(GeminiError.from(status:429,body:Data(#"[{"error":{"code":429,"message":"Quota exceeded"}}]"#.utf8)).message == "Quota exceeded","error bodies wrapped in an array are read")
let expiry = GeminiClient.parseTime("2026-10-21T18:38:18.709406029Z")
expect(expiry == ISO8601DateFormatter().date(from:"2026-10-21T18:38:18Z"),"nanosecond Google timestamps parse")
expect(AnswerModel.allCases == [.flashLite, .flash35, .flash, .helium, .neon, .deepseek],"model switcher keeps quiz preference order")
expect(AnswerModel.deepseek.isPartner && !AnswerModel.deepseek.supportsCache && !AnswerModel.deepseek.isDeepReasoning,"DeepSeek is a cache-less partner model without Gemini fallback")
expect(AnswerModel.deepseek.supportedThinking == [.minimal, .high] && AnswerModel.deepseek.defaultThinking == .high,"DeepSeek thinking is on/off and defaults to on")
expect(AnswerModel.deepseek.clampedThinking(.medium) == .high && AnswerModel.deepseek.clampedThinking(.minimal) == .minimal,"DeepSeek maps thinking levels onto on/off")
expect(AnswerModel.deepseek.thinkingTitle(.minimal) == "不思考" && AnswerModel.flash.thinkingTitle(.high) == "高","DeepSeek labels its thinking switch plainly")
expect(AnswerModel(rawValue:"deepseek-ai/deepseek-v4.1-flash-1017-maas") == .deepseek && AnswerModel.stored("deepseek-ai/deepseek-v4.1-flash-maas") == .deepseek,"DeepSeek selection survives a restart and migrates from the earlier MaaS checkpoint")
expect(KnowledgeFormat.geminiReadsNatively("application/pdf") && KnowledgeFormat.geminiReadsNatively("video/mp4") && KnowledgeFormat.geminiReadsNatively("image/png"),"Gemini keeps reading PDFs, media and common images raw")
expect(!KnowledgeFormat.geminiReadsNatively("application/vnd.openxmlformats-officedocument.presentationml.presentation") && !KnowledgeFormat.geminiReadsNatively("text/markdown") && !KnowledgeFormat.geminiReadsNatively("image/gif"),"Office files, Markdown and GIFs go to Gemini as converted content")
expect(DocumentText.slideText(#"<p:sld><a:p><a:r><a:t>Gradient &amp; loss</a:t></a:r></a:p><a:p><a:r><a:t>Step 2</a:t></a:r></a:p></p:sld>"#) == "Gradient & loss\nStep 2","slide XML becomes one line per paragraph")
expect(DocumentText.sharedStrings(#"<sst><si><t>Name</t></si><si><r><t>Sc</t></r><r><t>ore</t></r></si></sst>"#) == ["Name","Score"],"shared strings join their text runs")
expect(DocumentText.sheetText(#"<sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row><row r="2"><c r="A2" t="inlineStr"><is><t>Ann</t></is></c><c r="B2"><v>95</v></c></row></sheetData>"#,shared:["Name","Score"]) == "Name\tScore\nAnn\t95","sheet XML becomes tab-separated rows")
let docParts = DocumentText.parts(for:[("a.md",.text("abcdef")),("b.md",.text("ghij")),("c.mp3",.unsupported)],budget:8)
expect((docParts[0]["text"] as? String) == "[参考资料：a.md]\nabcdef","short documents are sent whole")
expect((docParts[1]["text"] as? String)?.hasPrefix("[参考资料：b.md]\ngh\n…") == true,"the document crossing the budget is truncated")
expect((docParts[2]["text"] as? String)?.contains("已跳过") == true,"unsupported formats are named but skipped")
let tmpDoc = FileManager.default.temporaryDirectory.appendingPathComponent("xuescribe-doc-test.md")
try? "# Notes\nPCA = 主成分分析".write(to: tmpDoc, atomically: true, encoding: .utf8)
expect(DocumentText.content(of: tmpDoc, mime: "text/markdown") == .text("# Notes\nPCA = 主成分分析"),"text documents are read as text")
expect(DocumentText.content(of: tmpDoc, mime: "audio/mpeg") == .unsupported,"audio is skipped for text-only models")
try? FileManager.default.removeItem(at: tmpDoc)
expect(AnswerModel.normalized([.helium, .flashLite, .flashLite]) == [.flashLite, .helium],"normalized selection deduplicates and orders fastest-first")
expect(AnswerModel.normalized([], fallback: [.flash]) == [.flash],"empty selection uses fallback")
expect(GeminiClient.modelPath("demo-project",.flash) == "projects/demo-project/locations/global/publishers/google/models/gemini-3.8-flash","Vertex model path supports 3.8 Flash")
expect(GeminiClient.modelPath("demo-project",.flashLite) == "projects/demo-project/locations/global/publishers/google/models/gemini-3.5-flash-lite","Vertex model path supports 3.5 Flash-Lite")
expect(AnswerModel.flashLite.supportsCache && AnswerModel.flash35.supportsCache && AnswerModel.flash.supportsCache,"Flash models support caching")
expect(GeminiClient.modelPath("demo-project", .helium) == "projects/demo-project/locations/global/publishers/google/models/gemini-helium", "Helium uses its unversioned Vertex ID")
expect(!AnswerModel.helium.supportsCache && AnswerModel.helium.isDeepReasoning && !AnswerModel.helium.isPartner, "Helium uses Gemini requests without explicit caches and supports Flash fallback")
expect(AnswerModel.helium.supportedThinking == [.minimal, .low, .medium, .high, .xhigh] && AnswerModel.helium.defaultThinking == .minimal, "Helium exposes all five thinking levels with a real-time default")
expect(AnswerModel.allCases.filter { $0 != .helium }.allSatisfy { $0.clampedThinking(.xhigh) == .high }, "the new thinking level does not change legacy model requests")
expect(AnswerModel.neon.rawValue == "gemini-4-neon" && !AnswerModel.neon.supportsCache && AnswerModel.neon.isDeepReasoning,"Neon is a cache-less reasoning model")
expect(AnswerModel.flashLite.clampedThinking(.minimal) == .minimal && AnswerModel.flash35.clampedThinking(.minimal) == .minimal,"3.5 models accept minimal thinking")
expect(AnswerModel.flash.clampedThinking(.minimal) == .low && AnswerModel.neon.clampedThinking(.minimal) == .low,"models without minimal thinking fall back to low")
expect(AnswerModel.neon.clampedThinking(.high) == .high && AnswerModel.flash.clampedThinking(.medium) == .medium,"supported thinking levels pass through")
do {
    let suite = UserDefaults(suiteName: "xuescribe.tests.thinking")!
    suite.removePersistentDomain(forName: "xuescribe.tests.thinking")
    suite.set(["gemini-helium", "gemini-4-hydrogen"], forKey: "selectedAnswerModels")
    expect(AnswerAssistant.loadSelectedModels(from:suite) == [.helium], "retired and current model entries merge without duplicate requests")
    suite.set(["gemini-4-hydrogen", "gemini-3.8-flash"], forKey: "selectedAnswerModels")
    expect(AnswerAssistant.loadSelectedModels(from:suite) == [.flash, .helium], "retired model selection migrates while retaining Flash")
    suite.set(["gemini-4-hydrogen": "medium"], forKey: "thinkingLevels")
    expect(AnswerAssistant.loadThinkingLevels(from:suite).isEmpty, "retired model settings do not override the Helium default")
    suite.set(["gemini-helium": "xhigh", "gemini-4-neon": "high", "gemini-bogus": "low", "gemini-3.8-flash": "nope"], forKey: "thinkingLevels")
    expect(AnswerAssistant.loadThinkingLevels(from: suite) == [.helium: .xhigh, .neon: .high],"saved thinking levels ignore unknown models and levels")
    suite.removePersistentDomain(forName: "xuescribe.tests.thinking")
}
expect(MenuBarAnswerLength.snippet("I'd   start with\nthe cache.", budget: 44) == "I'd start with the cache.","menu bar snippet flattens whitespace and keeps short answers whole")
let longSnippet = MenuBarAnswerLength.snippet("Honestly the main bottleneck was the database layer, so we added a read replica.", budget: 24)
expect(longSnippet.hasSuffix("…") && !longSnippet.contains("bottlen") || longSnippet == "Honestly the main…","menu bar snippet cuts at a word boundary: \(longSnippet)")
let cjkSnippet = MenuBarAnswerLength.snippet("我们当时主要的瓶颈在数据库这一层，所以加了只读副本。", budget: 24)
expect(cjkSnippet.count <= 12 && cjkSnippet.hasSuffix("…"),"CJK characters count double in the menu bar budget: \(cjkSnippet)")
expect(MenuBarAnswerLength.snippet("anything", budget: 0).isEmpty,"icon-only menu bar shows no text")
expect(AnswerPrompt.cleanQuizAnswer("B") == "B","quiz answer passes through")
expect(AnswerPrompt.cleanQuizAnswer("$\\boxed{497}$") == "497","quiz answer unwraps LaTeX boxed answers")
expect(AnswerPrompt.cleanQuizAnswer("\\frac{343}{216}") == "343/216","quiz answer turns LaTeX fractions into a/b")
expect(AnswerPrompt.cleanQuizAnswer("\\boxed{\\dfrac{7}{8}}") == "7/8","quiz answer handles nested boxed fractions")
expect(AnswerPrompt.mergeQuizAnswers(["A, B","a,b"]) == ["A, B"],"identical quiz answers merge despite case and spacing")
let liteC = ModelReply(model: .flashLite, text: "C"), flashB = ModelReply(model: .flash, text: "B")
let waitingFlash = ModelReply(model: .flash, generating: true)
let failedFlash = ModelReply(model: .flash, text: "discarded fragment", errorMessage: "连接中断")
let quizSplit = QuizResults([liteC, flashB])
expect(quizSplit.menuTitle(budget: 24) == "B · C" && quizSplit.lines.map(\.value) == ["B", "C"], "menu and floating quiz show only the answers, preferred position first")
expect(QuizResults([flashB, liteC]).menuTitle(budget: 24) == quizSplit.menuTitle(budget: 24), "arrival or selection order cannot reverse attribution")
expect(QuizResults([liteC, waitingFlash]).menuTitle(budget: 24) == "… · C", "slow model keeps its slot while a faster answer is visible")
expect(QuizResults([flashB, ModelReply(model: .flashLite, generating: true)]).menuTitle(budget: 24) == "B · …", "a late second answer leaves the first answer in place")
expect(QuizResults([liteC, ModelReply(model: .flash, text: "C", generating: true)]).menuTitle(budget: 24) == "C… · C", "a matching streaming prefix does not imply consensus")
expect(QuizResults([liteC, ModelReply(model: .flash, text: "c")]).menuTitle(budget: 24) == "c", "settled agreement shows one answer in the preferred model's spelling")
expect(QuizResults([flashB, liteC, ModelReply(model: .neon, text: "C")]).menuTitle(budget: 44) == "C · B · C", "partial agreement preserves all three positions")
expect(QuizResults([liteC, failedFlash]).menuTitle(budget: 24) == "! · C", "failure keeps its position and discards partial text")
expect(QuizResults([liteC, failedFlash, ModelReply(model: .neon, generating: true)]).menuTitle(budget: 44) == "… · ! · C", "pending, failed, and successful models remain distinguishable")
expect(QuizResults([waitingFlash]).menuTitle(budget: 24) == "…" && QuizResults([]).menuTitle(budget: 24, notice: true) == "!", "empty and pre-answer error states remain visible")
expect(QuizResults([liteC]).menuTitle(budget: 24) == "C" && quizSplit.menuTitle(budget: 0).isEmpty, "single-model and icon-only modes stay compact")
expect(quizSplit.menuTitle(budget: 24, notice: true) == "B · C !", "an unrelated composer error preserves answer attribution")
let fallback = ModelReply(model: .neon, text: "D", answeredBy: .flash, fellBack: true)
let substitution = QuizResults([fallback, ModelReply(model: .helium, text: "B")])
expect(substitution.menuTitle(budget: 44) == "D′ · B" && substitution.lines.map(\.value) == ["D′", "B"], "substitution marks the requested position without moving it or naming a model")
expect(substitution.preferredReply?.model == .helium, "copy still prefers the actual higher-priority model")
expect(QuizResults([fallback]).menuTitle(budget: 24) == "D′" && substitution.replies.first?.effectiveTitle == "Gemini 3.8 Flash（Neon 繁忙）", "single fallback stays discreet while the expanded detail identifies both models")
let waitingFallback = ModelReply(model: .neon, generating: true, answeredBy: .flash, fellBack: true)
expect(QuizResults([waitingFallback, waitingFlash]).menuTitle(budget: 24) == "…", "all waiting shows one mark even during substitution")
expect(QuizResults([waitingFallback, liteC]).menuTitle(budget: 24) == "… · C", "a fallback waiting for its first token preserves its position")
expect(QuizResults([fallback, ModelReply(model: .flashLite, text: "D")]).menuTitle(budget: 24) == "D", "agreement from distinct actual models collapses after a fallback")
expect(QuizResults([fallback, ModelReply(model: .helium, text: "D", answeredBy: .flash, fellBack: true)]).menuTitle(budget: 24) == "D′", "two identical fallback replies from the same actual model retain one substitution mark")
let six = QuizResults(zip(AnswerModel.allCases, ["A", "B", "C", "D", "E", "F"]).map { ModelReply(model: $0, text: $1) })
expect(six.menuTitle(budget: 24) == "F · E · D · C · B · A", "six disagreeing models fit a short menu bar as bare letters")
expect(six.menuTitle(budget: 11) == "F·E·D·C·B·A", "a narrow preview removes only spaces when all answers fit")
let longQuiz = QuizResults([ModelReply(model: .flash, text: "这是一段非常长的关键词回答需要截断"), liteC])
expect(MenuBarAnswerLength.width(of: longQuiz.menuTitle(budget: 24)) <= 24 && longQuiz.menuTitle(budget: 24).hasSuffix("· C"), "a long answer cannot hide another model's letter")
let lengthy = QuizResults(AnswerModel.allCases.map { ModelReply(model: $0, text: "1. \($0.shortTitle)\n2. 较长的第二个答案") })
expect(lengthy.menuTitle(budget: 24).split(separator: "·").count == AnswerModel.allCases.count && lengthy.lines.allSatisfy { $0.answer.contains("\n2. ") }, "all model positions survive truncation and the floating view keeps the full multi-question answers")
for width in [1, 8, 24, 44, 72] {
    expect(MenuBarAnswerLength.width(of: lengthy.menuTitle(budget: width, notice: true)) <= width, "quiz preview respects the entire menu budget at \(width) units")
}
expect(AnswerPrompt.mergeQuizAnswers(["1, 23","12, 3"]).count == 2 && AnswerPrompt.mergeQuizAnswers(["1\n23","12\n3"]).count == 2, "distinct numeric blanks and multiple questions cannot look unanimous")
expect(AnswerPrompt.mergeQuizAnswers(["AC", "A, C", "a c", "A、C"]).count == 1, "equivalent option notation still collapses")
expect(MenuBarAnswerLength.statusTitle(answer:"Long answer",pending:false,failed:false,budget:44) == "Long answer", "conversation answers stay a single snippet")
expect(MenuBarAnswerLength.statusTitle(answer:"C",pending:true,failed:true,budget:44) == "C ! …", "conversation pending and failure marks remain available")
expect(AnswerPrompt.mergeQuizAnswers(["B","C","B"]) == ["B","C"],"different quiz answers stay in order without repeats")
expect(AnswerPrompt.mergeQuizAnswers(["","  ","42"]) == ["42"],"empty quiz answers are skipped")
expect(AnswerPrompt.mergeQuizAnswers(["A, C","A, D"]) == ["A, C","A, D"],"multi-choice answers with different options stay apart")
expect(AnswerPrompt.cleanQuizAnswer("  **B.**\n\n") == "B","quiz answer drops markdown, trailing period and blank lines")
expect(AnswerPrompt.cleanQuizAnswer("答案：A, C, D") == "A, C, D","quiz answer drops the answer prefix and keeps option separators")
expect(AnswerPrompt.cleanQuizAnswer("Answer: 1,500,000") == "1500000","quiz numbers lose thousands separators")
expect(AnswerPrompt.cleanQuizAnswer("1, 234") == "1, 234","multiple blanks keep their separators")
expect(AnswerPrompt.cleanQuizAnswer("-3.75") == "-3.75" && AnswerPrompt.cleanQuizAnswer("42。") == "42","quiz numbers keep decimals and lose a trailing full stop")
expect(AnswerPrompt.cleanQuizAnswer("1. B\n\n2. A, C") == "1. B\n2. A, C","several questions stay one per line")
expect(AnswerPrompt.cleanQuizAnswer("```\n梯度消失\n```") == "梯度消失","quiz answer drops code fences")
expect(GeminiError(status:403,message:"You do not have permission to access the File abc or it may not exist.").isMissingFile,"expired file reference detected")
expect(!GeminiError(status:403,message:"Permission denied: API key").isMissingFile,"key errors are not file errors")
var knowledge = KnowledgeDocument(id:UUID(),name:"cv.pdf")
expect(knowledge.needsUpload(),"new file needs upload")
knowledge.remoteURI = "https://example.invalid/files/a"; knowledge.expiresAt = Date().addingTimeInterval(47*3600)
expect(!knowledge.needsUpload(),"fresh file reference is reused")
knowledge.expiresAt = Date().addingTimeInterval(10*60)
expect(knowledge.needsUpload(),"nearly expired reference is refreshed")
expect(AnswerPrompt.system(base:"BASE",custom:"  ") == "BASE","blank custom prompt adds nothing")
expect(AnswerPrompt.system(base:"",custom:"Be brief").hasPrefix(AnswerPrompt.defaultSystem) && AnswerPrompt.system(base:"",custom:"Be brief").hasSuffix("Be brief"),"empty base falls back to default; custom appended last")
do {
    let domain = UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let existing: [PromptField: String] = [.base:"answerBasePrompt", .custom:"answerCustomPrompt",
        .short:"answerShortRule", .detailed:"answerDetailedRule", .quiz:"quizSystemPrompt"]
    for key in existing.values { defaults.set("saved " + key, forKey: key) }
    let before = PromptSettings(defaults: defaults)
    expect(existing.allSatisfy { before[$0.key] == "saved " + $0.value }, "all five previous prompt fields load in place")
    var prompts = before
    for field in PromptField.allCases { prompts[field] = "edited " + field.rawValue }
    prompts[.english] = ""
    prompts[.base] = "   "
    prompts.save(changesFrom: before, to: defaults)
    expect(PromptSettings(defaults: defaults) == prompts, "every prompt edit survives reloading including disabled optional rules")
    expect(prompts.system == AnswerPrompt.defaultSystem + "\n\n" + prompts[.custom], "blank base uses default and adds only the user's preference")
    expect(AnswerPrompt.meetingTail("brief", transcript:"对方：Why?", manual:nil, prompts:prompts) == "brief\n" + prompts[.liveAnswer], "optional cue stays disabled")
    expect(AnswerPrompt.meetingTail("brief", transcript:"对方：Why?", manual:"image", prompts:prompts) == "brief\nedited coding", "manual prompt adds only the coding rule to its length")
    prompts[.coding] = ""
    expect(AnswerPrompt.meetingTail("brief", transcript:"对方：Write some code", manual:"image", prompts:prompts) == "brief", "an emptied coding rule is switched off")
    prompts[.coding] = "edited coding"
    expect(prompts.translation("AI rocks", glossary:glossaryMatcher) == "edited glossaryIntro\nAI edited glossaryVerb 人工智能\nedited translate\n\nAI rocks", "translation uses the configured glossary and preserves source")
    expect(prompts.translation("No terms", glossary:glossaryMatcher) == "edited translate\n\nNo terms", "no empty glossary section")
    let docs = DocumentText.parts(for:[("a",.text("xyz")),("b",.text("q")),("c",.unsupported)],budget:2,prompts:prompts)
    let text = docs.compactMap { $0["text"] as? String }.joined()
    expect(["edited referencea", "xy\nedited truncated", "edited overBudget", "edited unsupported"].allSatisfy(text.contains), "all library labels are configurable")
    PromptSettings().save(changesFrom: prompts, to: defaults)
    expect(PromptField.allCases.allSatisfy { defaults.object(forKey:$0.key) == nil }, "reset removes overrides so future default improvements apply")
}
let bilingual = AnswerPrompt.splitTranslation("I built XueScribe in Swift.\n【中文翻译】\n我用 Swift 开发了雪笺。")
expect(bilingual.answer == "I built XueScribe in Swift." && bilingual.translation == "我用 Swift 开发了雪笺。","Gemini reply splits into answer and translation")
expect(AnswerPrompt.splitTranslation("I built XueScribe.\n【中文").answer == "I built XueScribe.","partly streamed marker stays hidden")
expect(AnswerPrompt.splitTranslation("我用 Swift 开发了雪笺。") == ("我用 Swift 开发了雪笺。",""),"Chinese answers have no translation")
expect(KnowledgeFormat.mimeType(for:URL(fileURLWithPath:"/x/Resume.DOCX")) == "application/vnd.openxmlformats-officedocument.wordprocessingml.document","office files map case-insensitively")
expect(KnowledgeFormat.mimeType(for:URL(fileURLWithPath:"/x/talk.mov")) == "video/quicktime" && KnowledgeFormat.mimeType(for:URL(fileURLWithPath:"/x/a.m4a")) == "audio/mp4","audio and video types")
expect(KnowledgeFormat.mimeType(for:URL(fileURLWithPath:"/x/Main.swift")) == "text/plain","unlisted source files go up as plain text")
expect(KnowledgeFormat.mimeType(for:URL(fileURLWithPath:"/x/old.doc")) == nil && KnowledgeFormat.mimeType(for:URL(fileURLWithPath:"/x/app.dmg")) == nil,"unsupported formats rejected")
let legacyLibrary = try JSONDecoder().decode([KnowledgeDocument].self,from:Data(#"[{"id":"7C1F2B9E-5D3A-4E8B-9A6C-2F1D0E3B4A5C","name":"cv.pdf"}]"#.utf8))
expect(legacyLibrary[0].mime == "application/pdf" && legacyLibrary[0].fileExtension == nil,"PDF-only libraries still load")
expect(GeminiError(status:403,message:"CachedContent not found (or permission denied)").isMissingCache,"expired context cache detected")
expect(GeminiError(status:400,message:"Cached content is too small. total_token_count=36, min_total_token_count=1024").isCacheTooSmall,"small libraries skip caching")
expect(AnswerPrompt.defaultSystem.contains(AnswerPrompt.translationMarker), "meeting prompt asks for the translation marker")
let heard = "So what was the main finding of your project and why does it matter"
expect(EchoFilter.isEcho(local:heard.lowercased() + "?", recentRemote:[heard]),"microphone repeating the other side is echo")
expect(!EchoFilter.isEcho(local:"The main finding is that loopholes need exposure", recentRemote:[heard]),"the user's own answer is not echo")
expect(!EchoFilter.isEcho(local:"yeah sure", recentRemote:["yeah sure"]),"short backchannels are never dropped as echo")
expect(!EchoFilter.isEcho(local:"what was the main finding of your project", recentRemote:[]),"no echo without recent remote speech")
var meeting = CaptionHistory()
let theirs = CaptionSegment(english:"What did you build?"), mine = CaptionSegment(english:"I built a caption app.")
meeting.upsert(theirs, speaker:.remote, limit:10); meeting.upsert(mine, speaker:.local, limit:10)
meeting.upsert(CaptionSegment(id:theirs.id, english:"What did you build there?", revision:1), limit:10)
expect(meeting.entries.map(\.speaker) == [.remote, .local] && meeting.entries[0].english == "What did you build there?","revisions keep the speaker")
let labeled = AnswerPrompt.recentTranscript(lines:meeting.entries.map { e in e.speaker.map { "\($0.label)：\(e.english)" } ?? e.english }, partial:"对方：and why")
expect(labeled == "对方：What did you build there?\n我：I built a caption app.\n对方：and why","AI context carries speaker labels")
expect(AnswerPrompt.defaultSystem.contains("「对方：」") && AnswerPrompt.defaultSystem.contains("「我：」"),"prompt explains speaker labels")
expect(AnswerPrompt.defaultSystem.contains("对方用什么语言问就用什么语言答") && !AnswerPrompt.defaultSystem.contains("一律用英文回答") && AnswerPrompt.defaultSystem.contains("优先回答我手动输入的问题或发的图片"),"prompt answers in the asker's language and keeps manual question priority")
expect(AnswerPrompt.defaultSystem.contains("严禁编造事实：涉及个人经历、项目细节、实验记录、数据或承诺时，只以对话和参考资料为准") &&
       AnswerPrompt.defaultSystem.contains("资料没提不代表我没做过"), "keep claims about actual work grounded")
expect(AnswerPrompt.defaultSystem.contains("结合专业知识给出判断和依据") &&
       AnswerPrompt.defaultSystem.contains("推断和实测结果要用自然的口吻区分开") &&
       !AnswerPrompt.defaultSystem.contains("只说无法确认"), "allow reasoned explanations without claiming experimental evidence")
expect(AnswerPrompt.defaultSystem.contains("当作听的人第一次接触") && AnswerPrompt.defaultSystem.contains("别说成我们已经做过"),
       "explain concepts plainly and keep usual practice apart from finished work")
let bareScreenshot = PromptField.imagesOnly.definition.text
expect(bareScreenshot.contains("用对方的语言代拟发言") && bareScreenshot.contains("用简体中文解释图片"),"a bare screenshot answers the other side, or is explained when nobody asked")
for (rule, sentences, chinese, english) in [(AnswerPrompt.defaultShortRule, "2–3 句", "60–90 字", "35–55 词"),
                                          (AnswerPrompt.defaultDetailedRule, "4–6 句", "130–200 字", "80–120 词")] {
    let tail = AnswerPrompt.meetingTail(rule, transcript: "对方：Why did it work?", manual: nil)
    expect([sentences, chinese, english].allSatisfy { tail.contains($0) }, "meeting request carries the mode's length targets")
    let request = AnswerPrompt.defaultSystem + tail
    expect(["第一行单独给核心结论", "18 字", "10 词"].allSatisfy { request.components(separatedBy: $0).count == 2 },
           "both modes include the shared opening rule exactly once")
}
let englishCue = AnswerPrompt.meetingTail("Short", transcript: "对方：你说什么？\n对方：Why now?\n我：Well...", manual: nil)
expect(englishCue.contains("answer in ENGLISH") && (AnswerPrompt.defaultSystem + englishCue).components(separatedBy: AnswerPrompt.translationMarker).count == 2, "English live questions get an explicit bilingual format")
expect(AnswerPrompt.meetingTail("Short", transcript: "对方（识别中）：这个 latency 包括网络吗", manual:nil).contains("只用简体中文"), "Chinese with a technical term stays Chinese")
expect(!AnswerPrompt.meetingTail("Short", transcript: "对方：Why now?", manual:"用中文解释").contains("answer in ENGLISH"), "manual prompt wins over transcript")
expect(AnswerPrompt.isUnfinished("对方：What happens if we remove the…") && AnswerPrompt.isUnfinished("对方（识别中）：如果去掉"), "incomplete objects do not produce a guess")
expect(!AnswerPrompt.isUnfinished("对方（识别中）：Why did you freeze the encoder") && !AnswerPrompt.isUnfinished("我：What happens if we remove the…"), "usable live questions and local fragments pass through")
for early in [
    "对方（识别中）：Why did you choose Redis instead of",
    "对方（识别中）：What is the time complexity of binary search and how did you",
    "对方：Can you explain the cache eviction policy and the…",
    "对方（识别中）：How would you test option A",
    "对方（识别中）：为什么要用缓存，如果我们把",
    "对方：这个项目最大的风险是什么？\n对方（识别中）：我想问一下",
    "我：We use a local cache.\n对方（识别中）：What happens if we remove the…"
] {
    expect(!AnswerPrompt.isUnfinished(early), "never discard a question because of its last words: \(early)")
    let tail = AnswerPrompt.meetingTail("Short", transcript: early, manual: nil)
    expect(tail.contains(AnswerPrompt.liveAnswerRule) && !tail.contains("incomplete one") && !tail.contains("未说完时"), "early answers get the same intent rule in either language")
}
expect(!AnswerPrompt.defaultSystem.contains(AnswerPrompt.unfinished) && AnswerPrompt.defaultSystem.contains(AnswerPrompt.idle), "reserve the idle status for no pending request")
expect(!AnswerPrompt.meetingTail("Detailed", transcript:"对方：What if we", manual:"").contains(AnswerPrompt.liveAnswerRule), "image-only tasks do not inherit the transcript cue")
expect(AnswerPrompt.meetingTail("Short", transcript:"对方：Why now?\n我：Because...\n对方：这个指标是多少", manual:nil).contains("只用简体中文"), "unpunctuated new question overrides old language")
expect(AnswerPrompt.meetingTail("Short", transcript:"对方：How long did it take?\n对方：嗯", manual:nil).contains("answer in ENGLISH"), "filler does not switch language")
// Coding problems get an approach and code, in meeting mode only.
let codingRule = PromptField.coding.definition.text
expect(["核心思路", "完整代码（不受字数限制）", "``` 代码块", "没指定默认用 Python 3", "时间复杂度和空间复杂度"].allSatisfy(codingRule.contains), "coding rule asks for an approach, runnable code and complexity")
expect(!AnswerPrompt.quizSystem.contains("代码") && !AnswerPrompt.defaultSystem.contains("算法题"), "quiz and the shared meeting prompt do not carry the coding rule")
for manual in ["", "给定一个整数数组 nums 和目标值 target，返回两数之和的下标"] {
    expect(AnswerPrompt.meetingTail("Detailed", transcript: "对方：Why now?", manual: manual) == "Detailed\n" + codingRule, "a screenshot or typed question may be a coding problem")
}
for posed in ["对方：Can you write a function that returns the indices of the two numbers?",
              "对方：Let me give you an algorithm question.\n对方：You have some courses, and pairs a, b.\n对方（识别中）：How would you order them",
              "对方：那来做一道题，给你一个数组，每个元素是柱子的高度，问能接多少水？", "对方：写SQL查一下每个部门工资最高的人"] {
    let tail = AnswerPrompt.meetingTail("Short", transcript: posed, manual: nil)
    expect(tail.contains(codingRule) && tail.hasSuffix(AnswerPrompt.liveAnswerRule), "a problem posed aloud gets the coding rule: \(posed)")
}
for ordinary in ["对方：Why did you freeze the encoder?", "对方：这个指标是怎么算出来的？", "我：I wrote the code last week.\n对方：How long did it take?"] {
    expect(!AnswerPrompt.meetingTail("Short", transcript: ordinary, manual: nil).contains(codingRule), "ordinary questions go out unchanged: \(ordinary)")
}
let solution = "用哈希表一次遍历。\n边走边查差值。\n\n```python\ndef two_sum(nums, target):\n    seen = {}\n\n    return []\n```\n时间复杂度 O(n)。"
expect(AnswerPrompt.parts(of: solution) == [AnswerPart(text: "用哈希表一次遍历。\n边走边查差值。", language: nil),
                                            AnswerPart(text: "def two_sum(nums, target):\n    seen = {}\n\n    return []", language: "python"),
                                            AnswerPart(text: "时间复杂度 O(n)。", language: nil)], "code is split from prose with its indentation and blank lines intact")
var streamed = "", widest = 0
for character in solution {
    streamed.append(character)
    let parts = AnswerPrompt.parts(of: streamed)
    expect(!parts.contains { $0.text.contains("`") } && parts.count >= widest, "no part of a fence shows and no block disappears while streaming: \(streamed.suffix(12))")
    widest = parts.count
}
expect(AnswerPrompt.parts(of: "```\nx = 1") == [AnswerPart(text: "x = 1", language: "")], "an unfinished block without a language is already code")
expect(AnswerPrompt.parts(of: "```sql\nSELECT 1\n``` 复杂度 O(1)").last == AnswerPart(text: "复杂度 O(1)", language: nil), "words after a closing fence are kept")
for plain in ["F1 is `0.91`, not 0.9.", "暂无待答问题", "第一句。\n\n第二句。", "写成 ```O(n)``` 也行"] {
    expect(AnswerPrompt.parts(of: plain) == [AnswerPart(text: plain, language: nil)], "answers without a code block stay as they were: \(plain)")
}
expect(AnswerPrompt.parts(of: "").isEmpty && AnswerPrompt.parts(of: "\n ").isEmpty, "nothing to show before the first word")
expect(AnswerPrompt.parts(of: "1. 这样写：\n   ```python\n   def f():\n       return 1\n   ```\n2. 再测一遍") ==
       [AnswerPart(text: "1. 这样写：", language: nil), AnswerPart(text: "def f():\n    return 1", language: "python"), AnswerPart(text: "2. 再测一遍", language: nil)],
       "code inside a list copies without the list's indentation, so Python still runs")

// Models write Markdown whether asked to or not: its symbols become formatting, every other character stays.
func formatted(_ text: String) -> String {
    Markdown.runs(text).map {
        let mark = $0.italic ? "/" : $0.struck ? "~" : ""
        return ($0.bold ? "[" : mark) + ($0.code ? "‹\($0.text)›" : $0.text) + ($0.bold ? "]" : mark) + ($0.link.map { "<\($0)>" } ?? "")
    }.joined()
}
for (written, shown) in [
    ("务必**先查再存**，避免重复（如 `[3, 3]`）", "务必[先查再存]，避免重复（如 ‹[3, 3]›）"),
    ("**错误原因：**循环条件漏掉了等于号", "[错误原因：]循环条件漏掉了等于号"),
    ("用 HashMap**存**数值", "用 HashMap[存]数值"),
    ("**BFS**(Breadth-First Search) 和 **DFS**", "[BFS](Breadth-First Search) 和 [DFS]"),
    ("The **key idea** is a hash map.", "The [key idea] is a hash map."),
    ("**用 `a**b` 算**，再取模", "[用 ][‹a**b›][ 算]，再取模"),
    ("**时间 $O(n^2)$**，空间 \\(O(1)\\)", "[时间 ][O(n²)]，空间 O(1)"),
    ("暴力是 2**n，**会超时**", "暴力是 2**n，[会超时]"),
    ("**复杂度 2**n 太慢**，要剪枝", "[复杂度 2**n 太慢]，要剪枝"),
    ("看 *Attention Is All You Need* 这篇", "看 /Attention Is All You Need/ 这篇"),
    ("价格\\$5，变量 max\\_len", "价格$5，变量 max_len"),
    ("见[官方文档](https://example.com/a)，~~旧写法~~不用了", "见官方文档<https://example.com/a>，~旧写法~不用了"),
] { expect(formatted(written) == shown, "Markdown becomes formatting: \(written) → \(formatted(written))") }
for literal in ["复杂度是 2**n 和 3**n", "(a+b)**2 + (c+d)**2", "(n-1)*(k+1)*(m+1)", "时间 O(n*m*k)，空间 O(n)", "在 __init__ 里建表，变量叫 left_max_len",
                "def f(*args, **kwargs)", "指针 *p 和 *q", "5 * 3 * 2 = 30", "成本从 $5 降到 $3", "$5、$6 或者 $7", "预算 $3M，实际 $2.5M", "$HOME/$USER 目录",
                "C:\\new\\test", "x < y && y > z", "|S| + |T|", "取 arr[i](j)", "大约 ~5 分钟，~10 个"] {
    expect(Markdown.runs(literal) == [.init(text: literal)], "code, sums and prices are not markup: \(literal) → \(formatted(literal))")
}
for (tex, typed) in [
    ("O(n^2)", "O(n²)"), ("O(n\\log n)", "O(n log n)"), ("O(\\log\\log n)", "O(log log n)"), ("O(\\min(n, \\Sigma))", "O(min(n, Σ))"), ("O(\\frac{N}{k})", "O(N/k)"),
    ("\\frac{a + b}{2}", "(a + b)/2"), ("\\frac{QK^T}{\\sqrt{d_k}}", "QKᵀ/√dₖ"), ("2^{n-1}", "2ⁿ⁻¹"), ("2^{\\log n}", "2^(log n)"), ("\\log_2 n", "log₂ n"), ("2^10", "2^10"),
    ("C \\le 128", "C ≤ 128"), ("b \\to a", "b → a"), ("O(\\text{max\\_len})", "O(max_len)"), ("max_len", "max_len"), ("d_{model}", "d_model"), ("\\hat{y}", "hat(y)"),
    ("\\{x \\mid x > 0\\}", "{x | x > 0}"), ("\\theta_{t+1} = \\theta_t - \\eta \\nabla L(\\theta_t)", "θₜ₊₁ = θₜ - η ∇L(θₜ)"),
    ("\\begin{bmatrix} a & b \\\\ c & d \\end{bmatrix}", "[a b; c d]"), ("f = \\begin{cases} x, & x > 0 \\\\ 0, & x \\le 0 \\end{cases}", "f = {x, x > 0; 0, x ≤ 0"),
] { expect(Markdown.formula(tex) == typed, "formula as one would type it: \(tex) → \(Markdown.formula(tex))") }
let notes = "## 解法\n先查表。\n再更新。\n\n- **哈希表**：存下标\n  接着上一行\n  - 命中就返回\n- 链表\n1. 先查\n\n| 方案 | 时间 |\n|---|---|\n| 暴力 | $O(n^2)$ |\n\n> 可以直接说\n> 这两句\n---\n结束"
expect(Markdown.blocks(notes) == [
    .heading(2, "解法"), .text("先查表。\n再更新。"), .item(marker: "•", depth: 0, text: "**哈希表**：存下标\n接着上一行"), .item(marker: "•", depth: 1, text: "命中就返回"),
    .item(marker: "•", depth: 0, text: "链表"), .item(marker: "1.", depth: 0, text: "先查"), .table([["方案", "时间"], ["暴力", "$O(n^2)$"]]), .quote([.text("可以直接说\n这两句")]), .rule, .text("结束"),
], "headings, lists, tables, quotes and rules are told apart")
for literal in ["第一句。\n\n第二句。", "3.5 倍的提升", "#1 的方案最稳", "-5 到 10 之间", "> 3 就报警", "a | b | c", "|S| + |T| 是总长\n|S| 更小", "2024. 那一年", "**先说结论**\n再说原因"] {
    expect(Markdown.blocks(literal) == [.text(literal)], "ordinary lines stay one selectable text: \(literal)")
}
for (written, blocks) in [
    ("核心公式：\n$$\n\\frac{a}{b}\n$$\n其中 a 是分子。", [.text("核心公式："), .formula("\\frac{a}{b}", depth: 0), .text("其中 a 是分子。")]),
    ("定义为 \\[x = 1\\]。", [.text("定义为"), .formula("x = 1", depth: 0)]),
    ("1. 定义：\n   $$x = 1$$\n   其中 x 是输入\n2. 求导", [.item(marker: "1.", depth: 0, text: "定义："), .formula("x = 1", depth: 1), .item(marker: "", depth: 0, text: "其中 x 是输入"), .item(marker: "2.", depth: 0, text: "求导")]),
    ("- $$a$$\n2. $$b$$\n\n> 引用：\n> $$c$$\n> 再说", [.item(marker: "•", depth: 0, text: "$$a$$"), .item(marker: "2.", depth: 0, text: "$$b$$"), .quote([.text("引用："), .formula("c", depth: 0), .text("再说")])]),
    ("损失 $$L = 1$$，越小越好。", [.text("损失 $$L = 1$$，越小越好。")]), ("写成 `$$x$$` 就行", [.text("写成 `$$x$$` 就行")]),
    ("| 概率 | 写法 |\n|:--|--:|\n| $P(A|B)$ | `a|b` 或 x\\|y |\n| $$L$$ | |", [.table([["概率", "写法"], ["$P(A|B)$", "`a|b` 或 x|y"], ["$$L$$", ""]])]),
    ("> 步骤：\n> - 先查\n\n- [x] 写完\n- [ ] 没测", [.quote([.text("步骤："), .item(marker: "•", depth: 0, text: "先查")]), .item(marker: "☑", depth: 0, text: "写完"), .item(marker: "☐", depth: 0, text: "没测")]),
] as [(String, [Markdown.Block])] { expect(Markdown.blocks(written) == blocks, "formulas, tables and nesting: \(written) → \(Markdown.blocks(written))") }

// While an answer arrives, markup that is only half there is completed or held back: whatever shows up stays.
for (arriving, shown) in [
    ("用**哈希", "用**哈希**"), ("用 `dict", "用 `dict`"), ("先看 $E = m", "先看"), ("- **$x", ""), ("结论。\n##", "结论。\n"), ("对比：\n| 方案 | 时", "对比：\n"),
    ("对比：\n| 方案 | 时间 |\n|", "对比：\n"), ("公式：\n$$\\frac{a}", "公式：\n"), ("即 $$x$$", "即"), ("即 $$x$$ 时", "即 $$x$$ 时"), ("见 [文档](https://exa", "见"), ("成本 $5 起", "成本 $5 起"), ("2**n 太慢", "2**n 太慢"),
] { expect(Markdown.settled(arriving) == shown, "half-written markup: \(arriving) → \(Markdown.settled(arriving))") }
func laidOut(_ blocks: [Markdown.Block]) -> String {
    blocks.map { block in
        switch block {
        case .text(let text), .heading(_, let text): return Markdown.plain(text)
        case .item(let marker, _, let text): return marker + " " + Markdown.plain(text)
        case .formula(let tex, _): return tex
        case .quote(let inner): return laidOut(inner)
        case .table(let rows): return rows.map { $0.map(Markdown.plain).joined(separator: "\t") }.joined(separator: "\n")
        case .rule: return "—"
        }
    }.joined(separator: "\n")
}
let arriving = notes + "\n\n1. **定义**：误差 $e = y - \\hat{y}$，费用 $5 起\n   $$\n   L = \\frac{1}{n} \\sum e^2\n   $$\n   其中 `n` 是样本数\n> 引用里 ~~旧版~~ 和 *注意*\n\n写成 $$F = \\frac{2PR}{P + R}$$ 来平衡两者。结论是 $$F \\le 1$$。\n\n| 损失 | 公式 |\n|---|---|\n| **MSE** | $$e^2$$ |\n最后一句。"
let arrived = laidOut(Markdown.blocks(arriving))
for length in 0...arriving.count {
    let sofar = laidOut(Markdown.blocks(Markdown.settled(String(arriving.prefix(length))))).trimmingCharacters(in: .whitespacesAndNewlines)
    expect(arrived.hasPrefix(sofar), "no symbol shows up just to turn into something else: \(sofar.suffix(20))")
}
for length in 0...notes.count {
    let sofar = String(notes.prefix(length)), kept = Markdown.preview(sofar).filter { $0.isLetter }
    expect(sofar.filter { $0.isLetter }.hasSuffix(kept), "a half-written answer only shows words it has: \(sofar.suffix(12))")
}
expect(Markdown.preview("**核心思路**\n用**哈希表**，`O(1)` 查找。\n\n```python\nx = 1\n```\n复杂度") == "用哈希表，O(1) 查找。", "the menu bar opens with the answer, not its title, symbols or code")
expect(Markdown.preview("### 核心思路\n\n- 用**哈希表**") == "• 用哈希表" && Markdown.preview("### 核心思路") == "核心思路" && Markdown.preview("") == "", "a title shows only until the answer follows")

// What the window draws: a first sentence that stands out, typeset formulas, real tables, and plain text when copied.
let drawnText = MarkdownText(prose: "用**哈希表**，查找是 $O(1)$。先查 `dict` 再存。\n- 要点\n\n| 方案 | 时间 |\n|---|---|\n| 暴力 | $O(n^2)$ |", size: 14, lead: true)
let drawn = drawnText.styled(), pane = AnswerTextView.make()
func font(_ words: String) -> NSFont? { drawn.attribute(.font, at: (drawn.string as NSString).range(of: words).location, effectiveRange: nil) as? NSFont }
expect(font("查找是") == .systemFont(ofSize: 14, weight: .semibold) && font("先查") == .systemFont(ofSize: 14) && font("dict")?.isFixedPitch == true, "the first sentence stands out, code keeps a monospaced face")
expect(drawn.copied == "用哈希表，查找是 $O(1)$。先查 dict 再存。\n• 要点\n方案\t时间\n暴力\t$O(n^2)$\n", "copied words are plain text, with TeX for formulas and tabs between cells: \(drawn.copied)")
pane.show(drawnText, selectable: true, text: drawnText.styled)
let paneSize = pane.size(for: ProposedViewSize(width: 300, height: nil))!
expect(paneSize.width == 300 && (105...116).contains(paneSize.height), "the pane is as tall as its text, without an empty line below a table: \(paneSize)")
pane.setSelectedRange(NSRange(location: 1, length: 3))
let longer = MarkdownText(prose: drawnText.prose + "\n\n再补一句。", size: 14, lead: true)
pane.show(longer, selectable: true, text: longer.styled)
expect(pane.selectedRange() == NSRange(location: 1, length: 3), "a selection survives the words that arrive after it")
let clipboard = NSPasteboard.withUniqueName()
clipboard.declareTypes(pane.writablePasteboardTypes, owner: nil)
expect(pane.writeSelection(to: clipboard, type: .string) && clipboard.string(forType: .string) == "哈希表" && clipboard.types?.contains(.rtf) == false, "only the words are copied, not the colors of this window")
clipboard.releaseGlobally()
for (tex, display) in [("\\frac{QK^T}{\\sqrt{d_k}}", true), ("\\begin{bmatrix} a & b \\\\ c & d \\end{bmatrix}", true), ("\\hat{y}_i", false), ("\\text{其中 } x \\ge 0", false)] {
    expect(Formula(tex, display: display).map { $0.width > 0 && $0.height > 0 } == true, "formulas are typeset: \(tex)")
}
expect(Formula("\\notacommand{x}", display: false) == nil && MarkdownText(prose: "看 $\\notacommand{x}$", size: 14).styled().string == "看 notacommand(x)", "a formula that cannot be typeset is written out")
let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
Formula("x^2", display: false)!.draw(at: NSPoint(x: 5, y: 10), size: 24, ink: .black)
NSGraphicsContext.current = nil
expect((0..<40).contains { y in (0..<60).contains { x in (canvas.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 } }, "a formula leaves ink")
expect(CTFontCopyPostScriptName(KaTeXFontProvider.shared.font(for: .mathItalic, size: 10)) as String == "KaTeX_Math-Italic", "the fonts of the formulas are found")

func colored(_ code: String, _ language: String) -> [String] {
    CodeColor.marks(in: code, language: language).map { color, range in
        ([(CodeColor.comment, "#"), (CodeColor.keyword, "K"), (CodeColor.text, "T"), (CodeColor.number, "N"), (CodeColor.call, "C")].first { $0.0 == color }?.1 ?? "?") + (code as NSString).substring(with: range)
    }
}
for (code, language, marks) in [
    ("def f(n):  # 说明\n    return n // 2 + g(\"a#b\")", "python", ["Kdef", "Cf", "## 说明", "Kreturn", "N2", "Cg", "T\"a#b\""]),
    ("SELECT MAX(x) FROM t -- 最大值", "sql", ["KSELECT", "CMAX", "KFROM", "#-- 最大值"]), ("int left = 0; // 左边", "cpp", ["Kint", "N0", "#// 左边"]), ("if x then f()", "", []), ("return 1", "text", []),
] { expect(colored(code, language) == marks, "code colors: \(code) → \(colored(code, language))") }
let decimalAnswer = "F1 stayed at 0.91. We measured it."
expect(AnswerPrompt.firstSentenceEnd(decimalAnswer, finished:false).map { String(decimalAnswer[..<$0]) } == "F1 stayed at 0.91.", "decimal point is not a sentence boundary")
expect(AnswerPrompt.firstSentenceEnd("F1 is 0.", finished:false) == nil && AnswerPrompt.firstSentenceEnd("够了。", finished:false) != nil, "streaming punctuation waits for uncertain decimals only")
expect(AnswerAssistant.preferredReply(in:[ModelReply(model:.flashLite,text:"Answer"), ModelReply(model:.flash,text:"暂无待答问题")])?.text == "Answer", "status cannot override an answer for copying")
// Echo gate: speech-like bursts (deterministic), 20 ms frames at 16 kHz.
func speechLike(seconds: Double, seed: UInt64, level: Float) -> [Float] {
    var state = seed, samples: [Float] = [], envelope: Float = 0
    for index in 0..<Int(seconds * 16000) {
        if index % 1600 == 0 { state = state &* 6364136223846793005 &+ 1442695040888963407; envelope = (state >> 33) % 3 == 0 ? 0 : Float((state >> 40) % 100) / 100 }
        samples.append(level * envelope * sin(Float(index) * 0.12))
    }
    return samples
}
func frames(_ samples: [Float]) -> [Data] { stride(from: 0, to: samples.count, by: 320).map { start in samples[start..<min(start + 320, samples.count)].withUnsafeBufferPointer { Data(buffer: $0) } } }
func gateRun(far: [Float], near: [Float]) -> (muted: Double, passed: Double, kept: Float, recentEvidence: Bool) {
    let gate = EchoGate(); let farFrames = frames(far), nearFrames = frames(near)
    var out = Data()
    for index in nearFrames.indices {
        let t = Double(index) * 0.02
        if index < farFrames.count { gate.noteFar(farFrames[index], at: t + 0.06) }
        gate.filterNear(nearFrames[index], at: t).forEach { out.append($0) }
    }
    gate.flush().forEach { out.append($0) }
    let s = gate.stats()
    return (s.muted, s.passed, EchoGate.rms(out) / max(EchoGate.rms(nearFrames.reduce(Data(), +)), 1e-9),
            gate.hasEcho(during: 3...5) && !gate.hasEcho(during: 9...10))
}
let farTalk = speechLike(seconds: 6, seed: 7, level: 0.3)
let echoOnly = Array(repeating: Float(0), count: 640) + farTalk.dropLast(640).map { $0 * 0.3 }
let echoResult = gateRun(far: farTalk, near: echoOnly)
expect(echoResult.muted > 4 && echoResult.kept < 0.2, "echo of the far end is muted (\(echoResult))")
let userTalk = speechLike(seconds: 6, seed: 99, level: 0.3)
let headphones = gateRun(far: farTalk, near: userTalk)
expect(headphones.muted < 0.5 && headphones.kept > 0.9, "independent speech passes while the far end talks (\(headphones))")
let quietFar = gateRun(far: Array(repeating: 0, count: farTalk.count), near: userTalk)
expect(quietFar.muted == 0 && quietFar.kept > 0.99, "nothing is muted while the far end is silent")
expect(echoResult.recentEvidence && !quietFar.recentEvidence, "text filtering requires measured echo in the relevant audio time range")
expect(abs(EchoGate.correlation([1,2,3,4],[2,4,6,8]) - 1) < 1e-9 && EchoGate.correlation([1,1,1],[1,2,3]) == 0, "envelope correlation")
// Real capture callbacks: an AVAudioEngine tap delivers >= 100 ms per buffer and
// ScreenCaptureKit 1024 frames at 48 kHz (341 samples at 16 kHz), stamped on arrival
// with jitter. The gate must not depend on the callback size.
func chunked(_ samples: [Float], size: Int) -> [(end: Int, data: Data)] {
    stride(from: 0, to: samples.count, by: size).map { start in
        let end = min(start + size, samples.count)
        return (end, samples[start..<end].withUnsafeBufferPointer { Data(buffer: $0) })
    }
}
func realisticGateRun(far: [Float], near: [Float]) -> (muted: Double, kept: Float, samples: Int) {
    let gate = EchoGate()
    var jitter: UInt64 = 42
    func next() -> Double { jitter = jitter &* 6364136223846793005 &+ 1442695040888963407; return Double(jitter >> 40) / Double(1 << 24) * 0.012 }
    let farEvents = chunked(far, size: 341).map { (time: Double($0.end) / 16000 + 0.06 + next(), data: $0.data, near: false) }
    let nearEvents = chunked(near, size: 1600).map { (time: Double($0.end) / 16000 + next(), data: $0.data, near: true) }
    var out = Data()
    for event in (farEvents + nearEvents).sorted(by: { $0.time < $1.time }) {
        if event.near { gate.filterNear(event.data, at: event.time).forEach { out.append($0) } }
        else { gate.noteFar(event.data, at: event.time) }
    }
    gate.flush().forEach { out.append($0) }
    let input = near.withUnsafeBufferPointer { Data(buffer: $0) }
    return (gate.stats().muted, EchoGate.rms(out) / max(EchoGate.rms(input), 1e-9), out.count / 4)
}
var micSignal = MicrophoneSignal()
expect(!micSignal.silent(since: 10, now: 14.9) && micSignal.silent(since: 10, now: 15), "missing mic callbacks get a five-second grace period")
[Float](repeating: 0, count: 1600).withUnsafeBufferPointer { micSignal.observe($0,now: 16) }
expect(micSignal.frames == 1600 && micSignal.peak == 0 && micSignal.silent(since: 10,now: 16), "a virtual microphone can deliver PCM with no signal")
[Float.nan, 0, -0.25].withUnsafeBufferPointer { micSignal.observe($0,now: 17) }
expect(micSignal.peak == 0.25 && !micSignal.silent(since: 10, now: 18), "valid microphone samples clear the warning")
expect(micSignal.silent(since: 10,now: 22), "a later stalled input is still detected")
let realEcho = realisticGateRun(far: farTalk, near: echoOnly)
expect(realEcho.muted > 4 && realEcho.kept < 0.2, "echo is muted with 100 ms microphone buffers (\(realEcho))")
expect(realEcho.samples == echoOnly.count, "the gate keeps every microphone sample, including a partial last frame")
let realHeadphones = realisticGateRun(far: farTalk, near: userTalk)
expect(realHeadphones.muted < 0.5 && realHeadphones.kept > 0.9, "independent speech passes with 100 ms buffers (\(realHeadphones))")
// A second path ~60 ms later and a gain limiter distort the speaker envelope.
var compressedLeak = echoOnly
for i in compressedLeak.indices {
    let reflection: Float = i >= 955 ? echoOnly[i - 955] : 0
    compressedLeak[i] = 0.027 * tanh(60 * (echoOnly[i] + 0.7 * reflection))
}
let reflected = realisticGateRun(far: farTalk, near: compressedLeak)
expect(reflected.kept < 0.2 && reflected.samples == farTalk.count, "suppress reflected and compressed playback (\(reflected))")
var interruption = echoOnly
for i in 32000..<64000 { interruption[i] += userTalk[i] }
let doubleTalk = realisticGateRun(far: farTalk, near: interruption)
expect(doubleTalk.kept > 0.9 && doubleTalk.muted > 2, "release the mic for an interruption and reacquire playback (\(doubleTalk))")
// NLTokenizer can close a sentence inside a whitespace-free token; boundaries
// must stay on token ends (these inputs used to crash finish()).
for input in ["Hello!!Hi there. Bye.", "3.Next item. Done.", "Ok?!Sure. Yes.", "It costs $3.50.Next.", "She said \"Yes.\"Next time."] {
    let tokens = CaptionText.tokenize(input)
    let boundaries = SentenceSplitter().lengths(tokens)
    expect(boundaries == boundaries.sorted() && Set(boundaries).count == boundaries.count && boundaries.allSatisfy { (1...tokens.count).contains($0) },
           "sentence boundaries stay on tokens: \(input) -> \(boundaries)")
    var t = Segmenter()
    let result = texts(feed(&t, input, 0, final: true)) + texts(t.tick(now: 1, force: true))
    expect(result.joined(separator: " ") == input, "glued punctuation is segmented losslessly: \(input) -> \(result)")
}
expect(SentenceSplitter().lengths(CaptionText.tokenize("Hello!!Hi there. Bye.")) == [2, 3], "sentence ends inside a token are skipped, real ones kept")
try await meetingScenarios(root: root)
print("PASS: \(checks) regression checks")
