import AppKit
import SwaTex

/// A formula typeset by SwaTex, which follows KaTeX. Its measures are in ems.
struct Formula {
    let tex: String
    private let style: MathStyle, list: DisplayList

    /// Nil when what the model wrote cannot be read as TeX.
    init?(_ tex: String, display: Bool) {
        let style: MathStyle = display ? .display : .text
        guard let list = try? SwaTexEngine.displayList(for: tex, style: style, cache: .shared), list.width > 0 else { return nil }
        (self.tex, self.style, self.list) = (tex, style, list)
    }

    var width: Double { list.width }
    var height: Double { list.totalHeight }
    var depth: Double { list.depth }
    var source: String { style == .display ? "$$\(tex)$$" : "$\(tex)$" }

    /// The ink is resolved here and not earlier, so a formula follows a switch between light and dark.
    func draw(at corner: NSPoint, size: Double, ink: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext, let ink = ink.usingColorSpace(.sRGB) else { return }
        let color = SwaTex.Color(r: Float(ink.redComponent), g: Float(ink.greenComponent), b: Float(ink.blueComponent))
        context.saveGState()
        context.translateBy(x: corner.x, y: corner.y)
        context.scaleBy(x: 1, y: -1)
        // Strokes that overlap, as in a root sign, must not show through each other.
        context.setAlpha(ink.alphaComponent)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        DisplayListRenderer.draw((try? SwaTexEngine.displayList(for: tex, style: style, color: color, cache: .shared)) ?? list,
                                 in: context, options: RenderOptions(fontSize: size, padding: 0))
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

/// Puts a formula on the baseline of the text around it, smaller when the pane is too narrow for it.
final class FormulaCell: NSTextAttachmentCell {
    let formula: Formula
    private let size: Double, ink: NSColor

    init(_ formula: Formula, size: Double, ink: NSColor) {
        (self.formula, self.size, self.ink) = (formula, size, ink)
        super.init()
    }
    required init(coder: NSCoder) { fatalError("not archived") }

    override func cellFrame(for container: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        let style = container.layoutManager?.textStorage?.attribute(.paragraphStyle, at: characterIndex, effectiveRange: nil) as? NSParagraphStyle
        let size = min(size, (line.width - (style?.headIndent ?? 0)) / formula.width)
        // At least as tall as the words, so that it lines up with them when it is alone in a table cell.
        return NSRect(x: 0, y: -formula.depth * size, width: formula.width * size, height: max(formula.height, formula.depth + 0.9) * size)
    }

    override func draw(withFrame frame: NSRect, in view: NSView?) {
        formula.draw(at: NSPoint(x: frame.minX, y: frame.maxY), size: frame.width / formula.width, ink: ink)
    }
}
