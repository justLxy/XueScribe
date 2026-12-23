import SwiftUI

/// An answer's prose with its Markdown shown as formatting. One text view holds all of it, so a selection
/// can run across paragraphs, and formulas and tables are laid out together with the words around them.
struct MarkdownText: NSViewRepresentable, Hashable {
    let prose: String
    let size: Double
    var lineSpacing = 0.32  // in ems
    /// The first sentence stands out, so it can be caught at a glance.
    var lead = false
    var finished = true
    var selectable = true
    var dim = false

    func makeNSView(context: Context) -> AnswerTextView { .make() }
    func updateNSView(_ view: AnswerTextView, context: Context) { view.show(self, selectable: selectable, text: styled) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: AnswerTextView, context: Context) -> CGSize? { view.size(for: proposal) }

    // MARK: Blocks

    func styled() -> NSAttributedString {
        let out = NSMutableAttributedString()
        write(Markdown.blocks(finished ? prose : Markdown.settled(prose)), to: out)
        // Every paragraph ends in a line break, but only a table needs the last one.
        if out.length > 0, !((out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.last is NSTextTableBlock) {
            out.deleteCharacters(in: out.lastCharacter)
        }
        return out
    }

    private func write(_ blocks: [Markdown.Block], to out: NSMutableAttributedString, inside: [NSTextBlock] = []) {
        for (index, block) in blocks.enumerated() {
            var gap = 0.0
            if index > 0 {
                gap = size * (Self.belongs(block, to: blocks[index - 1]) ? 0.45 : 0.9)
                // Lines carry their spacing below them, except in a table.
                if case .table = blocks[index - 1] {} else { gap -= size * lineSpacing }
            }
            var layout = Layout(gap: gap, inside: inside)
            switch block {
            case .text(let text): add(words(text, lead: lead && inside.isEmpty && index == 0), layout, to: out)
            case .heading(let level, let text):
                add(words(text, size: size * [1.3, 1.2, 1.1, 1, 1, 1][level - 1], bold: true), layout, to: out)
            case .item(let marker, let depth, let text):
                let look: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
                layout.indent = Double(depth) * size * 1.2
                layout.hanging = layout.indent + ceil(((marker.isEmpty ? "1." : marker) as NSString).size(withAttributes: look).width + size * 0.5)
                let item = NSMutableAttributedString(string: marker.isEmpty ? "" : marker + "\t", attributes: look)
                if marker.isEmpty { layout.indent = layout.hanging }
                item.append(words(text))
                add(item, layout, to: out)
            case .formula(let tex, let depth):
                layout.gap = max(gap, size * 0.35)
                layout.indent = Double(depth) * size * 1.2; layout.hanging = layout.indent
                layout.centered = depth == 0
                add(picture(tex, display: true, size: size) ?? words(Markdown.formula(tex)), layout, to: out)
            case .quote(let inner):
                let bar = NSTextBlock()
                bar.setContentWidth(100, type: .percentageValueType)
                bar.setWidth(2, type: .absoluteValueType, for: .border, edge: .minX)
                bar.setBorderColor(.tertiaryLabelColor, for: .minX)
                bar.setWidth(size * 0.7, type: .absoluteValueType, for: .padding, edge: .minX)
                bar.setWidth(gap, type: .absoluteValueType, for: .margin, edge: .minY)
                write(inner, to: out, inside: inside + [bar])
            case .table(let rows): write(rows, layout, to: out)
            case .rule: add(NSAttributedString(attachment: attachment(RuleCell())), layout, to: out)
            }
        }
    }

    /// List items and formulas sit close to the line that introduces them.
    private static func belongs(_ block: Markdown.Block, to above: Markdown.Block) -> Bool {
        switch (above, block) {
        case (.heading, _), (.text, .item), (.item, .item), (_, .formula), (.formula, .item): return true
        default: return false
        }
    }

    private struct Layout {
        var gap = 0.0, inside: [NSTextBlock] = []
        var indent = 0.0, hanging = 0.0, centered = false, tight = false
    }

    private func add(_ text: NSAttributedString, _ layout: Layout, to out: NSMutableAttributedString) {
        let block = NSMutableAttributedString(attributedString: text)
        block.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: size)]))
        var first = true
        (block.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: block.length), options: [.byParagraphs, .substringNotRequired]) { _, _, range, _ in
            let style = NSMutableParagraphStyle()
            style.textBlocks = layout.inside
            style.lineSpacing = size * lineSpacing * (layout.tight ? 0.6 : 1)
            style.firstLineHeadIndent = first ? layout.indent : layout.hanging
            style.headIndent = layout.hanging
            style.tabStops = [NSTextTab(textAlignment: .left, location: layout.hanging)]
            if first { style.paragraphSpacingBefore = max(layout.gap, 0) }
            if layout.centered { style.alignment = .center }
            block.addAttribute(.paragraphStyle, value: style, range: range)
            first = false
        }
        out.append(block)
    }

    private func write(_ rows: [[String]], _ layout: Layout, to out: NSMutableAttributedString) {
        let table = NSTextTable()
        table.numberOfColumns = rows.map(\.count).max() ?? 1
        table.collapsesBorders = true
        table.setContentWidth(100, type: .percentageValueType)
        let columns = 0..<table.numberOfColumns
        let cells = rows.enumerated().map { r, row in columns.map { words($0 < row.count ? row[$0] : "", size: size * 0.95, bold: r == 0) } }
        let widths = columns.map { c in cells.map { ceil($0[c].size().width) + 1 }.max() ?? 0 }
        for (r, row) in cells.enumerated() {
            for (c, text) in row.enumerated() {
                let cell = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                // A column of short entries takes only what it needs, which leaves more room for the wordy ones.
                if widths[c] < size * 6, widths.max()! > size * 8 { cell.setContentWidth(widths[c], type: .absoluteValueType) }
                cell.setWidth(size * 0.42, type: .absoluteValueType, for: .padding)
                if c == 0 { cell.setWidth(0, type: .absoluteValueType, for: .padding, edge: .minX) }
                if r == 0 { cell.setWidth(layout.gap, type: .absoluteValueType, for: .padding, edge: .minY) }  // a margin would narrow the table
                cell.setWidth(r == 0 ? 1 : 0.5, type: .absoluteValueType, for: .border, edge: .maxY)
                cell.setBorderColor(r == 0 ? .tertiaryLabelColor : .separatorColor, for: .maxY)
                add(text, Layout(inside: layout.inside + [cell], tight: true), to: out)
            }
        }
    }

    // MARK: Words

    private func words(_ text: String, size: Double? = nil, bold: Bool = false, lead: Bool = false) -> NSAttributedString {
        let size = size ?? self.size, runs = Markdown.runs(text), out = NSMutableAttributedString()
        var strong = 0
        if lead {
            // Punctuation inside code (`a != b`) or a formula (`n!`) does not end the sentence.
            let speech = runs.map { $0.code || $0.tex != nil ? String(repeating: "x", count: $0.text.count) : $0.text }.joined()
            strong = speech.distance(from: speech.startIndex, to: AnswerPrompt.firstSentenceEnd(speech, finished: finished) ?? speech.endIndex)
        }
        for run in runs {
            let head = run.text.prefix(strong)
            strong -= head.count
            if let tex = run.tex, let picture = picture(tex, display: run.display, size: size) {
                // The system narrows Chinese punctuation in front of anything that is not Chinese.
                if out.length > 0, out.string.last?.isWhitespace == false { out.addAttribute(.kern, value: size * 0.15, range: out.lastCharacter) }
                out.append(picture)
                continue
            }
            for (piece, heavy) in [(head, true), (run.text.dropFirst(head.count), bold || run.bold)] where !piece.isEmpty {
                let weight: NSFont.Weight = heavy ? .semibold : .regular
                let font = run.code ? NSFont.monospacedSystemFont(ofSize: size * 0.88, weight: weight) : .systemFont(ofSize: size, weight: weight)
                var look: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
                if run.italic { look[.obliqueness] = 0.16 }  // Chinese faces have no italic of their own
                if run.struck { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link.flatMap(URL.init) { look[.link] = link }
                let shown = NSMutableAttributedString(string: String(piece), attributes: look)
                if run.code {
                    // Room on both sides for the plate that `AnswerLayout` draws.
                    shown.addAttribute(.inlineCode, value: font, range: NSRange(location: 0, length: shown.length))
                    for side in [out, shown] where side.length > 0 { side.addAttribute(.kern, value: 4, range: side.lastCharacter) }
                }
                out.append(shown)
            }
        }
        return out
    }

    private var ink: NSColor { dim ? .secondaryLabelColor : .labelColor }

    private func picture(_ tex: String, display: Bool, size: Double) -> NSAttributedString? {
        // Its letters are drawn smaller than those of the system font.
        Formula(tex, display: display).map { NSAttributedString(attachment: attachment(FormulaCell($0, size: size * 1.1, ink: ink))) }
    }

    private func attachment(_ cell: NSTextAttachmentCell) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        return attachment
    }
}

