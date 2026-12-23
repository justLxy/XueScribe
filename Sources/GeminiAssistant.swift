import AppKit
import Combine
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Display order also determines the reverse preference order for quiz answers.
/// Flash models support explicit caching. Reasoning models may fall back to 3.8 Flash on 429.
enum AnswerModel: String, CaseIterable, Identifiable, Codable, Hashable {
    case flashLite = "gemini-3.5-flash-lite"
    case flash35 = "gemini-3.5-flash"
    case flash = "gemini-3.8-flash"
    case helium = "gemini-helium"
    case neon = "gemini-4-neon"
    /// DeepSeek on Vertex AI Model-as-a-Service (OpenAI-compatible chat API, reads images).
    /// Latest Vertex serverless MaaS checkpoint (`1017`, Public Preview; `1214` is self-deploy only so far).
    case deepseek = "deepseek-ai/deepseek-v4.1-flash-1017-maas"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .flashLite: return "Gemini 3.5 Flash-Lite"
        case .flash35: return "Gemini 3.5 Flash"
        case .flash: return "Gemini 3.8 Flash"
        case .helium: return "Gemini Helium"
        case .neon: return "Gemini 4 Neon"
        case .deepseek: return "DeepSeek V4.1 Flash (1017)"
        }
    }
    var shortTitle: String {
        switch self {
        case .flashLite: return "3.5 Flash-Lite"
        case .flash35: return "3.5 Flash"
        case .flash: return "3.8 Flash"
        case .helium: return "Helium"
        case .neon: return "Neon"
        case .deepseek: return "DeepSeek"
        }
    }
    /// Use the app's existing model preference in reverse for quiz results.
    var quizPriority: Int { Self.allCases.firstIndex(of: self)! }
    var speedNote: String {
        switch self {
        case .flashLite: return "轻量快速 · 支持缓存"
        case .flash35: return "适合即时回答 · 支持缓存"
        case .flash: return "适合补充核对 · 响应时间波动较大 · 支持缓存"
        case .helium: return "实时回答推荐极简 · 不支持显式缓存"
        case .neon: return "深度推理（约 3–4 秒）· 不支持显式缓存"
        case .deepseek: return "深度思考（约 5–10 秒）· 能看截图 · 仅 Vertex · 资料按文字读取"
        }
    }
    var isDeepReasoning: Bool { self == .helium || self == .neon }
    var supportsCache: Bool { !isDeepReasoning && !isPartner }
    /// Not a Gemini model: served by Vertex's OpenAI-compatible endpoint, so no
    /// AI Studio, no context cache and no reference files.
    var isPartner: Bool { self == .deepseek }
    /// Defaults for interactive meetings. A user's per-model selection takes precedence.
    var defaultThinking: ThinkingLevel {
        switch self {
        case .helium: return .minimal
        case .deepseek: return .high
        default: return .low
        }
    }
    /// DeepSeek thinking is on/off only: "极简" sends no thinking, "高" turns it on.
    func thinkingTitle(_ level: ThinkingLevel) -> String {
        guard self == .deepseek else { return level.title }
        return level == .minimal ? "不思考" : "思考"
    }
    /// Short tag for reply cards and menus: "思考高", or "思考" / "不思考" for DeepSeek.
    func thinkingLabel(_ level: ThinkingLevel) -> String {
        self == .deepseek ? thinkingTitle(level) : "思考\(level.title)"
    }
    var supportedThinking: [ThinkingLevel] {
        switch self {
        case .helium: return ThinkingLevel.allCases
        case .flashLite, .flash35: return [.minimal, .low, .medium, .high]
        case .flash, .neon: return [.low, .medium, .high]
        case .deepseek: return [.minimal, .high]
        }
    }
    /// Maps a requested level onto the nearest one this model accepts.
    func clampedThinking(_ level: ThinkingLevel) -> ThinkingLevel {
        if supportedThinking.contains(level) { return level }
        return supportedThinking.min { abs($0.rank - level.rank) < abs($1.rank - level.rank) } ?? .low
    }

    /// Maps stored model identifiers onto the current case so selections survive checkpoint upgrades.
    static func stored(_ raw: String) -> AnswerModel? {
        if let direct = AnswerModel(rawValue: raw) { return direct }
        if raw == "deepseek-ai/deepseek-v4.1-flash-maas" { return .deepseek }
        return nil
    }

    /// Keeps selections in display order and uses the caller's fallback for an empty selection.
    static func normalized(_ models: [AnswerModel], fallback: [AnswerModel] = [.flashLite, .flash]) -> [AnswerModel] {
        let picked = Set(models)
        let ordered = allCases.filter { picked.contains($0) }
        return ordered.isEmpty ? fallback : ordered
    }
}

/// Gemini `thinkingConfig.thinkingLevel`. Higher levels think longer before the
/// first visible word, so they trade speed for more careful answers.
enum ThinkingLevel: String, CaseIterable, Identifiable, Codable, Hashable {
    case minimal, low, medium, high, xhigh
    var id: String { rawValue }
    var rank: Int { ThinkingLevel.allCases.firstIndex(of: self)! }
    var title: String {
        switch self {
        case .minimal: return "极简"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .xhigh: return "超高"
        }
    }
    var detail: String {
        switch self {
        case .minimal: return "优先降低首字延迟"
        case .low: return "轻度思考，速度优先"
        case .medium: return "适度思考，速度与质量平衡"
        case .high: return "充分思考，适合复杂或技术问题"
        case .xhigh: return "深入推理，等待时间更长"
        }
    }
    /// SF Symbol drawn as a filled gauge so the level reads at a glance.
    var symbol: String {
        switch self {
        case .minimal: return "gauge.with.dots.needle.0percent"
        case .low: return "gauge.with.dots.needle.33percent"
        case .medium: return "gauge.with.dots.needle.50percent"
        case .high: return "gauge.with.dots.needle.67percent"
        case .xhigh: return "gauge.with.dots.needle.100percent"
        }
    }
}

/// How much of the current answer appears next to the menu bar icon. The full
/// answer is always one click away in the status menu (except when off).
enum MenuBarAnswerLength: String, CaseIterable, Identifiable {
    case off, iconOnly, short, medium, long
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "关闭"
        case .iconOnly: return "仅图标"
        case .short: return "短"
        case .medium: return "中"
        case .long: return "长"
        }
    }
    /// Width budget in Latin-letter units; CJK characters count double.
    var widthBudget: Int {
        switch self {
        case .off, .iconOnly: return 0
        case .short: return 24
        case .medium: return 44
        case .long: return 72
        }
    }

    static func statusTitle(answer: String, pending: Bool, failed: Bool, budget: Int) -> String {
        guard budget > 0 else { return "" }
        let body = snippet(answer, budget: budget)
        return ([body] + statusMarks(pending: pending, failed: failed)).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func statusMarks(pending: Bool, failed: Bool) -> [String] {
        (failed ? ["!"] : []) + (pending ? ["…"] : [])
    }

    static func width(_ c: Character) -> Int { c.unicodeScalars.contains { $0.value >= 0x2E80 } ? 2 : 1 }
    static func width(of text: String) -> Int { text.reduce(0) { $0 + width($1) } }

    static func snippet(_ text: String, budget: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard budget > 0, !flat.isEmpty else { return "" }
        if width(of: flat) <= budget { return flat }
        var used = 0
        var kept = ""
        for c in flat {
            if used + width(c) > budget - 1 {
                if let space = kept.lastIndex(of: " "), kept.distance(from: space, to: kept.endIndex) <= 12 {
                    kept = String(kept[..<space])
                }
                return kept.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
            }
            used += width(c); kept.append(c)
        }
        return kept
    }
}

/// One model's independent streaming answer inside a single request.
struct ModelReply: Identifiable, Equatable {
    let model: AnswerModel
    var id: AnswerModel { model }
    var thinking: ThinkingLevel = .low
    var text = ""
    var translation = ""
    var raw = ""
    var phase = ""
    var errorMessage = ""
    var generating = false
    var answeredBy: AnswerModel?
    var fellBack = false
    var firstTokenSeconds: Double?
    var firstSentenceSeconds: Double?
    var isMeetingStatus: Bool { text == AnswerPrompt.unfinished || text == AnswerPrompt.idle }
    var timing: String {
        var parts: [String] = []
        if let firstTokenSeconds { parts.append(String(format: "首字 %.1fs", firstTokenSeconds)) }
        if let firstSentenceSeconds { parts.append(String(format: "首句 %.1fs", firstSentenceSeconds)) }
        if let finishedSeconds { parts.append(String(format: "共 %.1fs", finishedSeconds)) }
        return parts.joined(separator: " · ")
    }
    var finishedSeconds: Double?
    var copied = false

    var sourceModel: AnswerModel { answeredBy ?? model }

    var effectiveTitle: String {
        guard let answeredBy else { return model.title }
        return fellBack ? "\(answeredBy.title)（\(model.shortTitle) 繁忙）" : answeredBy.title
    }
}

/// Both glanceable quiz surfaces use the same slots, including while an answer is arriving.
struct QuizResults {
    struct Line {
        let answer: String
        let mark: String

        var value: String { answer + mark }
    }

    let replies: [ModelReply]
    let lines: [Line]

    init(_ incoming: [ModelReply], pending: Bool = false) {
        // A position belongs to the requested model for the whole question, even during fallback.
        replies = incoming.sorted { $0.model.quizPriority > $1.model.quizPriority }
        let waiting = Line(answer: "", mark: "…")
        if replies.isEmpty { lines = pending ? [waiting] : []; return }
        if replies.allSatisfy({ $0.generating && $0.text.isEmpty && $0.errorMessage.isEmpty }) {
            lines = [waiting]; return
        }
        let completed = replies.allSatisfy { !$0.generating && $0.errorMessage.isEmpty && !$0.text.isEmpty }
        if completed, AnswerPrompt.mergeQuizAnswers(replies.map(\.text)).count == 1 {
            // Two busy reasoning models can both fall back to the same Flash model.
            let first = replies[0]
            let soleFallback = replies.contains(where: \.fellBack) && replies.allSatisfy { $0.sourceModel == first.sourceModel }
            lines = [Line(answer: first.text, mark: soleFallback ? "′" : "")]
            return
        }
        lines = replies.map { reply in
            if !reply.errorMessage.isEmpty { return Line(answer: "", mark: "!") }
            if reply.text.isEmpty { return reply.generating ? waiting : Line(answer: "", mark: "—") }
            let mark = (reply.fellBack ? "′" : "") + (reply.generating ? "…" : "")
            return Line(answer: reply.text, mark: mark)
        }
    }

    var preferredReply: ModelReply? {
        let readable = replies.filter { $0.errorMessage.isEmpty && !$0.text.isEmpty }
        let finished = readable.filter { !$0.generating }
        return (finished.isEmpty ? readable : finished).max {
            ($0.sourceModel.quizPriority, $0.model.quizPriority) < ($1.sourceModel.quizPriority, $1.model.quizPriority)
        }
    }

