import Foundation

/// Turns the Markdown models like to write into formatting. Foundation's parser does not suit answers: it
/// swallows the operators in `2**n` and `O(n*m)`, and leaves `**原因：**` raw when Chinese text follows.
/// Whatever is not clearly markup stays as written, because a missing symbol could change the meaning.
enum Markdown {
    indirect enum Block: Equatable {
        case text(String)  // paragraphs, with their line breaks
        case heading(Int, String)
        case item(marker: String, depth: Int, text: String)  // no marker: the item goes on below a formula
        case formula(String, depth: Int)  // TeX on a line of its own; the depth is that of the text around it
        case quote([Block])
        case table([[String]])  // the first row is the header
        case rule
    }

    struct Run: Equatable {
        var text: String
        var bold = false, italic = false, code = false, struck = false
        var tex: String?, display = false, link: String?  // `$$…$$` is typeset larger than `$…$`
    }

    // MARK: Lines

    /// Splits prose (code blocks are already taken out by `AnswerPrompt.parts`) into what each line is.
    static func blocks(_ prose: String) -> [Block] {
        // `$$…$$` may span several lines, so it is taken out first and leaves a numbered line behind.
        let source = prose as NSString
        var formulas: [String] = [], text = "", from = 0
        for match in display.matches(in: prose, range: NSRange(location: 0, length: source.length)) {
            guard let tex = [1, 2].map(match.range(at:)).first(where: { $0.location != NSNotFound }) else { continue }
            let line = source.lineRange(for: match.range), end = NSMaxRange(match.range)
            let before = source.substring(with: NSRange(location: line.location, length: match.range.location - line.location))
            let after = source.substring(with: NSRange(location: end, length: NSMaxRange(line) - end)).trimmingCharacters(in: .whitespacesAndNewlines)
            // In a table, right behind a list marker or in the middle of a sentence it stays where it is.
            guard after.isEmpty || before.allSatisfy(\.isWhitespace), before.first != "|", listItem(before.trimmingCharacters(in: .whitespaces) + " x")?.1 != "x" else { continue }
            text += source.substring(with: NSRange(location: from, length: match.range.location - from))
                + "\n" + before.prefix { $0.isWhitespace || $0 == ">" } + "\(placeholder)\(formulas.count)" + (after.isEmpty ? "" : "\n")
            formulas.append(source.substring(with: tex).trimmingCharacters(in: .whitespacesAndNewlines))
            from = end
        }
        return blocks((text + source.substring(from: from)).components(separatedBy: "\n"), formulas)
    }

