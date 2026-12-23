import Foundation
import NaturalLanguage

struct CaptionSegment: Identifiable, Equatable {
    let id: UUID
    let english: String
    let created: Date
    let revision: Int
    let bufferedSeconds: Double
    init(id: UUID = UUID(), english: String, created: Date = Date(), revision: Int = 0, bufferedSeconds: Double = 0) {
        self.id = id; self.english = english; self.created = created; self.revision = revision; self.bufferedSeconds = bufferedSeconds
    }
    func revised(_ text: String) -> CaptionSegment {
        CaptionSegment(id: id, english: text, created: created, revision: revision + 1, bufferedSeconds: bufferedSeconds)
    }
}

enum SegmentChange {
    case upsert(CaptionSegment)
    case remove(UUID)
}

/// Acoustic utterances and translation segments deliberately have separate lifetimes.
/// Only real decoder events establish stability. The timer may flush an endpoint,
/// but can never confirm a partial. All clocks used for decisions are monotonic.
struct Segmenter {
    struct Configuration {
        var confirmation: Double = 0.45
        /// Budget before an unpunctuated run may be cut at a comma. Live English is
        /// already on screen, so this only delays translation; short budgets split
        /// sentences into "rising, / but the real accuracy," fragments.
        var maxWait: Double = 4.0
        /// Minimum translatable unit for boundaries without terminal punctuation
        /// (clause fallback, endpoint carry). A lone "So" or "you know," gives the
        /// translator no context; it waits and joins the following words instead.
        /// Complete sentences ("Right?") are never held back by this.
        var minimumClauseWords = 8
        /// Sentences shorter than this that end in "." ("Um.", "So.", "Okay.") are
        /// usually ASR-punctuated fillers; they join the following sentence.
        /// "?" and "!" sentences ("Right?") always stand alone.
        var minimumSentenceWords = 3
    }
    var configuration = Configuration()
    private var carry = ""
    private var carrySince: Double?
    private var lead = ""
    private var leadSince: Double?
    private var active = ""
    private var committed: [CaptionSegment] = []
    /// Words of `committed`, cached so partials never re-tokenize committed text.
    private var committedWords: [String] = []
    private let sentences = SentenceSplitter()
    private let longCaptions = CaptionBreaks()
    private var checkedStable = -1
    private var previousWords: [String] = []
    private var wordSince: [Double] = []
    private var pendingSince: Double?
    private var lastAudio: Double = -.infinity
    private var currentUtterance: Int?

    var preview: String {
        // previousWords is always words(join(lead, active)).
        // Never show the whole corrected hypothesis a second time below committed text.
        if !committedWords.isEmpty && !previousWords.starts(with: committedWords) { return "" }
        return join(carry, CaptionText.render(previousWords.dropFirst(committedWords.count)))
    }

    mutating func ingest(_ text: String, final: Bool, audio: Double, utterance: Int,
                         now: Double = ProcessInfo.processInfo.systemUptime) -> [SegmentChange] {
        if let currentUtterance, utterance < currentUtterance { return [] }
        var changes: [SegmentChange] = []
        if currentUtterance != utterance {
            // A missing final must not silently discard the previous hypothesis.
            if pendingSince != nil { changes += finish(now: now) }
            currentUtterance = utterance
            lastAudio = -.infinity
        }
        let advanced = audio > lastAudio
        // Nemotron can emit the same partial every 20 ms. Preserve its timing
        // evidence without repeatedly tokenizing the entire utterance.
        if text != active {
            if pendingSince == nil && !text.isEmpty {
                lead = carry; leadSince = carrySince; carry = ""
                pendingSince = carrySince ?? now; carrySince = nil
            }
            active = text
            let full = words(lead + " " + active)
            var common = 0
            while common < min(full.count, previousWords.count), full[common] == previousWords[common] { common += 1 }
            wordSince.removeSubrange(common...)
            wordSince.append(contentsOf: repeatElement(now, count: full.count - common))
            previousWords = full
            checkedStable = -1
        }
        let full = previousWords
        lastAudio = max(lastAudio, audio)
        if final {
            changes += finish(now: now)
            // Bridge advances utterance after every final; reject late/duplicate events.
            currentUtterance = utterance + 1
            lastAudio = -.infinity
            return changes
        }
        // A revised cloud partial can retain the same word-end timestamp. Display
        // it immediately, but do not treat it as new progress for early submission.
        guard advanced else { return changes }
        let (offset, obsolete) = matchingPrefix()
        let remaining = full[offset...]
        guard !remaining.isEmpty else { return changes }
        let stableCount = wordSince[offset...].prefix { now - $0 >= configuration.confirmation }.count
        // Require a subsequent word: the end of a live hypothesis is especially revisable.
        let available = min(stableCount, remaining.count - 1)
        guard available > 0, checkedStable != available else { return changes }
        let stable = remaining.prefix(available)
        let limit = CaptionBreaks.limit(stable)
        // Revisions already paid the initial wait. A backlog of stable words
        // should also drain without waiting another full budget for every line.
        let canSplit = !obsolete.isEmpty || available >= limit || now - (pendingSince ?? now) >= configuration.maxWait
        if canSplit { checkedStable = available }
        var count: Int?
        // Keep a word of lookahead so an abbreviation doesn't close a sentence.
        let window = remaining.prefix(min(available, limit) + 1)
        if window.dropLast().contains(where: Self.endsSentence) {
            let tokens = Array(window)
            count = sentences.lengths(tokens).first { $0 < tokens.count && standsAlone(tokens, from: 0, to: $0) }
        }
        if count == nil && canSplit {
            let minimum = configuration.minimumClauseWords
            count = stable.prefix(limit).indices.last { index in
                index - remaining.startIndex + 1 >= minimum && Self.endsClause(remaining[index])
            }.map { $0 - remaining.startIndex + 1 }
            if count == nil { count = longCaptions.cut(stable, live: true) }
        }
        if let count {
            let line = CaptionText.render(remaining.prefix(count))
            let segment = obsolete.first?.revised(line) ??
                CaptionSegment(english: line, bufferedSeconds: max(0, now - (pendingSince ?? now)))
            if !obsolete.isEmpty {
                // A re-decoded prefix should not freeze preview and translation
                // until the end of a long talk. Only replace it on stable evidence.
                for old in obsolete.dropFirst() { changes.append(.remove(old.id)) }
                committed.removeLast(obsolete.count)
                committedWords.removeSubrange(offset...)
            }
            committed.append(segment); committedWords += remaining.prefix(count)
            changes.append(.upsert(segment)); pendingSince = now; checkedStable = -1
        }
        return changes
    }