private final class RuleCell: NSTextAttachmentCell {
    override func cellFrame(for container: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        NSRect(x: 0, y: 0, width: line.width, height: 5)
    }
    override func draw(withFrame frame: NSRect, in view: NSView?) {
        NSColor.separatorColor.setFill()
        NSRect(x: frame.minX, y: frame.midY, width: frame.width, height: 1).fill()
    }
}

/// Selectable code. A line too long for the pane continues under its own indentation;
/// starting again at the left edge would misread as a new block, above all in Python.
struct CodeText: NSViewRepresentable, Hashable {
    let code: String
    let language: String
    let size: Double
    var selectable = true

    func makeNSView(context: Context) -> AnswerTextView { .make() }
    func updateNSView(_ view: AnswerTextView, context: Context) { view.show(self, selectable: selectable, text: styled) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: AnswerTextView, context: Context) -> CGSize? { view.size(for: proposal) }

    func styled() -> NSAttributedString {
        let shown = code.replacingOccurrences(of: "\t", with: "    ")
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let text = NSMutableAttributedString(string: shown, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        let column = (" " as NSString).size(withAttributes: [.font: font]).width
        let whole = NSRange(location: 0, length: text.length)
        (shown as NSString).enumerateSubstrings(in: whole, options: .byParagraphs) { line, _, range, _ in
            let style = NSMutableParagraphStyle()
            style.lineSpacing = size * 0.2
            style.headIndent = column * CGFloat((line ?? "").prefix { $0 == " " }.count + 2)
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
        for (color, range) in CodeColor.marks(in: shown, language: language) { text.addAttribute(.foregroundColor, value: color, range: range) }
        return text
    }
}

/// Colours for the few things that make code quick to scan. Whatever it does not know stays plain.
enum CodeColor {
    static let comment = NSColor.secondaryLabelColor
    static let keyword = color(0x9B2393, dark: 0xFF7AB2), text = color(0xB3261E, dark: 0xFF8170)
    static let number = color(0x1C00CF, dark: 0xD9C97C), call = color(0x1F5F8B, dark: 0x6BDFFF)

    private static func color(_ light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) {
            let value = $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255, alpha: 1)
        }
    }

