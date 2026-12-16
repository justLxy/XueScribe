import Foundation

/// Who said a line. Only meeting mode labels speech: system audio carries the
/// other side, the microphone carries the user.
enum Speaker: String {
    case remote, local
    var label: String { self == .remote ? "对方" : "我" }
}

struct CaptionEntry: Identifiable, Equatable {
    let id: UUID
    var english: String
    var chinese: String?
    var speaker: Speaker? = nil
}
struct CaptionHistory {
    private(set) var entries: [CaptionEntry] = []
    var latestCompleted: CaptionEntry? { entries.last { $0.chinese != nil } }
    mutating func append(id:UUID, english:String, speaker:Speaker? = nil, limit:Int) {
        entries.append(CaptionEntry(id:id,english:english,chinese:nil,speaker:speaker)); trim(to:limit)
    }
    mutating func upsert(_ segment: CaptionSegment, speaker: Speaker? = nil, limit: Int) {
        // Revisions and translations target the newest entries; search from the end.
        if let index = entries.lastIndex(where: { $0.id == segment.id }) {
            entries[index].english = segment.english
            entries[index].chinese = nil
        } else { append(id: segment.id, english: segment.english, speaker: speaker, limit: limit) }
    }
    mutating func remove(_ id: UUID) { entries.removeAll { $0.id == id } }
    mutating func translate(id:UUID, chinese:String) {
        guard let index = entries.lastIndex(where: { $0.id == id }) else { return }
        entries[index].chinese = chinese
    }
    mutating func trim(to limit:Int) {
        if entries.count > limit { entries.removeFirst(entries.count-limit) }
    }
}

/// Keep word order, negations, numbers and signs. Ignore case, spacing and sentence punctuation.
enum EchoFilter {
    /// The two decoders have independent endpoints. Track when each word first
    /// appeared, not when a whole (sometimes 30-second) turn began or ended.
    struct Hypothesis {
        private var words: [String] = []
        private var times: [Double] = []

        mutating func update(_ text: String, at time: Double) {
            let next = tokens(text)
            var common = 0
            while common < min(words.count, next.count), words[common] == next[common] { common += 1 }
            times.removeSubrange(common...)
            times.append(contentsOf: repeatElement(time, count: next.count - common))
            words = next
        }

        /// Require one contiguous match in a single system hypothesis. Do not
        /// splice around a negation or substitute a different number.
        private func contains(_ phrase: ArraySlice<String>, from start: Double, to end: Double) -> Bool {
            guard phrase.count >= 4, words.count >= phrase.count else { return false }
            for i in 0...(words.count - phrase.count) where words[i] == phrase.first {
                let j = i + phrase.count
                guard abs(times[i] - start) <= 1.2 || abs(times[j - 1] - end) <= 1.2,
                      words[i..<j].elementsEqual(phrase) else { continue }
                if i > 0, Self.modifiers.contains(words[i - 1]) { continue }
                if j < words.count, ["%", "％"].contains(words[j]) { continue }
                return true
            }
            return false
        }

        private static let modifiers: Set<String> = ["not", "never", "no", "don't", "不", "没", "别", "+", "-", "−"]

        /// Filter complete mic sentences independently. Keep a user's own
        /// follow-up, even when ASR put it in the same utterance as an echo.
        func filtered(_ text: String, against remote: [Hypothesis],
                      hasEcho: (ClosedRange<Double>) -> Bool) -> String {
            guard words.count >= 4, !remote.isEmpty else { return text }
            func echoed(_ range: Range<Int>) -> Bool {
                guard range.count >= 4 else { return false }
                let from = times[range.lowerBound], to = times[range.upperBound - 1]
                return remote.contains { $0.contains(words[range], from: from, to: to) }
                    && hasEcho((from - 0.8)...(max(from, to) + 0.25))
            }
            if echoed(words.indices) { return "" }
            let pieces = CaptionText.tokenize(text)
            var kept: [String] = []
            var start = 0, offset = 0
            for i in pieces.indices where i == pieces.count - 1 || Segmenter.endsSentence(pieces[i]) {
                let sentence = pieces[start...i]
                let next = offset + tokens(CaptionText.render(sentence)).count
                guard next <= words.count else { return text }
                if !echoed(offset..<next) {
                    kept.append(contentsOf: sentence)
                }
                offset = next
                start = i + 1
            }
            guard offset == words.count, kept.count != pieces.count else { return text }
            return CaptionText.render(kept)
        }
    }