    mutating func tick(now: Double = ProcessInfo.processInfo.systemUptime, force: Bool = false) -> [SegmentChange] {
        if force {
            var result = finish(now: now)
            result += flushCarry(now:now)
            return result
        }
        // Carry moves into the active hypothesis on the next utterance. Never flush
        // it independently while the decoder is refining that joined hypothesis.
        // A short carry is kept for the next utterance (it stays visible in preview)
        // and is only flushed alone when capture stops.
        guard let since = carrySince, now - since >= configuration.maxWait,
              words(carry).count >= configuration.minimumClauseWords else { return [] }
        return flushCarry(now:now)
    }

    private func matchingPrefix() -> (Int, ArraySlice<CaptionSegment>) {
        if previousWords.starts(with: committedWords) { return (committedWords.count, []) }
        var offset = 0
        var obsolete = committed[...]
        while let segment = obsolete.first {
            let tokens = words(segment.english)
            guard previousWords.dropFirst(offset).starts(with: tokens) else { break }
            offset += tokens.count
            obsolete = obsolete.dropFirst()
        }
        return (offset, obsolete)
    }

    private mutating func finish(now: Double) -> [SegmentChange] {
        let (offset, affected) = matchingPrefix()
        var obsolete = affected
        var changes: [SegmentChange] = []
        let correcting = !obsolete.isEmpty
        let tail = Array(previousWords.dropFirst(offset))
        var consumed = 0
        func publish(_ end: Int) {
            let text = CaptionText.render(tail[consumed..<end])
            if let old = obsolete.popFirst() {
                changes.append(.upsert(old.revised(text)))
            } else {
                changes.append(.upsert(CaptionSegment(english: text, bufferedSeconds: max(0, now - (pendingSince ?? now)))))
            }
            consumed = end
        }
        // Re-split long finals and corrected suffixes too. A short correction
        // still replaces the affected suffix in one revision as before.
        if correcting && tail.count <= CaptionBreaks.limit(tail[...]) {
            if !tail.isEmpty { publish(tail.count) }
        } else {
            for end in sentences.lengths(tail)
            where standsAlone(tail, from: consumed, to: end) {
                while let n = longCaptions.cut(tail[consumed..<end], live: false) { publish(consumed + n) }
                publish(end)
            }
            while let n = longCaptions.cut(tail[consumed...], live: false) { publish(consumed + n) }
            if correcting && consumed < tail.count { publish(tail.count) }
        }
        for old in obsolete { changes.append(.remove(old.id)) }
        if consumed < tail.count {
            carry = CaptionText.render(tail[consumed...])
            carrySince = leadSince ?? now
        }
        resetActive()
        return changes
    }