    func menuTitle(budget: Int, notice: Bool = false) -> String {
        guard budget > 0 else { return "" }
        guard !lines.isEmpty else { return notice ? "!" : "" }
        let suffix = notice ? " !" : ""
        let available = budget - suffix.count
        let answers = lines.map { $0.answer.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let values = lines.indices.map { answers[$0] + lines[$0].mark }
        let readable = values.joined(separator: " · ")
        if MenuBarAnswerLength.width(of: readable) <= available { return readable + suffix }
        let compact = values.joined(separator: "·")
        if MenuBarAnswerLength.width(of: compact) <= available { return compact + suffix }

        // Reserve every position and status mark. Abbreviate long text first so even the
        // last model's letter remains visible in the short menu bar.
        let widths = answers.map(MenuBarAnswerLength.width(of:))
        let marksWidth = lines.reduce(0) { $0 + $1.mark.count }
        let gaps = lines.count - 1
        let minimum = answers.indices.reduce(0) { sum, i in
            sum + min(widths[i], answers[i].first.map { MenuBarAnswerLength.width($0) + 1 } ?? 0)
        }
        let separator = minimum + marksWidth + 3 * gaps <= available ? " · " : "·"
        var room = available - marksWidth - separator.count * gaps
        guard room >= answers.filter({ !$0.isEmpty }).count else { return notice ? "!" : "…" }
        var budgets = Array(repeating: 0, count: lines.count)
        for (allocated, i) in answers.indices.sorted(by: { widths[$0] < widths[$1] }).enumerated() {
            budgets[i] = min(widths[i], room / (lines.count - allocated))
            room -= budgets[i]
        }
        let items = answers.indices.map { i in
            let preview = MenuBarAnswerLength.snippet(answers[i], budget: budgets[i])
            let mark = lines[i].mark
            if preview.hasSuffix("…") && mark.hasSuffix("…") { return String(preview.dropLast()) + mark }
            return preview + mark
        }
        return items.joined(separator: separator) + suffix
    }
}

/// An image the user pasted or dropped into the composer, already downscaled for upload.
struct ImageAttachment: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let mimeType: String
}

/// A question typed in the composer, optionally with images. It replaces
/// "find the question in the transcript"; the transcript stays as context.
struct ReplyReference: Equatable {
    let id = UUID()
    let model: AnswerModel
    let question: String
    let images: [ImageAttachment]
    let answer: String
    let transcript: String
}

struct ManualQuestion: Equatable {
    let text: String
    let images: [ImageAttachment]
    var followUp: ReplyReference? = nil
}

/// Which kind of answer a request asks for. `.quiz` is the minimal self-testing
/// mode: its own system prompt, no transcript, no length modes, final answer only.
enum AnswerProfile: Equatable {
    case conversation, quiz
}

enum AnswerMode: String, CaseIterable, Identifiable {
    case short, detailed
    var id: String { rawValue }
    var title: String { self == .short ? "Short" : "Detailed" }
}

/// File formats Gemini reads natively. Most were checked against the Gemini API;
/// legacy .doc/.ppt upload but their text is not read.
enum KnowledgeFormat {
    static let mimeTypes: [String: String] = [
        "pdf": "application/pdf", "rtf": "application/rtf",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "odt": "application/vnd.oasis.opendocument.text",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "txt": "text/plain", "md": "text/markdown", "markdown": "text/markdown", "csv": "text/csv",
        "json": "application/json", "html": "text/html", "htm": "text/html", "xml": "text/xml",
        "css": "text/css", "js": "text/javascript", "py": "text/x-python",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp",
        "heic": "image/heic", "heif": "image/heif", "gif": "image/gif", "bmp": "image/bmp",
        "tif": "image/tiff", "tiff": "image/tiff",
        "wav": "audio/wav", "mp3": "audio/mpeg", "aif": "audio/aiff", "aiff": "audio/aiff",
        "aac": "audio/aac", "ogg": "audio/ogg", "flac": "audio/flac", "m4a": "audio/mp4",
        "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
        "mpeg": "video/mpeg", "mpg": "video/mpeg", "avi": "video/avi", "flv": "video/x-flv",
        "wmv": "video/wmv", "3gp": "video/3gpp",
    ]
    /// Files API per-file limit (AI Studio).
    static let maxBytes: Int64 = 2 * 1024 * 1024 * 1024
    /// Vertex gets files inline, and its request body is capped; the whole library must fit.
    static let vertexInlineLimit = 18 * 1024 * 1024

    /// File types Gemini reads as-is. Office files (docx, pptx, xlsx …), Markdown, CSV and
    /// HTML are rejected as raw files on Vertex ("mimeType … is not supported"), so they are
    /// sent as text extracted on this Mac instead (DocumentText).
    static func geminiReadsNatively(_ mime: String) -> Bool {
        mime == "application/pdf" || mime == "text/plain" || mime.hasPrefix("audio/") || mime.hasPrefix("video/")
            || ["image/png", "image/jpeg", "image/webp", "image/heic", "image/heif"].contains(mime)
    }

    /// Unlisted plain-text and source files (.swift, .java, .tex …) go up as text/plain.
    static func mimeType(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if ext == "xls" { return nil }
        if let known = mimeTypes[ext] { return known }
        guard let type = UTType(filenameExtension: ext), type.conforms(to: .text) || type.conforms(to: .sourceCode) else { return nil }
        return "text/plain"
    }

    static var openPanelTypes: [UTType] {
        mimeTypes.keys.compactMap { UTType(filenameExtension: $0) } + [.text, .sourceCode]
    }
}

/// Reference files for models that only take text and images (DeepSeek): documents
/// become plain text on this Mac, images stay images, audio and video are skipped.
enum DocumentText {
    /// Whole library budget, so a big PDF cannot overflow the model's context.
    static let maxCharacters = 150_000

    enum Content: Equatable {
        case text(String)
        case image(mimeType: String, data: Data)
        case unsupported
    }