    private static func list(_ words: String) -> Set<String> { Set(words.split(separator: " ").map(String.init)) }
    private static let hash = list("python py python3 bash sh shell zsh ruby rb r yaml yml toml dockerfile")
    private static let slash = list("swift java kotlin kt scala dart c cpp c++ cc objc objective-c csharp cs c# go golang rust rs javascript js jsx typescript ts tsx php json jsonc")
    private static let words = list("""
        and as assert async await break case catch class const continue def default defer del do elif else enum except extends extension final finally fn for from func function global go guard \
        if impl implements import in interface internal is lambda let match mod mut namespace new nil None nonlocal not null nullptr or package pass private protected public raise return self \
        static struct super switch template this throw throws trait try type typedef typename union use using var virtual void where while with yield true false True False \
        int long short float double bool boolean char byte str string String unsigned auto then fi done esac echo local export
        """)
    private static let queryWords = list("""
        select from where group by order having limit offset join left right inner outer full cross on as and or not in is null exists between like case when then else end with recursive \
        insert into values update set delete create table view index drop alter primary key foreign references distinct union all over partition rows range preceding following current row \
        asc desc using true false int integer bigint varchar text date timestamp decimal
        """)

    private static func pattern(_ comment: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "(\(comment))|" + #"("""[\s\S]*?(?:"""|$)|'''[\s\S]*?(?:'''|$)|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`[^`\n]*`)|\b([0-9][\w.]*)|([A-Za-z_]\w*)(\s*\()?"#)
    }
    private static let hashed = pattern("#[^\n]*"), slashed = pattern(#"//[^\n]*|/\*[\s\S]*?(?:\*/|$)"#), query = pattern(#"--[^\n]*|/\*[\s\S]*?(?:\*/|$)"#)

    static func marks(in code: String, language: String) -> [(NSColor, NSRange)] {
        let name = language.lowercased(), sql = name.contains("sql")
        guard sql || hash.contains(name) || slash.contains(name) else { return [] }
        let source = code as NSString
        return (sql ? query : hash.contains(name) ? hashed : slashed).matches(in: code, range: NSRange(location: 0, length: source.length)).compactMap { match in
            let group = (1...4).first { match.range(at: $0).location != NSNotFound }!, range = match.range(at: group)
            guard group == 4 else { return ([comment, text, number][group - 1], range) }
            let word = source.substring(with: range)
            if sql ? queryWords.contains(word.lowercased()) : words.contains(word) { return (keyword, range) }
            return match.range(at: 5).location != NSNotFound ? (call, range) : nil
        }
    }
}

/// A read-only text view as tall as its text.
final class AnswerTextView: NSTextView {
    private var shown: AnyHashable?