    private mutating func resetActive() {
        active = ""; lead = ""; leadSince = nil; committed = []; committedWords = []
        previousWords = []; wordSince = []; pendingSince = nil; checkedStable = -1
    }
    private mutating func flushCarry(now: Double) -> [SegmentChange] {
        guard !carry.isEmpty else { return [] }
        defer { carry = ""; carrySince = nil }
        return [.upsert(CaptionSegment(english: carry, bufferedSeconds: max(0, now - (carrySince ?? now))))]
    }
    /// A short "."-terminated sentence is held so it joins the next one.
    private func standsAlone(_ words: [String], from start: Int, to end: Int) -> Bool {
        guard end > start else { return false }
        if end - start >= configuration.minimumSentenceWords { return true }
        guard let last = words[end - 1].last(where: { !Self.closingMarks.contains($0) }) else { return false }
        return "?!？！".contains(last)
    }
    static let closingMarks: Set<Character> = ["\"", "'", "”", "’", ")", "]", "}", "」", "』", "）", "》", "】"]
    static func endsSentence(_ token: String) -> Bool {
        guard let last = token.last(where: { !closingMarks.contains($0) }) else { return false }
        return ".!?。！？".contains(last)
    }
    static func endsClause(_ token: String) -> Bool {
        guard let last = token.last else { return false }
        return ",;:，；：、".contains(last)
    }
    private func words(_ text: String) -> [String] { CaptionText.tokenize(text) }
    private func canonical(_ text: String) -> String { CaptionText.render(words(text)) }
    private func join(_ left: String, _ right: String) -> String { canonical(left + " " + right) }

}

/// Apple's language tokenizer handles sentence boundaries and abbreviations;
/// no course vocabulary, conjunction lists, or substring abbreviation rules.
/// NLTokenizer construction is far more expensive than tokenizing a short
/// string, so one instance is reused. Not thread-safe: owned by one Segmenter
/// on one actor.
final class SentenceSplitter {
    private let tokenizer: NLTokenizer = {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.setLanguage(.english)
        return tokenizer
    }()
    private static let closing = CharacterSet(charactersIn: "\"'”’)]}")

    /// Cumulative token counts at which a sentence ending in . ! or ? closes.
    /// Always increasing and within `1...tokens.count`.
    func lengths(_ tokens: [String]) -> [Int] {
        guard !tokens.isEmpty else { return [] }
        if tokens.contains(where: CaptionText.containsChinese) { return chineseLengths(tokens) }
        let text = tokens.joined(separator: " ")
        // UTF-8 offset where each token ends in `text`.
        var ends: [Int] = []
        ends.reserveCapacity(tokens.count)
        var offset = -1
        for token in tokens { offset += 1 + token.utf8.count; ends.append(offset) }
        tokenizer.string = text
        var result: [Int] = []
        var next = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range]
            guard let lastVisible = sentence.lastIndex(where: { !$0.isWhitespace }),
                  let last = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: Self.closing).last,
                  ".!?".contains(last) else { return true }
            // Map the sentence end to a token end. The tokenizer can also close a
            // sentence inside a token ("3.Next", "Ok?!Sure"): there is no word
            // boundary to cut at, so that end is skipped. (Counting the words of
            // each sentence instead returned counts past the last token, which
            // crashed finish() with an out-of-range index.)
            let end = text.utf8.distance(from: text.startIndex, to: text.index(after: lastVisible))
            while next < ends.count, ends[next] < end { next += 1 }
            if next < ends.count, ends[next] == end { result.append(next + 1) }
            return true
        }
        return result
    }

    /// NLTokenizer's English rules do not know Chinese marks. A Chinese or mixed
    /// line closes after 。！？ or ?!, and after "." unless it ends an English
    /// abbreviation ("Dr. Wang").
    private static let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "st", "vs", "etc", "e.g", "i.e", "no", "inc", "jr", "sr"]
    private func chineseLengths(_ tokens: [String]) -> [Int] {
        tokens.indices.compactMap { index in
            let token = tokens[index]
            guard Segmenter.endsSentence(token) else { return nil }
            let core = String(token.reversed().drop { Segmenter.closingMarks.contains($0) }.reversed())
            if core.hasSuffix("."), Self.abbreviations.contains(core.dropLast().lowercased()) { return nil }
            return index + 1
        }
    }
}

final class TranscriptJournal {
    let directory: URL
    private let json: FileHandle
    private let text: FileHandle
    private let timestampFormatter = ISO8601DateFormatter()
    private var jsonDirty = false
    private var textDirty = false
    private var closed = false

    init(root: URL) throws {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        directory = root.appendingPathComponent(stamp + "-" + UUID().uuidString.prefix(6))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let j = directory.appendingPathComponent("transcript.jsonl"), t = directory.appendingPathComponent("transcript.txt")
        FileManager.default.createFile(atPath: j.path, contents: nil)
        FileManager.default.createFile(atPath: t.path, contents: nil)
        json = try FileHandle(forWritingTo: j); text = try FileHandle(forWritingTo: t)
    }