    static func content(of url: URL, mime: String) -> Content {
        if mime.hasPrefix("audio/") || mime.hasPrefix("video/") { return .unsupported }
        if mime.hasPrefix("image/") { return jpegIfNeeded(url, mime: mime).map { .image(mimeType: $0.0, data: $0.1) } ?? .unsupported }
        let text: String?
        switch mime {
        case "application/pdf":
            text = PDFDocument(url: url)?.string
        case _ where mime.contains("presentationml"):
            text = zipEntries(url, matching: #"^ppt/slides/slide\d+\.xml$"#).map(slideText).joined(separator: "\n\n")
        case _ where mime.contains("spreadsheetml"):
            let shared = zipEntries(url, matching: #"^xl/sharedStrings\.xml$"#).first.map(sharedStrings) ?? []
            text = zipEntries(url, matching: #"^xl/worksheets/sheet\d+\.xml$"#).map { sheetText($0, shared: shared) }.joined(separator: "\n\n")
        case "application/vnd.ms-excel":
            text = nil
        case _ where mime.contains("wordprocessingml") || mime.contains("opendocument") || mime == "application/rtf" || mime == "text/html":
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        default:
            text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
        }
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return .unsupported }
        return .text(text)
    }

    /// DeepSeek reads PNG / JPEG / WebP / GIF; HEIC, TIFF and BMP are re-encoded as JPEG.
    private static func jpegIfNeeded(_ url: URL, mime: String) -> (String, Data)? {
        if ["image/png", "image/jpeg", "image/webp", "image/gif"].contains(mime) {
            return (try? Data(contentsOf: url)).map { (mime, $0) }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return ("image/jpeg", output as Data)
    }

    /// Office files are zip archives of XML; /usr/bin/unzip reads them without extracting to disk.
    private static func zipEntries(_ url: URL, matching pattern: String) -> [String] {
        let listing: [String] = unzip(["-Z1", url.path]).components(separatedBy: "\n")
        let wanted: [String] = listing.filter { (name: String) -> Bool in name.range(of: pattern, options: .regularExpression) != nil }
        // slide2 before slide10
        let names: [String] = wanted.sorted { (a: String, b: String) -> Bool in a.localizedStandardCompare(b) == .orderedAscending }
        return names.map { unzip(["-p", url.path, $0]) }
    }

    private static func unzip(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output; process.standardError = Pipe()
        guard (try? process.run()) != nil else { return "" }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// PowerPoint slide XML: text runs <a:t>, one line per paragraph </a:p>.
    static func slideText(_ xml: String) -> String {
        decode(xml.replacingOccurrences(of: "</a:p>", with: "\n")
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression))
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Excel shared-string table: one entry per <si>, its <t> runs concatenated.
    static func sharedStrings(_ xml: String) -> [String] {
        matches(#"<si>(.*?)</si>"#, in: xml).map { item in
            decode(matches(#"<t[^>]*>(.*?)</t>"#, in: item).joined())
        }
    }

    /// Excel sheet XML as tab-separated rows; shared strings (t="s") are looked up.
    static func sheetText(_ xml: String, shared: [String]) -> String {
        matches(#"<row[^>]*>(.*?)</row>"#, in: xml).map { row in
            matches(#"(<c[^>]*?(?:/>|>.*?</c>))"#, in: row).map { cell -> String in
                if let inline = matches(#"<t[^>]*>(.*?)</t>"#, in: cell).first { return decode(inline) }
                guard let value = matches(#"<v>(.*?)</v>"#, in: cell).first else { return "" }
                if cell.contains(#"t="s""#), let index = Int(value), shared.indices.contains(index) { return shared[index] }
                return decode(value)
            }.joined(separator: "\t").trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Builds chat parts for the whole library within the character budget.
    static func parts(for files: [(name: String, content: Content)], budget: Int = maxCharacters,
                      prompts: PromptSettings = .init()) -> [[String: Any]] {
        var parts: [[String: Any]] = [], left = budget
        for file in files {
            switch file.content {
            case .text(let text):
                guard left > 0 else {
                    parts.append(["text": prompts.documentLabel(file.name, status: .overBudget)]); continue
                }
                let kept = text.count > left ? String(text.prefix(left)) + "\n" + prompts.value(.truncated) : text
                left -= min(text.count, left)
                parts.append(["text": prompts.documentLabel(file.name) + "\n" + kept])
            case .image(let mime, let data):
                parts.append(["text": prompts.documentLabel(file.name)])
                parts.append(["inlineData": ["mimeType": mime, "data": data.base64EncodedString()]])
            case .unsupported:
                parts.append(["text": prompts.documentLabel(file.name, status: .unsupported)])
            }
        }
        return parts
    }
}

/// A reference file kept in Application Support plus its AI Studio Files API
/// reference. Remote files expire after 48 h; the local copy lets us re-upload
/// silently. Vertex ignores the reference and reads the local copy inline.
struct KnowledgeDocument: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var remoteName: String?
    var remoteURI: String?
    var expiresAt: Date?
    /// Absent in libraries saved when only PDFs were supported.
    var mimeType: String?
    var fileExtension: String?
    var mime: String { mimeType ?? "application/pdf" }
    var symbol: String {
        if mime.hasPrefix("image/") { return "photo" }
        if mime.hasPrefix("audio/") { return "waveform" }
        if mime.hasPrefix("video/") { return "film" }
        if mime == "application/pdf" { return "doc.richtext" }
        if mime.contains("sheet") || mime.contains("excel") || mime == "text/csv" { return "tablecells" }
        if mime.contains("presentation") { return "rectangle.on.rectangle" }
        return "doc.text"
    }
    /// Refresh well before expiry so a request never races the deadline.
    func needsUpload(now: Date = Date()) -> Bool {
        guard KnowledgeFormat.geminiReadsNatively(mime) else { return false }
        guard remoteURI != nil, let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) < 30 * 60
    }
}

struct GeminiError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
    /// Expired or deleted Files API references come back as 403/404 naming the file.
    var isMissingFile: Bool { (status == 403 || status == 404) && message.localizedCaseInsensitiveContains("file") }
    /// A stale cache can be retried with the original reference material.
    var isMissingCache: Bool {
        (status == 403 || status == 404) && message.replacingOccurrences(of: " ", with: "").localizedCaseInsensitiveContains("CachedContent")
    }
    /// Timeouts and 5xx are transient on Vertex's shared capacity; a fresh request usually succeeds quickly.
    static func isTransient(_ error: Error) -> Bool {
        if let error = error as? URLError { return [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code) }
        if let error = error as? GeminiError { return (500...599).contains(error.status) }
        return false
    }
    /// Gemini rejects caches under 1,024 tokens; those requests are fast without one.
    var isCacheTooSmall: Bool { status == 400 && message.localizedCaseInsensitiveContains("too small") }
    static func from(status: Int, body: Data) -> GeminiError {
        let parsed = try? JSONSerialization.jsonObject(with: body)
        let json = (parsed as? [String: Any]) ?? (parsed as? [[String: Any]])?.first
        let message = (json?["error"] as? [String: Any])?["message"] as? String
        return GeminiError(status: status, message: message ?? "Gemini 请求失败 (HTTP \(status))")
    }
}

enum AnswerPrompt {
    /// Compare quiz answers without losing numeric field or question boundaries.
    static func mergeQuizAnswers(_ answers: [String]) -> [String] {
        var seen = Set<String>(), result: [String] = []
        let separators = CharacterSet(charactersIn: ",，、;；")
        for answer in answers {
            let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let key = text.uppercased().split(whereSeparator: \.isNewline).map { line in
                let fields = line.components(separatedBy: separators).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
                let options = fields.flatMap { $0.split(separator: " ") }
                if !options.isEmpty && options.allSatisfy({ $0.count == 1 && $0.first!.isASCII && $0.first!.isLetter }) {
                    return options.joined()
                }
                return fields.joined(separator: ",")
            }.joined(separator: "\n")
            if seen.insert(key).inserted { result.append(text) }
        }
        return result
    }

    /// Removes the decorations models still add now and then, without touching the answer itself.
    static func cleanQuizAnswer(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "```", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "$", with: "")
        // LaTeX wrappers some models add: \boxed{497} → 497, \frac{a}{b} → a/b, \dfrac too.
        text = text.replacingOccurrences(of: #"\\d?frac\{([^{}]*)\}\{([^{}]*)\}"#, with: "$1/$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\boxed\{([^{}]*)\}"#, with: "$1", options: .regularExpression)
        let prefixes = ["最终答案：", "最终答案:", "答案：", "答案:", "Final answer:", "Final Answer:", "Answer:", "answer:"]
        // Keep only non-empty lines; one question normally answers on exactly one line.
        var lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        lines = lines.map { line in
            var line = line
            for prefix in prefixes where line.hasPrefix(prefix) {
                line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
            // A final answer never ends with a sentence period ("B." / "42。").
            while let last = line.last, "。．.".contains(last), line.count > 1 { line.removeLast() }
            // 1,234,567 → 1234567 (a lone number only; "A, C" and "1, 2" keep their separators).
            if line.range(of: #"^-?\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil {
                line = line.replacingOccurrences(of: ",", with: "")
            }
            return line
        }
        text = lines.joined(separator: "\n")
        return text
    }

    /// Gemini puts the Simplified Chinese translation of an English answer after this line.
    static let translationMarker = "【中文翻译】"

    /// Splits a (possibly still streaming) reply into the answer and its translation,
    /// hiding a marker that has only partly arrived.
    static func splitTranslation(_ raw: String) -> (answer: String, translation: String) {
        if let range = raw.range(of: translationMarker) {
            return (raw[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines),
                    raw[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var answer = raw
        for length in stride(from: translationMarker.count - 1, through: 1, by: -1)
        where answer.hasSuffix(String(translationMarker.prefix(length))) {
            answer.removeLast(length); break
        }
        return (answer.trimmingCharacters(in: .whitespacesAndNewlines), "")
    }

    static func system(base: String, custom: String) -> String {
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultSystem : base
        let custom = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !custom.isEmpty else { return base }
        return base + "\n\n" + custom
    }

    /// Newest-first walk so the budget always keeps the latest lines. The default holds about 50 minutes
    /// of talk; at 6000 characters, questions about the start of a longer meeting were answered wrong.
    static func recentTranscript(lines: [String], partial: String, maxCharacters: Int = 24000) -> String {
        var kept: [String] = []
        var used = 0
        let all = lines + (partial.isEmpty ? [] : [partial])
        for line in all.reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if used + trimmed.count > maxCharacters, !kept.isEmpty { break }
            kept.append(trimmed); used += trimmed.count + 1
        }
        return kept.reversed().joined(separator: "\n")
    }
}

/// Vertex AI is billed to a Google Cloud project, so its credits (e.g. education
/// credits) pay for answers. The access token comes from the gcloud CLI the user
/// is already signed in to; no key is stored by the app.
enum GCloud {
    static func executable() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/gcloud", "/usr/local/bin/gcloud", "\(home)/google-cloud-sdk/bin/gcloud",
                "/opt/homebrew/share/google-cloud-sdk/bin/gcloud", "/usr/local/share/google-cloud-sdk/bin/gcloud"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    /// Runs off the main thread with prompts disabled and a 20 s limit, so an
    /// expired login fails with a message instead of hanging.
    static func run(_ arguments: [String]) async throws -> String {
        guard let gcloud = executable() else {
            throw GeminiError(status: 0, message: "未找到 gcloud。请安装 Google Cloud CLI，并在终端运行 gcloud auth login")
        }
        return try await Task.detached {
            let process = Process()
            process.executableURL = gcloud
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
            environment["CLOUDSDK_CORE_DISABLE_PROMPTS"] = "1"
            process.environment = environment
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output; process.standardError = errors
            try process.run()
            let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: deadline)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            process.waitUntilExit(); deadline.cancel()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard process.terminationStatus == 0, !text.isEmpty else {
                let reason = message.split(separator: "\n").first(where: { $0.contains("ERROR") }).map(String.init) ?? message
                throw GeminiError(status: 401, message: "gcloud 未能提供登录凭证，请在终端运行 gcloud auth login。\(reason.prefix(160))")
            }
            return text
        }.value
    }
}

/// Where answers are sent. AI Studio bills the key's account and keeps files
/// uploaded for 48 h; Vertex bills a Cloud project (and its credits) and gets
/// files inline.
enum GeminiBackend: String, CaseIterable, Identifiable {
    case studio, vertex
    var id: String { rawValue }
    var title: String { self == .studio ? "官方 API（AI Studio）" : "Vertex AI（GCP 额度）" }
}

struct GeminiClient {
    enum Endpoint {
        case studio(key: String)
        case vertex(project: String, token: String)
    }
    let endpoint: Endpoint
    var session: URLSession = .shared
    private static let studioHost = "https://generativelanguage.googleapis.com"
    private static let vertexHost = "https://aiplatform.googleapis.com/v1"

    static func modelPath(_ project: String, _ model: AnswerModel) -> String {
        "projects/\(project)/locations/global/publishers/google/models/\(model.rawValue)"
    }

    struct RemoteFile: Decodable {
        let name: String
        let uri: String
        let state: String?
        let expirationTime: String?
        var expiresAt: Date { GeminiClient.parseTime(expirationTime) ?? Date().addingTimeInterval(47 * 3600) }
    }
    private struct FileEnvelope: Decodable { let file: RemoteFile }

    private func modelURL(_ model: AnswerModel, _ method: String) -> String {
        switch endpoint {
        case .studio: return "\(Self.studioHost)/v1beta/models/\(model.rawValue):\(method)"
        case .vertex(let project, _): return "\(Self.vertexHost)/\(Self.modelPath(project, model)):\(method)"
        }
    }

    private var cachesURL: String {
        switch endpoint {
        case .studio: return "\(Self.studioHost)/v1beta/cachedContents"
        case .vertex(let project, _): return "\(Self.vertexHost)/projects/\(project)/locations/global/cachedContents"
        }
    }

    private func resourceURL(_ name: String) -> String {
        switch endpoint {
        case .studio: return "\(Self.studioHost)/v1beta/\(name)"
        case .vertex: return "\(Self.vertexHost)/\(name)"
        }
    }

    private func cacheModel(_ model: AnswerModel) -> String {
        switch endpoint {
        case .studio: return "models/\(model.rawValue)"
        case .vertex(let project, _): return Self.modelPath(project, model)
        }
    }

    private func request(_ url: String, method: String = "GET", timeout: TimeInterval = 60) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: timeout)
        request.httpMethod = method
        switch endpoint {
        case .studio(let key):
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .vertex(let project, let token):
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(project, forHTTPHeaderField: "x-goog-user-project")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func send(_ request: URLRequest, body: Data? = nil) async throws -> Data {
        let (data, response) = body == nil ? try await session.data(for: request)
                                           : try await session.upload(for: request, from: body!)
        guard let http = response as? HTTPURLResponse else { throw GeminiError(status: 0, message: "Gemini 无响应") }
        guard (200..<300).contains(http.statusCode) else { throw GeminiError.from(status: http.statusCode, body: data) }
        return data
    }

    /// AI Studio Files API, resumable: one call opens the session, the second sends the bytes from disk.
    func upload(_ file: URL, displayName: String, mimeType: String) async throws -> RemoteFile {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        var start = request("\(Self.studioHost)/upload/v1beta/files", method: "POST", timeout: 30)
        start.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        start.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        start.setValue(String(size), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        start.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        let meta = try JSONSerialization.data(withJSONObject: ["file": ["display_name": displayName]])
        let (_, opened) = try await session.upload(for: start, from: meta)
        guard let http = opened as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let uploadURL = http.value(forHTTPHeaderField: "X-Goog-Upload-URL").flatMap(URL.init(string:)) else {
            throw GeminiError(status: (opened as? HTTPURLResponse)?.statusCode ?? 0, message: "Gemini 未返回上传地址")
        }
        var finish = URLRequest(url: uploadURL, timeoutInterval: 600)
        finish.httpMethod = "POST"
        finish.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        finish.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        let (sent, response) = try await session.upload(for: finish, fromFile: file)
        guard let done = response as? HTTPURLResponse, (200..<300).contains(done.statusCode) else {
            throw GeminiError.from(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: sent)
        }
        var remote = try JSONDecoder().decode(FileEnvelope.self, from: sent).file
        // Video and long audio are processed server-side before they can be referenced.
        for _ in 0..<300 where remote.state == "PROCESSING" {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            remote = try JSONDecoder().decode(RemoteFile.self, from: try await send(request(resourceURL(remote.name))))
        }
        if remote.state == "FAILED" { throw GeminiError(status: 0, message: "Gemini 无法处理 \(displayName)") }
        return remote
    }

    func deleteFile(remoteName: String) async {
        _ = try? await send(request(resourceURL(remoteName), method: "DELETE", timeout: 15))
    }

    /// Pre-reads files and instructions once for models supporting explicit caching.
    func createCache(model: AnswerModel, system: String, fileParts: [[String: Any]],
                     ttl: Int) async throws -> (name: String, expiresAt: Date) {
        let payload: [String: Any] = [
            "model": cacheModel(model),
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": fileParts]],
            "ttl": "\(ttl)s",
        ]
        let data = try await send(request(cachesURL, method: "POST", timeout: 120),
                                  body: try JSONSerialization.data(withJSONObject: payload))
        return try Self.cacheInfo(data)
    }

    func extendCache(name: String, ttl: Int) async throws -> Date {
        let data = try await send(request("\(resourceURL(name))?updateMask=ttl", method: "PATCH", timeout: 15),
                                  body: try JSONSerialization.data(withJSONObject: ["ttl": "\(ttl)s"]))
        return try Self.cacheInfo(data).expiresAt
    }

    func deleteCache(name: String) async {
        _ = try? await send(request(resourceURL(name), method: "DELETE", timeout: 15))
    }

    private static func cacheInfo(_ data: Data) throws -> (name: String, expiresAt: Date) {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let name = json?["name"] as? String else { throw GeminiError(status: 0, message: "Gemini 未返回缓存") }
        return (name, parseTime(json?["expireTime"] as? String) ?? Date().addingTimeInterval(50 * 60))
    }

    /// Streams the answer so the first words appear as soon as Gemini produces them.
    /// With a cache, files and instructions are already inside it; only the transcript is sent.
    func streamAnswer(model: AnswerModel, prompts: PromptSettings, fileParts: [[String: Any]], cache: String?,
                      transcript: String, question: ManualQuestion?, mode: AnswerMode,
                      thinking: ThinkingLevel, quiz: Bool,
                      onText: @escaping @MainActor (String) -> Void) async throws {
        var parts = cache == nil ? fileParts : []
        func appendText(_ text: String) {
            if !text.isEmpty { parts.append(["text": text]) }
        }
        func appendInput(_ intro: String, _ text: String) {
            appendText((intro.isEmpty ? "" : intro + "\n") + "<<<\n\(text)\n>>>")
        }
        func appendImages(_ images: [ImageAttachment]) {
            for image in images {
                parts.append(["inlineData": ["mimeType": image.mimeType, "data": image.data.base64EncodedString()]])
            }
        }
        if quiz {
            let text = question?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { appendInput("", text) }
            appendImages(question?.images ?? [])
        } else {
            if !transcript.isEmpty { appendInput(prompts.value(.transcript), transcript) }
            if let question {
                if let ref = question.followUp {
                    let exchange = [ref.question, ref.answer].filter { !$0.isEmpty }.joined(separator: "\n")
                    appendInput(prompts.value(.followUp), exchange)
                    appendImages(ref.images)
                }
                let text = question.text.isEmpty ? prompts.value(.imagesOnly) : question.text
                if !text.isEmpty { appendInput(prompts.value(.manual), text) }
                appendImages(question.images)
            }
            let length = prompts.value(mode == .short ? .short : .detailed)
            appendText(AnswerPrompt.meetingTail(length, transcript: transcript, manual: question?.text, prompts: prompts))
        }
        try await streamParts(model: model, system: quiz ? prompts.value(.quiz) : prompts.system,
                              parts: parts, cache: cache, thinking: thinking, onText: onText)
    }

    func testConnection(model: AnswerModel, prompts: PromptSettings, thinking: ThinkingLevel) async throws {
        try await streamParts(model: model, system: "", parts: [["text": prompts.value(.testQuestion)]],
                              cache: nil, thinking: thinking) { _ in }
    }

    private func streamParts(model: AnswerModel, system: String, parts: [[String: Any]], cache: String?,
                             thinking: ThinkingLevel, onText: @escaping @MainActor (String) -> Void) async throws {
        if model.isPartner {
            try await streamChatCompletion(model: model, system: system, parts: parts, thinking: thinking, onText: onText)
            return
        }
        var payload: [String: Any] = [
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": ["thinkingConfig": ["thinkingLevel": model.clampedThinking(thinking).rawValue]],
        ]
        if let cache { payload["cachedContent"] = cache }
        else if !system.isEmpty { payload["systemInstruction"] = ["parts": [["text": system]]] }
        // Hidden thinking sends nothing until the first visible word, so allow a longer silence at higher levels.
        let idle: TimeInterval = model.clampedThinking(thinking).rank >= ThinkingLevel.medium.rank ? 90 : 45
        var request = request(modelURL(model, "streamGenerateContent?alt=sse"), method: "POST", timeout: idle)
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            throw GeminiError.from(status: status, body: body)
        }
        try await readStream(bytes, chat: false, onText: onText)
    }

    /// Vertex Model-as-a-Service (DeepSeek): OpenAI-compatible chat completions, streamed.
    /// The Gemini-style parts are converted: text stays text, inline images become data URLs.
    private func streamChatCompletion(model: AnswerModel, system: String, parts: [[String: Any]],
                                      thinking: ThinkingLevel,
                                      onText: @escaping @MainActor (String) -> Void) async throws {
        guard case .vertex(let project, _) = endpoint else {
            throw GeminiError(status: 0, message: "\(model.shortTitle) 只能通过 Vertex AI 调用：请在设置 › AI 回答中把调用方式切换到 Vertex")
        }
        var content: [[String: Any]] = []
        for part in parts {
            if let text = part["text"] as? String {
                content.append(["type": "text", "text": text])
            } else if let inline = part["inlineData"] as? [String: Any], let mime = inline["mimeType"] as? String,
                      mime.hasPrefix("image/"), let data = inline["data"] as? String {
                content.append(["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(data)"]])
            }
        }
        var messages: [[String: Any]] = []
        if !system.isEmpty { messages.append(["role": "system", "content": system]) }
        messages.append(["role": "user", "content": content])
        var payload: [String: Any] = [
            "model": model.rawValue,
            "stream": true,
            "max_tokens": 16000,
            "messages": messages,
        ]
        if model.clampedThinking(thinking) != .minimal { payload["chat_template_kwargs"] = ["thinking": true] }
        // Thinking streams reasoning first; allow a long gap before the first visible word.
        var urlRequest = request("\(Self.vertexHost)/projects/\(project)/locations/global/endpoints/openapi/chat/completions",
                                 method: "POST", timeout: 120)
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (bytes, response) = try await session.bytes(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            throw GeminiError.from(status: status, body: body)
        }
        try await readStream(bytes, chat: true, onText: onText)
    }

    private func readStream(_ bytes: URLSession.AsyncBytes, chat: Bool,
                            onText: @escaping @MainActor (String) -> Void) async throws {
        var state = StreamState(chat: chat)
        for try await line in bytes.lines where line.hasPrefix("data:") {
            try Task.checkCancellation()
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            let text = try state.consume(payload)
            if !text.isEmpty { await onText(text) }
            if state.ended { break }
        }
        try Task.checkCancellation()
        try state.finish()
    }

    struct StreamState {
        let chat: Bool
        private var reason: String?
        private var produced = false
        var ended: Bool { reason != nil }

        init(chat: Bool) { self.chat = chat }

        mutating func consume(_ payload: String) throws -> String {
            if chat && payload == "[DONE]" { reason = reason ?? "stop"; return "" }
            guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
                throw GeminiError(status: 0, message: "回答数据格式异常，请重试")
            }
            if let error = json["error"] as? [String: Any] {
                throw GeminiError(status: error["code"] as? Int ?? 0, message: error["message"] as? String ?? "模型返回错误")
            }
            let text: String
            if chat {
                let choice = (json["choices"] as? [[String: Any]])?.first
                reason = choice?["finish_reason"] as? String
                text = (choice?["delta"] as? [String: Any])?["content"] as? String ?? ""
            } else {
                let candidate = (json["candidates"] as? [[String: Any]])?.first
                let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
                text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
                reason = candidate?["finishReason"] as? String ?? (json["promptFeedback"] as? [String: Any])?["blockReason"] as? String
            }
            if !text.isEmpty { produced = true }
            return text
        }
        func finish() throws {
            guard let reason else { throw GeminiError(status: 0, message: "回答传输中断，请重试") }
            if reason == "MAX_TOKENS" || reason == "length" {
                throw GeminiError(status: 0, message: "回答达到输出上限，内容未完，请重试")
            }
            guard reason == (chat ? "stop" : "STOP") else {
                throw GeminiError(status: 0, message: "模型提前结束回答（\(reason)），请重试")
            }
            guard produced else { throw GeminiError(status: 0, message: "模型没有返回内容，请重试") }
        }
    }

    /// Google returns nanosecond timestamps, which ISO8601DateFormatter rejects.
    static func parseTime(_ value: String?) -> Date? {
        guard let value, value.count >= 19 else { return nil }
        return ISO8601DateFormatter().date(from: String(value.prefix(19)) + "Z")
    }
}

/// Owns the reference-file library and parallel multi-model answers. Kept separate
/// from AppModel so streamed tokens re-render only the answer view, never the caption history.
@MainActor
final class AnswerAssistant: ObservableObject {
    enum CacheState: Equatable {
        case building, ready, tooSmall, failed(String)
    }

    @Published private(set) var documents: [KnowledgeDocument] = []
    @Published private(set) var uploading: Set<UUID> = []
    @Published private(set) var replies: [ModelReply] = []
    @Published private(set) var generating = false
    @Published private(set) var phase = ""
    @Published private(set) var errorMessage = ""
    @Published private(set) var meetingNotice = ""
    @Published private(set) var visible = false
    /// Composer state: typed text and images waiting to be sent.
    @Published var draft = ""
    @Published private(set) var attachments: [ImageAttachment] = []
    @Published private(set) var composerMessage = ""
    /// The manual question behind the current answer, shown above it; nil for transcript answers.
    @Published private(set) var question: ManualQuestion?
    @Published private(set) var followUp: ReplyReference?
    private(set) var answerTranscript = ""
    static let maxAttachments = 6
    @Published private(set) var copied = false
    private let promptDefaults: UserDefaults
    @Published var prompts: PromptSettings {
        didSet {
            prompts.save(changesFrom: oldValue, to: promptDefaults)
            if prompts.system != oldValue.system || prompts.documentKey != oldValue.documentKey {
                scheduleCacheRefresh()
            }
        }
    }

    static func loadSelectedModels(from defaults: UserDefaults = .standard) -> [AnswerModel] {
        if let rawList = defaults.stringArray(forKey: "selectedAnswerModels") {
            // Migrate only the selection. Helium has its own thinking setting and default.
            var parsed = rawList.compactMap { $0 == "gemini-4-hydrogen" ? AnswerModel.helium : AnswerModel.stored($0) }
            // DeepSeek is Vertex-only; never start with it selected under AI Studio.
            if defaults.string(forKey: "geminiBackend") != GeminiBackend.vertex.rawValue { parsed.removeAll(where: \.isPartner) }
            if !parsed.isEmpty { return AnswerModel.normalized(parsed) }
        }
        return [.flashLite, .flash]
    }
    @Published var selectedModels: [AnswerModel] = AnswerAssistant.loadSelectedModels() {
        didSet {
            let normalized = AnswerModel.normalized(selectedModels)
            if selectedModels != normalized { selectedModels = normalized; return }
            UserDefaults.standard.set(normalized.map(\.rawValue), forKey: "selectedAnswerModels")
            connectionStatus = ""
            busyUntil = busyUntil.filter { normalized.contains($0.key) }
            scheduleCacheRefresh(after: 0)
        }
    }
    func isSelected(_ model: AnswerModel) -> Bool { selectedModels.contains(model) }
    func setModel(_ model: AnswerModel, enabled: Bool) {
        if enabled && model.isPartner && backend == .studio { return }  // DeepSeek is Vertex-only
        if enabled {
            selectedModels = AnswerModel.normalized(selectedModels + [model])
        } else if selectedModels.count > 1 {
            selectedModels = AnswerModel.normalized(selectedModels.filter { $0 != model })
        }
    }
    var selectedModelsSummary: String {
        selectedModels.count <= 2
            ? selectedModels.map(\.shortTitle).joined(separator: " + ")
            : "已选 \(selectedModels.count) 个模型"
    }
    // MARK: Thinking level (per model)

    nonisolated static func loadThinkingLevels(from defaults: UserDefaults = .standard) -> [AnswerModel: ThinkingLevel] {
        let raw = defaults.dictionary(forKey: "thinkingLevels") as? [String: String] ?? [:]
        var map: [AnswerModel: ThinkingLevel] = [:]
        for (model, level) in raw {
            if let model = AnswerModel.stored(model), let level = ThinkingLevel(rawValue: level) { map[model] = level }
        }
        return map
    }
    /// Store only user-selected levels, so new models can use their own defaults.
    @Published private(set) var thinkingLevels: [AnswerModel: ThinkingLevel] = AnswerAssistant.loadThinkingLevels() {
        didSet {
            UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: thinkingLevels.map { ($0.key.rawValue, $0.value.rawValue) }),
                                      forKey: "thinkingLevels")
        }
    }
    func thinking(for model: AnswerModel) -> ThinkingLevel {
        model.clampedThinking(thinkingLevels[model] ?? model.defaultThinking)
    }
    func setThinking(_ level: ThinkingLevel, for model: AnswerModel) {
        thinkingLevels[model] = model.clampedThinking(level)
    }
    /// Applies one level to every selected model; models that lack it use their nearest level.
    func setThinkingForSelected(_ level: ThinkingLevel) {
        var next = thinkingLevels
        for model in selectedModels { next[model] = model.clampedThinking(level) }
        thinkingLevels = next
    }
    /// The shared level when all selected models agree, nil when they differ.
    var commonThinking: ThinkingLevel? {
        let levels = Set(selectedModels.map(thinking(for:)))
        return levels.count == 1 ? levels.first : nil
    }
    var thinkingSummary: String {
        if let common = commonThinking { return "思考 · \(common.title)" }
        return "思考 · " + selectedModels.map { "\($0.shortTitle) \(thinking(for: $0).title)" }.joined(separator: " / ")
    }

    // MARK: Quiz mode

    /// Set by AppModel from the window mode; captured per request so a mode switch never mixes prompts.
    @Published var profile: AnswerProfile = .conversation {
        didSet {
            guard profile != oldValue else { return }
            // Answers from the other mode do not belong on screen.
            dismiss(); clearComposer()
        }
    }
    private var activeProfile: AnswerProfile = .conversation
    /// Off by default: quiz answers stay fast and are not steered by meeting materials.
    @Published var quizUsesDocuments = UserDefaults.standard.bool(forKey: "quizUsesDocuments") {
        didSet { UserDefaults.standard.set(quizUsesDocuments, forKey: "quizUsesDocuments") }
    }
    /// Quiz requests without reference files skip uploading and encoding them entirely.
    private var needsFiles: Bool { activeProfile != .quiz || quizUsesDocuments }

    // MARK: Menu bar answer

    @Published var menuBarLength = MenuBarAnswerLength(rawValue: UserDefaults.standard.string(forKey: "menuBarAnswerLength") ?? "") ?? .medium {
        didSet { UserDefaults.standard.set(menuBarLength.rawValue, forKey: "menuBarAnswerLength") }
    }
    @Published var menuBarPrefersTranslation = UserDefaults.standard.bool(forKey: "menuBarPrefersTranslation") {
        didSet { UserDefaults.standard.set(menuBarPrefersTranslation, forKey: "menuBarPrefersTranslation") }
    }
    var quizResults: QuizResults { QuizResults(replies, pending: generating) }
    /// Prefer a finished answer for both the menu and the copy action.
    var menuBarReply: ModelReply? {
        profile == .quiz ? quizResults.preferredReply : Self.preferredReply(in: replies)
    }

    var hasContent: Bool {
        generating || !replies.isEmpty || !errorMessage.isEmpty || !meetingNotice.isEmpty || question != nil
    }
    /// Highest-quality available answer (ordered slowest/best last).
    var primaryCopyTarget: ModelReply? {
        menuBarReply
    }
    static func preferredReply(in replies: [ModelReply]) -> ModelReply? {
        replies.last { !$0.generating && $0.errorMessage.isEmpty && !$0.text.isEmpty && !$0.isMeetingStatus }
            ?? replies.first { $0.generating && !$0.text.isEmpty && !$0.isMeetingStatus }
    }
    func phase(for reply: ModelReply) -> String {
        phase.isEmpty ? (reply.phase.isEmpty ? "正在生成…" : reply.phase) : phase
    }
    @Published var backend = GeminiBackend(rawValue: UserDefaults.standard.string(forKey: "geminiBackend") ?? "") ?? .studio {
        didSet {
            UserDefaults.standard.set(backend.rawValue, forKey: "geminiBackend")
            token = nil; caches = [:]; uncacheableKeys = [:]; cacheStates = [:]; cacheError = ""
            busyUntil = [:]; connectionStatus = ""
            // DeepSeek runs only on Vertex: leaving Vertex drops it from the selection.
            if backend == .studio, selectedModels.contains(where: \.isPartner) {
                selectedModels = selectedModels.filter { !$0.isPartner }
            }
            syncInBackground()
        }
    }
    @Published private(set) var hasKey = CredentialStore.hasGeminiKey
    @Published var keyDraft = ""
    @Published var keyMessage = ""
    /// Vertex only; empty means the project gcloud is configured with.
    @Published var project = UserDefaults.standard.string(forKey: "vertexProject") ?? "" {
        didSet {
            UserDefaults.standard.set(project, forKey: "vertexProject")
            resolvedProject = nil; caches = [:]; uncacheableKeys = [:]; cacheStates = [:]; cacheError = ""
            scheduleCacheRefresh()
        }
    }
    @Published var flashFallback = UserDefaults.standard.object(forKey: "flashFallback") as? Bool ?? true {
        didSet { UserDefaults.standard.set(flashFallback, forKey: "flashFallback"); scheduleCacheRefresh(after: 0) }
    }
    @Published private(set) var detectedProject = ""
    @Published private(set) var connectionStatus = ""
    @Published private(set) var testingConnection = false
    @Published private(set) var cacheStates: [AnswerModel: CacheState] = [:]
    @Published private(set) var cacheError = ""
    var cacheStatus: String {
        if !cacheError.isEmpty { return cacheError }
        let targets = cacheTargets
        guard !documents.isEmpty, !targets.isEmpty else { return "" }
        let active = targets.compactMap { model in cacheStates[model].map { (model, $0) } }
        let building = active.compactMap { if case .building = $0.1 { return $0.0.shortTitle }; return nil }
        if !building.isEmpty { return "正在为 " + building.joined(separator: "、") + " 预读资料…" }
        if let failed = active.first(where: { if case .failed = $0.1 { return true }; return false }),
           case .failed(let msg) = failed.1 {
            return "\(failed.0.shortTitle) 预读失败：\(msg)"
        }
        let ready = active.compactMap { if case .ready = $0.1 { return $0.0.shortTitle }; return nil }
        if !ready.isEmpty { return ready.joined(separator: "、") + " 已预读资料 · 缓存会自动续期" }
        if active.count == targets.count, active.allSatisfy({ if case .tooSmall = $0.1 { return true }; return false }) {
            return "资料较少，无需预读缓存"
        }
        return ""
    }
    @Published var mode = AnswerMode(rawValue: UserDefaults.standard.string(forKey: "answerMode") ?? "") ?? .short {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "answerMode") }
    }
    @Published private(set) var libraryMessage = ""
    /// Supplied by AppModel: the latest transcript lines, oldest first.
    var transcriptProvider: (() -> String)?
    private let directory: URL
    private var index: URL { directory.appendingPathComponent("library.json") }
    private var inflight: [UUID: Task<Void, Error>] = [:]
    private var answerTask: Task<Void, Never>?
    private var cardTasks: [AnswerModel: Task<Void, Never>] = [:]
    private var reuploadTask: Task<[[String: Any]], Error>?
    private var vertexRefreshTask: Task<GeminiClient, Error>?
    private var runID = UUID()
    /// When the answer on screen was asked for.
    private var askedAt = Date()
    private var token: (value: String, expiresAt: Date)?
    private var resolvedProject: String?
    /// After a 429 from a reasoning model, go straight to Flash for a while instead of paying for each refusal.
    private var busyUntil: [AnswerModel: Date] = [:]
    private static let busyCooldown: TimeInterval = 180
    private struct PromptCache: Codable { let key: String; let name: String; var expiresAt: Date }
    /// Per-model Flash context caches, saved so a relaunch within their hour reuses them.
    private var caches: [AnswerModel: PromptCache] = {
        guard let data = UserDefaults.standard.data(forKey: "flashCaches"),
              let decoded = try? JSONDecoder().decode([String: PromptCache].self, from: data) else { return [:] }
        var map: [AnswerModel: PromptCache] = [:]
        for (raw, value) in decoded {
            if let model = AnswerModel(rawValue: raw) { map[model] = value }
        }
        return map
    }() {
        didSet {
            let encoded = Dictionary(uniqueKeysWithValues: caches.map { ($0.key.rawValue, $0.value) })
            UserDefaults.standard.set(try? JSONEncoder().encode(encoded), forKey: "flashCaches")
        }
    }
    private var cacheBuilds: [AnswerModel: (key: String, task: Task<PromptCache?, Error>)] = [:]
    private var uncacheableKeys: [AnswerModel: String] = [:]
    private var cacheRefresh: Task<Void, Never>?
    private var encodedFiles: (key: String, parts: [[String: Any]])?
    private var partnerFiles: (key: String, parts: [[String: Any]])?
    private var preparingFiles: (key: String, task: Task<[[String: Any]], Error>)?
    private var usableDocuments: [KnowledgeDocument] { documents.filter { $0.mime != "application/vnd.ms-excel" } }

    /// The library as text and images for DeepSeek; extracted off the main thread, reused until it changes.
    private func partnerFileParts() async -> [[String: Any]] {
        let prompts = prompts
        let key = prompts.documentKey + "\n" + documents.map(\.id.uuidString).joined(separator: ",")
        if let partnerFiles, partnerFiles.key == key { return partnerFiles.parts }
        let files = usableDocuments.map { (name: $0.name, url: localURL($0), mime: $0.mime) }
        let parts = await Task.detached(priority: .userInitiated) {
            DocumentText.parts(for: files.map { ($0.name, DocumentText.content(of: $0.url, mime: $0.mime)) }, prompts: prompts)
        }.value
        partnerFiles = (key, parts)
        return parts
    }
    private static let cacheTTL = 60 * 60

    private let configuredClient: GeminiClient?

    init(support: URL, client: GeminiClient? = nil, promptDefaults: UserDefaults = .standard) {
        self.promptDefaults = promptDefaults
        prompts = PromptSettings(defaults: promptDefaults)
        configuredClient = client
        directory = support.appendingPathComponent("Knowledge", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: index),
           let saved = try? JSONDecoder().decode([KnowledgeDocument].self, from: data) {
            documents = saved.filter { FileManager.default.fileExists(atPath: localURL($0).path) }
        }
        syncInBackground()
    }

    // MARK: Connection

    private func projectID() async throws -> String {
        let typed = project.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        if let resolvedProject { return resolvedProject }
        let configured = try await GCloud.run(["config", "get-value", "project"])
        guard !configured.isEmpty, configured != "(unset)" else {
            throw GeminiError(status: 0, message: "没有 GCP 项目：请在设置中填写项目 ID，或运行 gcloud config set project <ID>")
        }
        resolvedProject = configured; detectedProject = configured
        return configured
    }

    private func client(refresh: Bool = false) async throws -> GeminiClient {
        if let configuredClient { return configuredClient }
        switch backend {
        case .studio:
            guard let key = CredentialStore.geminiKey() else {
                throw GeminiError(status: 0, message: "请先在设置中保存 Gemini API Key")
            }
            return GeminiClient(endpoint: .studio(key: key))
        case .vertex:
            if refresh { token = nil }
            let project = try await projectID()
            if token == nil || token!.expiresAt < Date() {
                // gcloud tokens last an hour; renew well before that.
                token = (try await GCloud.run(["auth", "print-access-token"]), Date().addingTimeInterval(45 * 60))
            }
            return GeminiClient(endpoint: .vertex(project: project, token: token!.value))
        }
    }

    /// Vertex: one retry with a fresh token when the old one expired.
    private func withClient<T>(_ body: (GeminiClient) async throws -> T) async throws -> T {
        do { return try await body(try await client()) }
        catch let error as GeminiError where error.status == 401 && backend == .vertex {
            return try await body(try await client(refresh: true))
        }
    }

    /// AI Studio references uploaded files; Vertex gets the bytes inline (encoding reused until the library changes).
    private func fileParts() async throws -> [[String: Any]] {
        let studio = backend == .studio
        let files = usableDocuments.map { (doc: $0, url: localURL($0)) }
        let prompts = prompts
        let key = ([backend.rawValue, prompts.documentKey] + files.map {
            $0.doc.id.uuidString + (studio ? ($0.doc.remoteURI ?? "") : "")
        }).joined(separator: "\n")
        if let encodedFiles, encodedFiles.key == key { return encodedFiles.parts }
        if let preparingFiles, preparingFiles.key == key { return try await preparingFiles.task.value }
        let task = Task.detached(priority: .userInitiated) { () throws -> [[String: Any]] in
            var parts: [[String: Any]] = [], total = 0
            for (document, url) in files {
                if !KnowledgeFormat.geminiReadsNatively(document.mime) {
                    let content = DocumentText.content(of: url, mime: document.mime)
                    parts += DocumentText.parts(for: [(document.name, content)], budget: 2_000_000, prompts: prompts)
                } else if studio {
                    guard let uri = document.remoteURI else { throw GeminiError(status: 0, message: "资料尚未上传：\(document.name)") }
                    parts += [["text": prompts.documentLabel(document.name)], ["fileData": ["mimeType": document.mime, "fileUri": uri]]]
                } else {
                    let data = try Data(contentsOf: url)
                    total += data.count
                    guard total <= KnowledgeFormat.vertexInlineLimit else {
                        throw GeminiError(status: 0, message: "参考资料合计超过 18 MB，Vertex 请求放不下；请删除较大的资料，或改用官方 API")
                    }
                    parts += [["text": prompts.documentLabel(document.name)], ["inlineData": ["mimeType": document.mime, "data": data.base64EncodedString()]]]
                }
            }
            return parts
        }
        preparingFiles = (key, task)
        defer { if preparingFiles?.key == key { preparingFiles = nil } }
        let parts = try await task.value
        if preparingFiles?.key == key { encodedFiles = (key, parts) }
        return parts
    }

    /// Settings button: checks the key or login and tests each selected model concurrently.
    func testConnection() {
        testingConnection = true; connectionStatus = "正在测试…"
        let prompts = prompts
        let models = selectedModels
        let levels = Dictionary(uniqueKeysWithValues: models.map { ($0, thinking(for: $0)) })
        Task {
            defer { testingConnection = false }
            do {
                let client = try await client()
                let target = backend == .studio ? "官方 API" : "Vertex 项目 \(try await projectID())"
                var results: [AnswerModel: String] = [:]
                await withTaskGroup(of: (AnswerModel, String).self) { group in
                    for model in models {
                        group.addTask {
                            let started = Date()
                            do {
                                try await client.testConnection(model: model, prompts: prompts, thinking: levels[model] ?? .low)
                                return (model, String(format: "• %@ 可用（思考%@，%.1f 秒）", model.shortTitle, (levels[model] ?? .low).title, Date().timeIntervalSince(started)))
                            } catch let error as GeminiError where error.status == 429 {
                                return (model, "• \(model.shortTitle) 当前繁忙或额度受限（429）")
                            } catch {
                                return (model, "• \(model.shortTitle) 失败：\(Self.describe(error))")
                            }
                        }
                    }
                    for await (model, line) in group { results[model] = line }
                }
                let lines = models.compactMap { results[$0] }
                let allFailed = lines.allSatisfy { $0.contains("失败") }
                connectionStatus = (allFailed ? "✗ " : "✓ ") + "\(target)：\n" + lines.joined(separator: "\n")
            } catch {
                connectionStatus = "✗ " + Self.describe(error)
            }
        }
    }

    // MARK: Key (AI Studio)

    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            // Uploaded files belong to the key's project; a new key needs fresh uploads.
            if key != CredentialStore.geminiKey() { forgetRemoteReferences() }
            try CredentialStore.saveGeminiKey(key)
            hasKey = true; keyDraft = ""; keyMessage = "已保存到本机"
            syncInBackground()
        } catch { keyMessage = "无法保存：\(error.localizedDescription)" }
    }

    func deleteKey() {
        do {
            try CredentialStore.deleteGeminiKey(); hasKey = false; keyMessage = "已从本机删除"
            if backend == .studio { caches = [:]; uncacheableKeys = [:]; cacheStates = [:] }
        }
        catch { keyMessage = "无法删除：\(error.localizedDescription)" }
    }

    // MARK: Context cache (per Flash model)

    private var cacheTargets: [AnswerModel] {
        var list = selectedModels.filter(\.supportsCache)
        if selectedModels.contains(where: \.isDeepReasoning), flashFallback, !list.contains(.flash) {
            list.append(.flash)
        }
        return AnswerModel.normalized(list, fallback: [])
    }
    private func cacheKey(for model: AnswerModel) -> String {
        let docKeys: [String] = backend == .studio
            ? documents.map { KnowledgeFormat.geminiReadsNatively($0.mime) ? ($0.remoteURI ?? $0.id.uuidString) : $0.id.uuidString }
            : documents.map(\.id.uuidString)
        let projectKey = backend == .vertex ? project : ""
        let library = prompts.documentKey
        let prefix = [backend.rawValue, projectKey, model.rawValue, prompts.system]
        return (prefix + (library.isEmpty ? [] : [library]) + docKeys).joined(separator: "\n")
    }

    /// Debounced so typing in the prompt editors does not rebuild on every keystroke.
    private func scheduleCacheRefresh(after seconds: Double = 2) {
        cacheRefresh?.cancel()
        cacheRefresh = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            syncInBackground()
        }
    }

    /// Returns a warm cache for one Flash model, building or extending it as needed.
    /// nil means send the files directly (no files, unsupported models, or too few tokens).
    private func readyCache(_ client: GeminiClient, for model: AnswerModel) async -> String? {
        guard model.supportsCache, !documents.isEmpty else {
            cacheStates[model] = nil
            return nil
        }
        if backend == .studio, documents.contains(where: { $0.needsUpload() }) {
            return nil
        }
        let key = cacheKey(for: model)
        if uncacheableKeys[model] == key {
            cacheStates[model] = .tooSmall
            return nil
        }
        if let current = caches[model], current.key == key, current.expiresAt.timeIntervalSinceNow > 120 {
            if current.expiresAt.timeIntervalSinceNow < Double(Self.cacheTTL) / 2 {
                Task { if let date = try? await client.extendCache(name: current.name, ttl: Self.cacheTTL), caches[model]?.name == current.name { caches[model]?.expiresAt = date } }
            }
            cacheStates[model] = .ready
            return current.name
        }
        if let build = cacheBuilds[model], build.key == key { return try? await build.task.value?.name }
        let system = prompts.system
        let files: [[String: Any]]
        do { files = try await fileParts() } catch { cacheStates[model] = .failed(Self.describe(error)); return nil }
        guard !files.isEmpty, cacheKey(for: model) == key else { return nil }
        if let build = cacheBuilds[model], build.key == key { return try? await build.task.value?.name }
        let task = Task { () throws -> PromptCache? in
            for attempt in 1... {
                do {
                    let created = try await client.createCache(model: model, system: system, fileParts: files, ttl: Self.cacheTTL)
                    return PromptCache(key: key, name: created.name, expiresAt: created.expiresAt)
                } catch let error as GeminiError where error.isCacheTooSmall {
                    return nil
                } catch where attempt < 3 && GeminiError.isTransient(error) {
                    continue
                }
            }
            return nil
        }
        cacheBuilds[model] = (key, task)
        cacheStates[model] = .building
        defer { if cacheBuilds[model]?.key == key { cacheBuilds[model] = nil } }
        do {
            guard let built = try await task.value else {
                guard cacheKey(for: model) == key else { return nil }
                uncacheableKeys[model] = key
                cacheStates[model] = .tooSmall
                return nil
            }
            guard cacheKey(for: model) == key else {
                Task { await client.deleteCache(name: built.name) }
                return nil
            }
            if let old = caches[model], old.name != built.name { Task { await client.deleteCache(name: old.name) } }
            caches[model] = built
            cacheStates[model] = .ready
            return built.name
        } catch {
            guard cacheKey(for: model) == key else { return nil }
            cacheStates[model] = .failed(Self.describe(error))
            return nil
        }
    }

    func localURL(_ document: KnowledgeDocument) -> URL {
        directory.appendingPathComponent("\(document.id.uuidString).\(document.fileExtension ?? "pdf")")
    }

    func status(of document: KnowledgeDocument) -> String {
        if document.mime == "application/vnd.ms-excel" { return "旧版 .xls 已跳过，请转存为 .xlsx 后重新添加" }
        if !KnowledgeFormat.geminiReadsNatively(document.mime) { return "本机转换 · 回答时随请求发送" }
        if backend == .vertex {
            let bytes = (try? FileManager.default.attributesOfItem(atPath: localURL(document).path)[.size] as? NSNumber)?.int64Value ?? 0
            return "本地保存 · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) · 每次回答随请求发送"
        }
        if uploading.contains(document.id) { return "正在上传到 Gemini…" }
        if !document.needsUpload(), let expiresAt = document.expiresAt {
            return "已上传 · 引用有效至 " + expiresAt.formatted(.dateTime.month().day().hour().minute())
        }
        return hasKey ? "待上传（生成回答前会自动上传）" : "保存 Gemini Key 后自动上传"
    }

    // MARK: Library

    func add(_ urls: [URL]) {
        var rejected: [String] = []
        for url in urls {
            if url.pathExtension.lowercased() == "xls" {
                rejected.append("\(url.lastPathComponent) 请转存为 .xlsx 后添加"); continue
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            guard let mime = KnowledgeFormat.mimeType(for: url), size <= KnowledgeFormat.maxBytes else {
                rejected.append("\(url.lastPathComponent) 格式不支持或超过 2 GB"); continue
            }
            let document = KnowledgeDocument(id: UUID(), name: url.lastPathComponent, mimeType: mime,
                                             fileExtension: url.pathExtension.lowercased())
            do {
                try FileManager.default.copyItem(at: url, to: localURL(document))
                documents.append(document)
            } catch { rejected.append("\(url.lastPathComponent) \(error.localizedDescription)") }
        }
        libraryMessage = rejected.isEmpty ? "" : "未添加：" + rejected.joined(separator: "、")
        persist()
        syncInBackground()
    }

    func remove(_ document: KnowledgeDocument) {
        inflight[document.id]?.cancel()
        documents.removeAll { $0.id == document.id }
        try? FileManager.default.removeItem(at: localURL(document))
        persist()
        scheduleCacheRefresh(after: 0)
        if let remoteName = document.remoteName, let key = CredentialStore.geminiKey() {
            Task { await GeminiClient(endpoint: .studio(key: key)).deleteFile(remoteName: remoteName) }
        }
    }

    /// AI Studio: uploads new or expiring files ahead of time and warms caches for selected Flash models.
    /// Vertex: resolves the project and warms caches for selected Flash models.
    func syncInBackground() {
        Task {
            cacheError = ""
            do {
                guard !documents.isEmpty else { cacheStates = [:]; return }
                if backend == .studio, !hasKey, configuredClient == nil {
                    if documents.isEmpty || cacheTargets.isEmpty { cacheStates = [:] }
                    return
                }
                let client = try await client()
                if backend == .studio, documents.contains(where: { $0.needsUpload() }) {
                    try await syncAll(client)
                }
                let targets = cacheTargets
                if documents.isEmpty || targets.isEmpty {
                    cacheStates = [:]
                } else {
                    await withTaskGroup(of: Void.self) { group in
                        for target in targets {
                            group.addTask { @MainActor in
                                _ = await self.readyCache(client, for: target)
                            }
                        }
                    }
                }
            } catch {
                cacheError = Self.describe(error)
            }
        }
    }

    /// Called when a meeting starts, so its first answer does not wait for a file whose reference
    /// expired while the app stayed open. Uploads only: caches cost money and are built when needed.
    func refreshUploads() {
        guard backend == .studio, documents.contains(where: { $0.needsUpload() }) else { return }
        // A failure is not shown here; the next answer uploads again and reports it.
        Task { try? await syncAll(try await client()) }
    }

    private func syncAll(_ client: GeminiClient) async throws {
        let ids = documents.filter { $0.needsUpload() }.map(\.id)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await self.ensureUploaded(id, client: client) } }
            try await group.waitForAll()
        }
    }

    /// Joins an upload already in flight instead of sending the same file twice.
    private func ensureUploaded(_ id: UUID, client: GeminiClient) async throws {
        if let running = inflight[id] { _ = try await running.value; return }
        guard let document = documents.first(where: { $0.id == id }), document.needsUpload() else { return }
        let file = localURL(document)
        let upload = Task { @MainActor in
            let remote = try await client.upload(file, displayName: document.name, mimeType: document.mime)
            try Task.checkCancellation()
            guard let position = documents.firstIndex(where: { $0.id == id }) else { return }
            documents[position].remoteName = remote.name
            documents[position].remoteURI = remote.uri
            documents[position].expiresAt = remote.expiresAt
            persist()
        }
        inflight[id] = upload; uploading.insert(id)
        defer { inflight[id] = nil; uploading.remove(id) }
        try await upload.value
    }

    private func forgetRemoteReferences() {
        for position in documents.indices {
            documents[position].remoteName = nil; documents[position].remoteURI = nil; documents[position].expiresAt = nil
        }
        caches = [:]; uncacheableKeys = [:]; cacheStates = [:]
        persist()
    }

    private func persist() {
        do { try JSONEncoder().encode(documents).write(to: index, options: .atomic) }
        catch { libraryMessage = "无法保存资料列表：\(error.localizedDescription)" }
    }

    // MARK: Past answers

    /// A meeting answer that left the screen, kept so it can be read again.
    struct PastAnswer: Identifiable {
        let id = UUID()
        let askedAt: Date
        let question: ManualQuestion?
        let replies: [ModelReply]
        let transcript: String

        var title: String {
            let typed = question?.text ?? ""
            let line = (typed.isEmpty ? Markdown.preview(replies[0].text) : "问：" + typed).prefix { !$0.isNewline }
            return askedAt.formatted(date: .omitted, time: .shortened) + "  " + (line.count > 36 ? line.prefix(36) + "…" : line)
        }
    }
    static let maxPastAnswers = 20
    @Published private(set) var pastAnswers: [PastAnswer] = []
    /// Receives every finished meeting answer; AppModel adds it to the session record.
    var onAnswer: ((ModelReply, ManualQuestion?) -> Void)?

    /// Must run before the answer on screen is replaced or cleared.
    private func keepCurrentAnswer() {
        var finished = replies.filter { !$0.generating && !$0.text.isEmpty && !$0.isMeetingStatus }
        for index in finished.indices { finished[index].copied = false }
        guard activeProfile == .conversation, !finished.isEmpty else { return }
        pastAnswers.append(PastAnswer(askedAt: askedAt, question: question, replies: finished, transcript: answerTranscript))
        pastAnswers.sort { $0.askedAt < $1.askedAt }
        pastAnswers = Array(pastAnswers.suffix(Self.maxPastAnswers))
    }

    /// Puts a past answer back on screen, ready to copy or follow up.
    func reopen(_ past: PastAnswer) {
        dismiss()
        pastAnswers.removeAll { $0.id == past.id }
        activeProfile = .conversation; visible = true
        askedAt = past.askedAt; question = past.question; replies = past.replies; answerTranscript = past.transcript
    }

    func forgetPastAnswers() { pastAnswers = [] }

    // MARK: Answer

    /// Always reads the newest transcript, so "regenerate" also picks up a
    /// question that finished after the previous click.
    func generate() { run(nil) }

    /// Re-runs the current kind of answer: the same typed question, or the transcript.
    func regenerate() { run(question) }

    @discardableResult func checkAttachmentRoom() -> Bool {
        guard attachments.count < Self.maxAttachments else {
            composerMessage = "已附加 \(Self.maxAttachments) 张图片，请先移除一张再截图"
            return false
        }
        return true
    }
    @discardableResult func attach(_ images: [ImageAttachment]) -> Bool {
        guard !images.isEmpty else { return false }
        let room = Self.maxAttachments - attachments.count
        attachments += images.prefix(max(0, room))
        composerMessage = images.count > room ? "最多附加 \(Self.maxAttachments) 张图片" : ""
        return room >= images.count
    }

    func removeAttachment(_ id: UUID) { attachments.removeAll { $0.id == id }; composerMessage = "" }

    /// Empties the typed question and the queued images.
    func clearComposer() { draft = ""; attachments = []; composerMessage = ""; followUp = nil }

    func beginFollowUp(to reply: ModelReply) {
        guard profile == .conversation, !reply.isMeetingStatus, !reply.text.isEmpty, replies.contains(where: { $0.model == reply.model }) else { return }
        let original = question?.text ?? ""
        let images = question?.images ?? []
        followUp = ReplyReference(model: reply.answeredBy ?? reply.model, question: original,
                                  images: images.isEmpty ? question?.followUp?.images ?? [] : images,
                                  answer: reply.text, transcript: answerTranscript)
    }
    func cancelFollowUp() { followUp = nil }

    /// Shows a short problem (e.g. a failed screenshot) where the answer would appear.
    /// An answer already there, finished or streaming, stays: the problem goes next to the input.
    func report(_ message: String) {
        guard replies.isEmpty else { composerMessage = message; return }
        answerTask?.cancel()
        cardTasks.values.forEach { $0.cancel() }
        cardTasks.removeAll()
        runID = UUID()
        visible = true; generating = false; phase = ""
        replies = []; question = nil; copied = false; followUp = nil; answerTranscript = ""
        meetingNotice = ""; errorMessage = message
    }

    func ask() {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty || !attachments.isEmpty else { return }
        let manual = ManualQuestion(text: typed, images: attachments, followUp: followUp)
        clearComposer()
        run(manual)
    }

    private func run(_ manual: ManualQuestion?, snapshot: String? = nil) {
        let started = Date()
        keepCurrentAnswer()
        askedAt = started
        followUp = nil
        answerTask?.cancel()
        cardTasks.values.forEach { $0.cancel() }
        cardTasks.removeAll()
        let id = UUID(); runID = id
        activeProfile = profile
        visible = true; errorMessage = ""; composerMessage = ""; phase = ""; question = manual; copied = false
        let transcript = profile == .quiz ? "" : (snapshot ?? manual?.followUp?.transcript ?? transcriptProvider?() ?? "")
        answerTranscript = transcript
        meetingNotice = ""
        if manual == nil, profile == .conversation, AnswerPrompt.isUnfinished(transcript) {
            replies = []; generating = false
            meetingNotice = AnswerPrompt.unfinished
            return
        }
        guard !transcript.isEmpty || manual != nil else {
            replies = []
            errorMessage = profile == .quiz
                ? "在下方输入题目，或粘贴 / 拖入题目截图后按 Return。"
                : "还没有转录内容。开始字幕并等对方提问后再点击，或在下方直接输入问题。"
            generating = false
            return
        }
        let models = selectedModels
        replies = models.map { ModelReply(model: $0, thinking: thinking(for: $0), phase: "等待响应…", generating: true) }
        generating = true
        phase = backend == .studio ? "正在连接 Gemini…" : "正在连接 Vertex AI…"
        answerTask = Task {
            guard runID == id, !Task.isCancelled else { return }
            do {
                let client = try await client()
                guard runID == id, !Task.isCancelled else { return }
                if needsFiles, backend == .studio, documents.contains(where: { $0.needsUpload() }) {
                    phase = "正在上传资料…"
                    try await syncAll(client)
                }
                guard runID == id, !Task.isCancelled else { return }
                if needsFiles && !documents.isEmpty { phase = "正在读取参考资料…" }
                let parts = needsFiles && models.contains(where: { !$0.isPartner }) ? try await fileParts() : []
                guard runID == id, !Task.isCancelled else { return }
                phase = ""
                await withTaskGroup(of: Void.self) { group in
                    for model in models {
                        group.addTask { @MainActor in
                            await self.runModel(model, allModels: models, initialClient: client, initialParts: parts,
                                                transcript: transcript, question: manual, started: started, run: id)
                        }
                    }
                }
            } catch {
                if runID == id && !Task.isCancelled {
                    for i in replies.indices {
                        replies[i].generating = false; replies[i].phase = ""
                        replies[i].errorMessage = Self.describe(error)
                    }
                }
            }
            if runID == id {
                generating = replies.contains(where: \.generating)
                phase = ""
            }
        }
    }

    func retryModel(_ targetModel: AnswerModel) {
        guard replies.contains(where: { $0.model == targetModel && !$0.generating }) else { return }
        let started = Date()
        let transcript = answerTranscript
        guard !transcript.isEmpty || question != nil else { return }
        let id = runID
        let allModels = replies.map(\.model)
        let currentQuestion = question
        cardTasks[targetModel]?.cancel()
        updateReply(for: targetModel, run: id) { reply in
            reply = ModelReply(model: targetModel, thinking: thinking(for: targetModel), phase: "正在连接…", generating: true)
        }
        generating = true
        cardTasks[targetModel] = Task {
            defer { if runID == id { cardTasks[targetModel] = nil } }
            guard runID == id, !Task.isCancelled else { return }
            do {
                let client = try await client()
                guard runID == id, !Task.isCancelled else { return }
                if needsFiles, backend == .studio, documents.contains(where: { $0.needsUpload() }) {
                    updateReply(for: targetModel, run: id) { $0.phase = "正在上传资料…" }
                    try await syncAll(client)
                }
                let parts = needsFiles && !targetModel.isPartner ? try await fileParts() : []
                await runModel(targetModel, allModels: allModels, initialClient: client, initialParts: parts,
                               transcript: transcript, question: currentQuestion, started: started, run: id)
            } catch {
                if runID == id && !Task.isCancelled {
                    updateReply(for: targetModel, run: id) { reply in
                        reply.generating = false
                        reply.phase = ""
                        reply.errorMessage = Self.describe(error)
                    }
                }
            }
            if runID == id { generating = replies.contains(where: \.generating) }
        }
    }

    private func updateReply(for model: AnswerModel, run id: UUID, _ mutate: (inout ModelReply) -> Void) {
        guard runID == id, let index = replies.firstIndex(where: { $0.model == model }) else { return }
        mutate(&replies[index])
    }

    private func recoverMissingFiles() async throws -> [[String: Any]] {
        if let existing = reuploadTask { return try await existing.value }
        let task = Task { @MainActor in
            self.forgetRemoteReferences()
            let client = try await self.client()
            try await self.syncAll(client)
            return try await self.fileParts()
        }
        reuploadTask = task
        defer { reuploadTask = nil }
        return try await task.value
    }

    private func refreshClient() async throws -> GeminiClient {
        if let existing = vertexRefreshTask { return try await existing.value }
        let task = Task { @MainActor in
            try await self.client(refresh: true)
        }
        vertexRefreshTask = task
        defer { vertexRefreshTask = nil }
        return try await task.value
    }

    private func runModel(_ targetModel: AnswerModel, allModels: [AnswerModel],
                          initialClient: GeminiClient, initialParts: [[String: Any]],
                          transcript: String, question: ManualQuestion?, started: Date, run id: UUID) async {
        var currentClient = initialClient
        var currentParts = initialParts
        var retriedAuth = false
        var retriedFiles = false

        while runID == id, !Task.isCancelled {
            do {
                try await executeModel(targetModel, allModels: allModels, client: currentClient, parts: currentParts,
                                       transcript: transcript, question: question, started: started, run: id)
                updateReply(for: targetModel, run: id) { reply in
                    reply.finishedSeconds = Date().timeIntervalSince(started)
                    if activeProfile == .conversation, !reply.isMeetingStatus, !reply.text.isEmpty, reply.firstSentenceSeconds == nil {
                        reply.firstSentenceSeconds = reply.finishedSeconds
                    }
                    reply.generating = false
                    reply.phase = ""
                }
                if runID == id, activeProfile == .conversation, let reply = replies.first(where: { $0.model == targetModel }),
                   !reply.text.isEmpty, !reply.isMeetingStatus {
                    onAnswer?(reply, question)
                }
                return
            } catch let error as GeminiError where !retriedAuth && error.status == 401 && backend == .vertex && (replies.first(where: { $0.model == targetModel })?.raw.isEmpty ?? true) {
                retriedAuth = true
                if let refreshed = try? await refreshClient() { currentClient = refreshed; continue }
                updateReply(for: targetModel, run: id) { $0.generating = false; $0.phase = ""; $0.errorMessage = Self.describe(error) }
                return
            } catch let error as GeminiError where !retriedFiles && backend == .studio && error.isMissingFile && (replies.first(where: { $0.model == targetModel })?.raw.isEmpty ?? true) {
                retriedFiles = true
                updateReply(for: targetModel, run: id) { $0.phase = "资料引用已失效，正在重新上传…" }
                do { currentParts = try await recoverMissingFiles(); continue }
                catch {
                    updateReply(for: targetModel, run: id) { $0.generating = false; $0.phase = ""; $0.errorMessage = Self.describe(error) }
                    return
                }
            } catch {
                if runID == id && !Task.isCancelled {
                    updateReply(for: targetModel, run: id) { reply in
                        reply.generating = false
                        reply.phase = ""
                        reply.errorMessage = Self.describe(error)
                    }
                }
                return
            }
        }
    }

    private func executeModel(_ targetModel: AnswerModel, allModels: [AnswerModel],
                              client: GeminiClient, parts: [[String: Any]],
                              transcript: String, question: ManualQuestion?, started: Date, run id: UUID) async throws {
        if targetModel.supportsCache {
            try await executeCachedModel(targetModel, slot: targetModel, client: client, parts: parts,
                                         transcript: transcript, question: question, started: started, run: id)
            return
        }
        let canFallback = flashFallback && targetModel.isDeepReasoning && !allModels.contains(.flash)
        if canFallback && (busyUntil[targetModel] ?? .distantPast) > Date() {
            updateReply(for: targetModel, run: id) { $0.fellBack = true }
            try await executeCachedModel(.flash, slot: targetModel, client: client, parts: parts,
                                         transcript: transcript, question: question, started: started, run: id)
            return
        }
        do {
            try await stream(client, model: targetModel, slot: targetModel, cache: nil, parts: parts,
                             transcript: transcript, question: question, started: started, run: id)
        } catch let error as GeminiError where error.status == 429 && (replies.first(where: { $0.model == targetModel })?.raw.isEmpty ?? true) {
            guard canFallback else {
                if allModels.contains(.flash) {
                    throw GeminiError(status: 429, message: "\(targetModel.shortTitle) 当前繁忙（429），可直接参考 3.8 Flash 的回答")
                }
                throw error
            }
            busyUntil[targetModel] = Date().addingTimeInterval(Self.busyCooldown)
            updateReply(for: targetModel, run: id) {
                $0.fellBack = true
                $0.phase = "\(targetModel.shortTitle) 繁忙，改用 3.8 Flash…"
            }
            try await executeCachedModel(.flash, slot: targetModel, client: client, parts: parts,
                                         transcript: transcript, question: question, started: started, run: id)
        }
    }

    private func executeCachedModel(_ actualModel: AnswerModel, slot targetModel: AnswerModel,
                                    client: GeminiClient, parts: [[String: Any]],
                                    transcript: String, question: ManualQuestion?, started: Date, run id: UUID) async throws {
        let key = cacheKey(for: actualModel)
        var name: String?
        if activeProfile == .conversation && !usableDocuments.isEmpty {
            if let current = caches[actualModel], current.key == key, current.expiresAt.timeIntervalSinceNow > 120 {
                name = current.name
            }
            if name == nil || (caches[actualModel]?.expiresAt.timeIntervalSinceNow ?? 0) < Double(Self.cacheTTL) / 2 {
                if uncacheableKeys[actualModel] != key {
                    Task { _ = await readyCache(client, for: actualModel) }
                }
            }
        }
        do {
            try await stream(client, model: actualModel, slot: targetModel, cache: name,
                             parts: parts, transcript: transcript, question: question, started: started, run: id)
        } catch let error as GeminiError where name != nil && error.isMissingCache
            && (replies.first(where: { $0.model == targetModel })?.raw.isEmpty ?? true) {
            if caches[actualModel]?.name == name {
                caches[actualModel] = nil
                Task { _ = await readyCache(client, for: actualModel) }
            }
            try await stream(client, model: actualModel, slot: targetModel, cache: nil,
                             parts: parts, transcript: transcript, question: question, started: started, run: id)
        }
    }

    private func stream(_ client: GeminiClient, model: AnswerModel, slot targetModel: AnswerModel,
                        cache: String?, parts: [[String: Any]],
                        transcript: String, question: ManualQuestion?, started: Date, run id: UUID) async throws {
        let level = replies.first(where: { $0.model == targetModel })?.thinking ?? thinking(for: targetModel)
        let quiz = activeProfile == .quiz
        let prompts = prompts
        let mode = mode
        var files = quiz && !quizUsesDocuments ? [] : parts
        if model.isPartner {
            if needsFiles && !documents.isEmpty {
                updateReply(for: targetModel, run: id) { $0.phase = "正在读取参考资料…" }
                files = await partnerFileParts()
            } else {
                files = []
            }
        }
        try Task.checkCancellation()
        updateReply(for: targetModel, run: id) {
            $0.answeredBy = model
            let thinkingNote = $0.thinking.rank >= ThinkingLevel.medium.rank ? "（思考\($0.thinking.title)）" : ""
            $0.phase = (question?.images.isEmpty == false ? "正在读取图片并生成…" : "正在生成…") + thinkingNote
        }
        let send = { [self] in
            guard runID == id, !Task.isCancelled else { throw CancellationError() }
            try await client.streamAnswer(model: model, prompts: prompts, fileParts: files, cache: quiz ? nil : cache,
                                          transcript: transcript, question: question, mode: mode,
                                          thinking: level, quiz: quiz) { chunk in
                self.updateReply(for: targetModel, run: id) { reply in
                    if reply.firstTokenSeconds == nil {
                        reply.firstTokenSeconds = Date().timeIntervalSince(started)
                    }
                    reply.raw += chunk
                    if quiz { reply.text = AnswerPrompt.cleanQuizAnswer(reply.raw); reply.translation = "" }
                    else {
                        (reply.text, reply.translation) = AnswerPrompt.splitTranslation(reply.raw)
                        if reply.firstSentenceSeconds == nil, !reply.isMeetingStatus,
                           AnswerPrompt.firstSentenceEnd(reply.text, finished: reply.raw.last?.isNewline == true || reply.raw.contains(AnswerPrompt.translationMarker)) != nil {
                            reply.firstSentenceSeconds = Date().timeIntervalSince(started)
                        }
                    }
                }
            }
        }
        do { try await send() }
        catch where GeminiError.isTransient(error) && (replies.first(where: { $0.model == targetModel })?.raw.isEmpty ?? true) && runID == id {
            updateReply(for: targetModel, run: id) { $0.phase = "响应较慢，正在重试…" }
            try await send()
        }
    }

    func selectMode(_ next: AnswerMode) {
        guard next != mode else { return }
        mode = next
        if visible && (generating || !replies.isEmpty) { run(question, snapshot: answerTranscript) }
    }

    /// Briefly flips the toolbar copy button to a checkmark; the view does the pasteboard write.
    func markCopied() {
        copied = true
        Task { try? await Task.sleep(nanoseconds: 1_200_000_000); copied = false }
    }

    /// Briefly flips one reply card's copy button to a checkmark.
    func markCopied(model: AnswerModel) {
        let id = runID
        updateReply(for: model, run: id) { $0.copied = true }
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            self.updateReply(for: model, run: id) { $0.copied = false }
        }
    }

    func dismiss() {
        keepCurrentAnswer()
        answerTask?.cancel()
        cardTasks.values.forEach { $0.cancel() }
        cardTasks.removeAll()
        runID = UUID()
        visible = false; generating = false; phase = ""; errorMessage = ""; composerMessage = ""; meetingNotice = ""
        replies = []; question = nil; copied = false; followUp = nil; answerTranscript = ""
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return "Gemini 请求超时，请重试"
            case .notConnectedToInternet, .networkConnectionLost: return "网络不可用，请检查连接后重试"
            default: return error.localizedDescription
            }
        }
        guard let error = error as? GeminiError else { return error.localizedDescription }
        if error.message.localizedCaseInsensitiveContains("API key") { return "Gemini API Key 无效，请在设置中重新保存" }
        switch error.status {
        case 401: return error.message.hasPrefix("gcloud") ? error.message : "gcloud 登录已过期，请在终端运行 gcloud auth login"
        case 403 where error.message.localizedCaseInsensitiveContains("aiplatform") || error.message.localizedCaseInsensitiveContains("Vertex"):
            return "当前 gcloud 账号无权在该项目使用 Vertex AI（或项目未启用 Vertex AI API / 未关联结算账号）"
        case 429: return "模型当前繁忙或额度受限（429），请稍后重试"
        default: return error.message
        }
    }
}