    static func isEcho(local: String, recentRemote: [String]) -> Bool {
        var mic = Hypothesis()
        mic.update(local, at: 0)
        let remote = recentRemote.map { text -> Hypothesis in
            var track = Hypothesis()
            track.update(text, at: 0)
            return track
        }
        return !local.isEmpty && mic.filtered(local, against: remote, hasEcho: { _ in true }).isEmpty
    }

    private static func tokens(_ text: String) -> [String] {
        var result: [String] = [], word = ""
        func flush() { if !word.isEmpty { result.append(word); word = "" } }
        let chars = Array(text.lowercased())
        for (i, c) in chars.enumerated() {
            if CaptionText.isHan(c) { flush(); result.append(String(c)) }
            else if c.isLetter || c.isNumber || c == "'" || c == "’" { word.append(c == "’" ? "'" : c) }
            else if c == ".", i > 0, i + 1 < chars.count, chars[i-1].isNumber, chars[i+1].isNumber { word.append(c) }
            else { flush(); if "+-−%％".contains(c) { result.append(String(c)) } }
        }
        flush()
        return result
    }
}

/// Full recognizer hypotheses, independent of when the subtitle segmenter or translator commits a line.
struct ConversationTranscript {
    private struct Turn {
        let channel: UUID
        let number: Int
        let speaker: Speaker?
        let start: Double
        var hypothesis = EchoFilter.Hypothesis()
        var text: String
        var final: Bool
    }
    private var turns: [Turn] = []
    private var latest: [UUID: Int] = [:]

    /// Returns the accepted hypothesis for the caption segmenter. nil denotes a stale event.
    mutating func ingest(channel: UUID, number: Int, speaker: Speaker?, text: String, final: Bool,
                         time: Double, hasEcho: (ClosedRange<Double>) -> Bool) -> String? {
        if let last = latest[channel], number < last { return nil }
        latest[channel] = number
        let index = turns.lastIndex { $0.channel == channel && $0.number == number }
        if let index, turns[index].final { return nil }
        if index == nil && text.isEmpty && !final { return "" }
        var hypothesis = index.map { turns[$0].hypothesis } ?? EchoFilter.Hypothesis()
        if speaker != nil { hypothesis.update(text, at: time) }
        let accepted: String
        if speaker == .local {
            let remote = turns.suffix(24).compactMap { $0.speaker == .remote ? $0.hypothesis : nil }
            accepted = hypothesis.filtered(text, against: remote, hasEcho: hasEcho)
        } else {
            accepted = text
        }
        // No more revisions of a finalized mic turn are possible.
        if final && speaker == .local { hypothesis = EchoFilter.Hypothesis() }
        if let index {
            turns[index].text = accepted; turns[index].hypothesis = hypothesis; turns[index].final = final
        } else {
            turns.append(Turn(channel: channel, number: number, speaker: speaker, start: time,
                              hypothesis: hypothesis, text: accepted, final: final))
            // Keep unfinished turns even when the other channel produces many short finals.
            if turns.count > 1024, let old = turns.firstIndex(where: { $0.final || latest[$0.channel] != $0.number }) {
                turns.remove(at: old)
            }
        }
        return accepted
    }
    var snapshot: String { snapshot(markPartial: false) }

    func snapshot(markPartial: Bool) -> String {
        let lines = turns.enumerated().filter { !$0.element.text.isEmpty }.sorted {
            $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start
        }.map { (_, turn) in
            let state = markPartial && !turn.final ? "（识别中）" : ""
            return turn.speaker.map { "\($0.label)\(state)：\(turn.text)" } ?? turn.text
        }
        return AnswerPrompt.recentTranscript(lines: lines, partial: "")
    }
}