    static func make() -> AnswerTextView {
        let view = AnswerTextView(usingTextLayoutManager: false)
        view.textContainer?.replaceLayoutManager(AnswerLayout())
        view.isEditable = false
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        return view
    }

    func show(_ content: some Hashable, selectable: Bool, text: () -> NSAttributedString) {
        guard shown != AnyHashable(content), let storage = textStorage else { return }
        shown = AnyHashable(content)
        isSelectable = selectable
        // An arriving answer grows at its end, so what is selected can stay selected.
        let selection = selectedRange()
        storage.setAttributedString(text())
        if NSMaxRange(selection) <= storage.length { setSelectedRange(selection) }
    }

    func size(for proposal: ProposedViewSize) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let height = height(fitting: width) else { return nil }
        return CGSize(width: width, height: height)
    }

    // Copied words go into a chat or an editor, where the fonts and colors of this window would be out of place.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let storage = textStorage else { return false }
        return pasteboard.setString(selectedRanges.map { storage.attributedSubstring(from: $0.rangeValue).copied }.joined(separator: "\n"), forType: .string)
    }
}

extension NSAttributedString {
    fileprivate var lastCharacter: NSRange { (string as NSString).rangeOfComposedCharacterSequence(at: length - 1) }

    /// As plain text: formulas in TeX, a tab between the cells of a table.
    var copied: String {
        var out = ""
        enumerateAttributes(in: NSRange(location: 0, length: length)) { look, range, _ in
            if let attachment = look[.attachment] as? NSTextAttachment {
                out += (attachment.attachmentCell as? FormulaCell)?.formula.source ?? "---"
                return
            }
            var words = attributedSubstring(from: range).string.replacingOccurrences(of: "\t", with: " ")
            if let cell = (look[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock,
               cell.startingColumn < cell.table.numberOfColumns - 1, words.hasSuffix("\n") { words = words.dropLast() + "\t" }
            out += words
        }
        return out
    }
}

private extension NSAttributedString.Key {
    static let inlineCode = NSAttributedString.Key("inlineCode")
}

/// Draws a rounded plate behind inline code; the background color text can have would fill the height of the line.
private final class AnswerLayout: NSLayoutManager {
    /// The line break that ends a table would leave an empty line below it.
    override func setExtraLineFragmentRect(_ rect: NSRect, usedRect: NSRect, textContainer: NSTextContainer) {}

    override func drawBackground(forGlyphRange visible: NSRange, at origin: NSPoint) {
        NSColor.labelColor.withAlphaComponent(0.075).setFill()
        textStorage?.enumerateAttribute(.inlineCode, in: characterRange(forGlyphRange: visible, actualGlyphRange: nil)) { font, range, _ in
            guard let font = font as? NSFont else { return }
            let code = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: code) { line, _, container, glyphs, _ in
                let part = NSIntersectionRange(glyphs, code), box = self.boundingRect(forGlyphRange: part, in: container)
                let baseline = line.minY + self.location(forGlyphAt: part.location).y, left = max(box.minX - 3, 0)
                let plate = NSRect(x: left, y: baseline - font.ascender - 0.5, width: box.maxX - 1 - left, height: font.ascender - font.descender + 1.5)
                NSBezierPath(roundedRect: plate.offsetBy(dx: origin.x, dy: origin.y), xRadius: 3.5, yRadius: 3.5).fill()
            }
        }
        // The selection goes on top of the plates.
        super.drawBackground(forGlyphRange: visible, at: origin)
    }
}