    private static let placeholder: Character = "\u{E000}"
    private static let display = regex(#"`[^`\n]+`|\$\$([^$]+)\$\$[，。；,.;]?|\\\[([\s\S]+?)\\\][，。；,.;]?"#)

    private static func blocks(_ lines: [String], _ formulas: [String]) -> [Block] {
        var blocks: [Block] = [], plain: [String] = [], indents: [Int] = [], next = 0
        func add(_ block: Block?) {
            let text = plain.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.text(text)) }
            plain = []
            if let block { blocks.append(block) }
        }
        while next < lines.count {
            let line = lines[next], body = line.trimmingCharacters(in: .whitespaces)
            next += 1
            let hashes = body.prefix { $0 == "#" }.count
            if body.first == placeholder, let index = Int(body.dropFirst()) {
                add(.formula(formulas[index], depth: line.first!.isWhitespace && plain.isEmpty ? depth(below: blocks.last) : 0))
            } else if body.isEmpty || body == ">" {
                if !plain.isEmpty { plain.append("") }
            } else if (1...6).contains(hashes), body.dropFirst(hashes).first == " " {
                add(.heading(hashes, body.dropFirst(hashes).trimmingCharacters(in: .whitespaces)))
            } else if body.hasPrefix("|"), next < lines.count, isTableDivider(lines[next]) {
                var rows = [cells(body)]
                next += 1
                while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[next])); next += 1
                }
                add(.table(rows))
            } else if let (marker, text) = listItem(body) {
                if case .item? = blocks.last, plain.isEmpty {} else { indents = [] }
                let indent = line.prefix { $0.isWhitespace }.count
                while let last = indents.last, indent < last { indents.removeLast() }
                if indents.last != indent { indents.append(indent) }
                add(.item(marker: marker, depth: indents.count - 1, text: text))
            } else if body.count >= 3, "-*_".contains(body.first!), body.allSatisfy({ $0 == body.first! }) {
                add(.rule)
            } else if body.hasPrefix("> "), body.dropFirst(2).first?.isNumber == false {
                var inner = [String(body.dropFirst(2))]
                while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    let line = lines[next].trimmingCharacters(in: .whitespaces).dropFirst()
                    inner.append(String(line.first == " " ? line.dropFirst() : line)); next += 1
                }
                add(.quote(self.blocks(inner, formulas)))
            } else if line.first!.isWhitespace, plain.isEmpty, case .formula(_, let depth)? = blocks.last, depth > 0 {
                add(.item(marker: "", depth: depth - 1, text: body))
            } else if line.first!.isWhitespace, plain.isEmpty, case .item(let marker, let depth, let text)? = blocks.last {
                blocks[blocks.count - 1] = .item(marker: marker, depth: depth, text: text + "\n" + body)
            } else {
                plain.append(line)
            }
        }
        add(nil)
        return blocks
    }

    private static func depth(below block: Block?) -> Int {
        switch block {
        case .item(_, let depth, _)?: return depth + 1
        case .formula(_, let depth)?: return depth
        default: return 0
        }
    }

    private static func listItem(_ line: String) -> (String, String)? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        let marker = (1...2).contains(digits.count) ? line.prefix(digits.count + 1) : line.prefix(1)
        guard digits.isEmpty ? "-*•".contains(marker) : ".)".contains(marker.last!),
              line.dropFirst(marker.count).first?.isWhitespace == true else { return nil }
        let text = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        guard digits.isEmpty else { return (String(marker), text) }
        for (box, shown) in ["[ ] ": "☐", "[x] ": "☑", "[X] ": "☑"] where text.hasPrefix(box) { return (shown, String(text.dropFirst(box.count))) }
        return ("•", text)
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let body = line.trimmingCharacters(in: .whitespaces)
        return body.hasPrefix("|") && body.contains("-") && body.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        // A bar in code or in a formula, as in `$P(A|B)$`, does not end the cell. `\|` is a plain bar except in TeX.
        var row = replace(closed, in: line.trimmingCharacters(in: .whitespaces)) {
            ($0[1].isEmpty && $0[0] != "\\|" ? $0[0] : $0[0].replacingOccurrences(of: "\\|", with: "|")).replacingOccurrences(of: "|", with: "\u{1}")
        }.dropFirst()
        if row.last == "|" { row.removeLast() }
        return row.components(separatedBy: "|").map {
            $0.replacingOccurrences(of: "\u{1}", with: "|").replacingOccurrences(of: "<br>", with: "\n").trimmingCharacters(in: .whitespaces)
        }
    }

    // MARK: Words

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static let codeMarkup = #"`([^`\n]+)`"#
    /// `$5 和 $6` is money.
    private static let formulaMarkup = #"\$\$([^$]+)\$\$|\\\[([\s\S]+?)\\\]|\\\((.+?)\\\)|(?<![A-Za-z0-9\\$])\$(?=[^\s$])([^$\n，。；！？]+?)(?<=[^\s\\])\$(?![A-Za-z0-9$])"#
    private static let closed = regex(codeMarkup + "|" + formulaMarkup + #"|\\[*_#$`|~]"#)
    /// An asterisk pair between two operands (`2**n`, `(a+b)**2`) is arithmetic.
    private static let markup = regex([
        codeMarkup, formulaMarkup,
        #"(?:(?<![A-Za-z0-9)\]*])|(?<!\*)(?=\*{2,3}[^A-Za-z0-9(\[*]))\*{2,3}(?=[^\s*])([^\n]+?)(?<=[^\s*])(?:(?<![A-Za-z0-9)\]])|(?=\*{2,3}(?:[^A-Za-z0-9*]|$)))\*{2,3}(?!\*)"#,
        #"(?<![A-Za-z0-9)\]*])\*(?=[\p{L}\p{N}“"])([^*\n]+?)(?<=[^\s*])\*(?![A-Za-z0-9(\[*])"#,
        #"\\([*_#$`|~])"#,
        #"~~(?=\S)([^~\n]+?)(?<=\S)~~"#,
        #"!?\[([^\]\n]+)\]\((https?://[^\s)]+)\)"#,
    ].joined(separator: "|"))

    static func runs(_ text: String) -> [Run] { runs(text, in: Run(text: "")) }

    private static func runs(_ text: String, in style: Run) -> [Run] {
        let source = text as NSString
        var runs: [Run] = [], from = 0
        func add(_ words: String, code: Bool = false) {
            guard !words.isEmpty else { return }
            var run = style
            run.code = code; run.text = runs.last?.text ?? ""
            if run == runs.last { runs[runs.count - 1].text += words }  // the same look goes on
            else { run.text = words; runs.append(run) }
        }
        for match in markup.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            add(source.substring(with: NSRange(location: from, length: match.range.location - from)))
            from = NSMaxRange(match.range)
            let group = (1..<match.numberOfRanges).first { match.range(at: $0).location != NSNotFound }!
            let inner = source.substring(with: match.range(at: group))
            var nested = style
            switch group {
            case 1: add(inner, code: true)
            case 2...5: nested.text = formula(inner); nested.tex = inner; nested.display = group < 4; runs.append(nested)
            case 6: nested.bold = true; runs += self.runs(inner, in: nested)
            case 7: nested.italic = true; runs += self.runs(inner, in: nested)
            case 9: nested.struck = true; runs += self.runs(inner, in: nested)
            case 10: nested.link = source.substring(with: match.range(at: 11)); runs += self.runs(inner, in: nested)
            default: add(inner)
            }
        }
        add(source.substring(from: from))
        return runs
    }

    // MARK: Formulas

    private static let symbols: [String: String] = {
        let list = """
        alpha α beta β gamma γ delta δ epsilon ε varepsilon ε zeta ζ eta η theta θ kappa κ lambda λ mu μ nu ν xi ξ pi π rho ρ sigma σ \
        tau τ phi φ varphi φ chi χ psi ψ omega ω Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ Phi Φ Psi Ψ Omega Ω \
        times × cdot · div ÷ pm ± le ≤ leq ≤ ge ≥ geq ≥ ne ≠ neq ≠ approx ≈ equiv ≡ sim ~ ll ≪ gg ≫ propto ∝ to → rightarrow → \
        Rightarrow ⇒ leftarrow ← infty ∞ sum ∑ prod ∏ int ∫ partial ∂ nabla ∇ in ∈ notin ∉ cup ∪ cap ∩ subseteq ⊆ emptyset ∅ \
        forall ∀ exists ∃ land ∧ wedge ∧ lor ∨ vee ∨ neg ¬ oplus ⊕ odot ⊙ circ ∘ top ᵀ ell ℓ mid | vert | \
        lfloor ⌊ rfloor ⌋ lceil ⌈ rceil ⌉ ldots … cdots … dots …
        """.split(separator: " ").map(String.init)
        var symbols = Dictionary(uniqueKeysWithValues: stride(from: 0, to: list.count, by: 2).map { (list[$0], list[$0 + 1]) })
        for name in ["left", "right", "big", "Big", "displaystyle", "limits"] { symbols[name] = "" }
        for name in ["quad", "qquad"] { symbols[name] = " " }
        return symbols
    }()
    private static let raised = Dictionary(uniqueKeysWithValues: zip("0123456789+-=(),nikmTxdthlabcejoprsuvwyzᵀ*", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾,ⁿⁱᵏᵐᵀˣᵈᵗʰˡᵃᵇᶜᵉʲᵒᵖʳˢᵘᵛʷʸᶻᵀ*"))
    private static let lowered = Dictionary(uniqueKeysWithValues: zip("0123456789+-=(),aehijklmnoprstuvx", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎,ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"))

    private static let environment = regex(#"\\(begin|end)\{([a-z]+)\*?\}(?:\{[^{}]*\})?|(?<!\\)&"#)
    private static let brackets = ["bmatrix": ("[", "]"), "pmatrix": ("(", ")"), "vmatrix": ("|", "|"), "cases": ("\u{1}", "")]
    private static let lastRow = regex(#"\s*;(?=\s*(?:[\])|]|$))"#)
    private static let escaped = regex(#"\\([^A-Za-z])"#)
    private static let wording = regex(#"\\(?:text|textbf|textit|mathrm|mathbf|mathit|mathcal|mathbb|mathsf|operatorname|boxed)\s*\{([^{}]*)\}"#)
    private static let command = regex(#"\\([A-Za-z]+)"#)
    private static let fraction = regex(#"\\[dt]?frac\s*\{([^{}]*)\}\s*\{([^{}]*)\}"#)
    private static let root = regex(#"\\sqrt\s*\{([^{}]*)\}"#)
    private static let scripts = regex(#"([\^_])\{([^{}]*)\}"#)
    private static let function = regex(#"\\(?![dt]?frac|sqrt)([A-Za-z]+)\s*\{([^{}]*)\}"#)
    private static let glued = regex(#"(?<=[A-Za-z0-9)])\\([A-Za-z]+)"#)
    // `max_len` and `2^10` inside a formula mean what they say, not a one-letter script.
    private static let script = regex(#"([\^_])([0-9](?![0-9])|[A-Za-z\u0370-\u03FFᵀ∞*](?![A-Za-z0-9]))"#)
    private static let relation = regex(#"\s*([×÷·±≤≥≠≈≡≪≫∝→⇒←∈∉∪∩⊆∧∨])\s*"#)
    private static let padding = regex(#"(?<=[(\[{⌊⌈∇])\s+|\s+(?=[)\]};⌋⌉])"#)

    /// `O(n \log n)`, `2^{n-1}` and `\frac{a}{b}` as one would type them: O(n log n), 2ⁿ⁻¹, a/b.
    static func formula(_ tex: String) -> String {
        // Stand-ins keep literal braces, underscores and carets apart from TeX's own.
        let literal = ["{": "\u{1}", "}": "\u{2}", "_": "\u{3}", ",": " ", ";": " ", ":": " ", " ": " ", "!": "", "\\": "; ", "\n": " "]
        var text = replace(environment, in: tex) { ($0[1] == "begin" ? brackets[$0[2]]?.0 : brackets[$0[2]]?.1) ?? " " }
        text = replace(escaped, in: text) { literal[$0[1]] ?? $0[1] }
        text = replace(wording, in: text) { $0[1].replacingOccurrences(of: "_", with: "\u{3}") }
        text = replace(command, in: text) { symbols[$0[1]] ?? $0[0] }
        text = replace(script, in: text) { shift($0[2], up: $0[1] == "^") }
        // Innermost groups first, until none is left.
        var before = ""
        while before != text {
            before = text
            text = replace(fraction, in: text) { group($0[1]) + "/" + group($0[2]) }
            text = replace(root, in: text) { "√" + group($0[1]) }
            text = replace(scripts, in: text) { shift($0[2], up: $0[1] == "^") }
            text = replace(function, in: text) { "\\\($0[1])(\($0[2]))" }
        }
        text = replace(glued, in: text) { " " + $0[1] }
        text = replace(command, in: text) { $0[1] }
        text = replace(relation, in: text) { " \($0[1]) " }
        for (mark, written) in [("{", ""), ("}", ""), ("\u{1}", "{"), ("\u{2}", "}"), ("\u{3}", "_"), ("\u{4}", "^")] {
            text = text.replacingOccurrences(of: mark, with: written)
        }
        text = replace(lastRow, in: text) { _ in "" }
        return replace(padding, in: text) { _ in "" }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func shift(_ text: String, up: Bool) -> String {
        let letters = text.filter { $0 != " " }, shifted = letters.compactMap { (up ? raised : lowered)[$0] }
        return !letters.isEmpty && shifted.count == letters.count ? String(shifted) : (up ? "\u{4}" : "\u{3}") + group(text)
    }

    /// Parentheses only where leaving them out would change the reading.
    private static func group(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.allSatisfy { $0.isLetter || $0.isNumber || "√.∞\u{3}".contains($0) } ? text : "(\(text))"
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, _ change: ([String]) -> String) -> String {
        let source = text as NSString
        var out = "", from = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: from, length: match.range.location - from))
            out += change((0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0)) })
            from = NSMaxRange(match.range)
        }
        return out + source.substring(from: from)
    }

    // MARK: Arriving text

    private static let halfMarker = regex(#"^\s*(?:>\s*)*(?:[-*•>|]|#{1,6}|[0-9]{1,2}[.)]?|[-*_]{2,}|`{1,3}|[-*•]\s+\[[ xX]?\]?)$"#)
    /// Without any TeX in it, a dollar sign followed by a lot of text is not a formula.
    private static let unfinished = regex(#"(?<![A-Za-z0-9\\$])\$(?:[^$，。；！？]{0,40}|[^$，。；！？]*[\\^_{][^$，。；！？]*)$|\\\(.*$|\[[^\]\n]+\]\([^)\s]*$"#)
    private static let behindWords = regex("[^\\s>|\u{E001}][ \\t]*(\u{E001}+[，。；,.;]?[ \\t]*)$")
    private static let amount = regex(#"^[0-9][^\\^_{=]*[^\\^_{=0-9.,%\s]"#)

    /// What to show while an answer is still arriving. Markup that is only half there is completed (bold, code) or
    /// held back (formulas, links, table headers, list markers), so no symbol shows up just to turn into something else.
    static func settled(_ prose: String) -> String {
        // Whatever is complete is blanked out at the same length, which leaves the open markup to look for.
        var text = prose as NSString
        var open = replace(closed, in: prose) { String(repeating: $0[2].isEmpty && $0[3].isEmpty ? "x" : "\u{E001}", count: $0[0].utf16.count) } as NSString
        func keep(_ length: Int) { text = text.substring(to: length) as NSString; open = open.substring(to: length) as NSString }
        func match(_ regex: NSRegularExpression, in words: NSString) -> NSTextCheckingResult? {
            regex.firstMatch(in: words as String, range: NSRange(location: 0, length: words.length))
        }
        // Behind some words, a `$$…$$` gets a line of its own unless the sentence goes on.
        if let last = match(behindWords, in: open) { keep(last.range(at: 1).location) }
        let formula = open.range(of: #"\$\$|\\\["#, options: .regularExpression)
        if formula.location != NSNotFound { keep(formula.location) }
        let rows = (open as String).components(separatedBy: "\n").reversed().drop { $0.isEmpty }.prefix { $0.trimmingCharacters(in: .whitespaces).hasPrefix("|") }
        if rows.count == 1 || rows.count == 2 && !isTableDivider(rows.first!) && rows.first!.allSatisfy({ "|-: ".contains($0) }) {
            keep(open.range(of: rows.last!, options: .backwards).location)
        }
        let above = open.range(of: "\n", options: .backwards), start = above.location == NSNotFound ? 0 : NSMaxRange(above)
        // Taking one thing away can uncover the next, as in `- **$x`.
        while open.length > start {
            let line = open.substring(from: start) as NSString
            if line.range(of: #"[\s*`$~\\]$"#, options: .regularExpression).location != NSNotFound { keep(open.length - 1) }
            else if match(halfMarker, in: line) != nil { keep(start) }
            else if let tail = match(unfinished, in: line)?.range.location, match(amount, in: line.substring(from: tail + 1) as NSString) == nil { keep(start + tail) }
            else {
                if line.contains("`") { text = text.appending("`") as NSString }
                for mark in ["**", "*", "~~"] {
                    let words = text.substring(from: start)
                    if plain(words + mark).utf16.count < plain(words).utf16.count { text = text.appending(mark) as NSString }
                }
                break
            }
        }
        return text as String
    }

    // MARK: Plain text

    static func plain(_ text: String) -> String { runs(text).map(\.text).joined() }

    /// The opening of an answer for places too small for formatting: no symbols, no code, no leading title.
    static func preview(_ answer: String) -> String {
        guard let prose = AnswerPrompt.parts(of: answer).first(where: { !$0.isCode })?.text else { return answer }
        func lines(_ blocks: [Block]) -> [(title: Bool, text: String)] {
            blocks.flatMap { block in
                switch block {
                case .text(let text): return text.split(separator: "\n").map { line in (runs(String(line)).allSatisfy(\.bold), plain(String(line))) }
                case .heading(_, let text): return [(true, plain(text))]
                case .item(let marker, _, let text): return [(false, (marker.isEmpty ? "" : marker + " ") + plain(text))]
                case .formula(let tex, _): return [(false, formula(tex))]
                case .quote(let inner): return lines(inner)
                case .table(let rows): return rows.map { (false, $0.map(plain).joined(separator: " | ")) }
                case .rule: return []
                }
            }
        }
        var shown = lines(blocks(prose))
        if let first = shown.firstIndex(where: { !$0.title }) { shown.removeFirst(first) }
        return shown.map(\.text).joined(separator: "\n")
    }
}