    func record(_ values: [String: Any]) throws {
        var row = values; row["wall_time"] = timestampFormatter.string(from:Date())
        var data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]); data.append(10)
        try json.write(contentsOf:data); jsonDirty = true
    }

    // transcript.txt holds every original in capture order, including untranslated lines. Corrections only touch
    // the live tail, so each change truncates at the first affected pair and
    // rewrites that suffix instead of the whole session transcript.
    private var order: [UUID] = []
    private var segments: [UUID: CaptionSegment] = [:]
    private var translations: [UUID: String] = [:]
    private var offsets: [UUID: UInt64] = [:]
    private var textEnd: UInt64 = 0

    private var speakers: [UUID: String] = [:]
    private var answers: [UUID: String] = [:]

    /// An AI answer, kept among the lines spoken around it.
    func answer(_ text: String, translation: String, question: String, model: String) throws {
        try record(["type":"answer", "model":model, "question":question, "text":text, "translation":translation])
        var lines = ["[\(timestampFormatter.string(from:Date()))] AI 回答 · \(model)"]
        if !question.isEmpty { lines.append("问题: \(question)") }
        lines.append(text)
        if !translation.isEmpty { lines.append("中文: \(translation)") }
        let id = UUID()
        order.append(id); answers[id] = lines.joined(separator: "\n") + "\n\n"
        try rewriteText(from: order.count - 1, at: textEnd)
    }
    func upsert(_ segment: CaptionSegment, speaker: String? = nil) throws {
        if segments[segment.id] == nil { order.append(segment.id) }
        if let speaker { speakers[segment.id] = speaker }
        segments[segment.id] = segment
        // A correction invalidates the pair already written for the old revision.
        guard let position = order.lastIndex(of: segment.id) else { return }
        let cut = firstOffset(from: position)
        translations.removeValue(forKey: segment.id)
        try rewriteText(from: position, at: cut)
    }
    func remove(_ id: UUID) throws {
        segments.removeValue(forKey: id)
        guard let position = order.lastIndex(of: id) else { return }
        let cut = firstOffset(from: position)
        order.remove(at: position); offsets.removeValue(forKey: id)
        translations.removeValue(forKey: id); speakers.removeValue(forKey: id)
        try rewriteText(from: position, at: cut)
    }
    private func pair(_ segment: CaptionSegment, _ chinese: String?) -> String {
        let who = speakers[segment.id].map { " \($0)" } ?? ""
        let stamp = "[\(timestampFormatter.string(from:segment.created))]\(who)\n"
        // Chinese speech (bilingual recognizer) is kept as is, without translation.
        if chinese == "" || (chinese == nil && CaptionText.isMostlyChinese(segment.english)) { return stamp + "中文: \(segment.english)\n\n" }
        return stamp + "English: \(segment.english)\n中文: \(chinese ?? "暂未翻译")\n\n"
    }
    private func firstOffset(from position: Int) -> UInt64 {
        order[position...].lazy.compactMap { self.offsets[$0] }.first ?? textEnd
    }
    private func rewriteText(from position: Int, at cut: UInt64) throws {
        var contents = Data()
        for id in order[position...] {
            guard let entry = answers[id] ?? segments[id].map({ pair($0, translations[id]) }) else { continue }
            offsets[id] = cut + UInt64(contents.count)
            contents.append(contentsOf: entry.utf8)
        }
        if cut < textEnd { try text.truncate(atOffset: cut) }
        try text.seek(toOffset: cut)
        try text.write(contentsOf: contents)
        textEnd = cut + UInt64(contents.count); textDirty = true
    }
    func translated(_ segment: CaptionSegment, chinese: String, latency: Double) throws {
        guard segments[segment.id]?.revision == segment.revision,
              let position = order.lastIndex(of: segment.id) else { return }
        try record(["type":"translation", "id":segment.id.uuidString,"revision":segment.revision,
                    "english":segment.english,"chinese":chinese,"latency_seconds":latency,
                    "segmentation_wait_seconds":segment.bufferedSeconds,
                    "buffer_and_translation_seconds":segment.bufferedSeconds + latency])
        let cut = firstOffset(from: position)
        translations[segment.id] = chinese
        try rewriteText(from: position, at: cut)
    }

    /// FileHandle writes are immediately visible to readers. A durability sync is
    /// needed at the session boundary, not after every small real-time event.
    func finish() throws {
        guard !closed else { return }
        if jsonDirty { try json.synchronize(); jsonDirty = false }
        if textDirty { try text.synchronize(); textDirty = false }
        try json.close(); try text.close(); closed = true
    }

    deinit { try? finish() }
}
