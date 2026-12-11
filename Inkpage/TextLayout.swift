import UIKit
import CoreText

/// One laid-out line in document coordinates.
struct LineLayout {
    let line: CTLine
    let range: NSRange
    let origin: CGPoint      // x of the line start, y of the baseline
    let top: CGFloat
    let height: CGFloat
    let width: CGFloat
    let paragraphStart: Int  // document index that the CTLine's string index 0 maps to

    var bottom: CGFloat { top + height }

    func x(for documentIndex: Int) -> CGFloat {
        let local = min(max(documentIndex, range.location), NSMaxRange(range)) - paragraphStart
        return origin.x + CTLineGetOffsetForStringIndex(line, local, nil)
    }
}

/// Size Core Text reserves for an inline image.
private final class ImageRunInfo {
    let width: CGFloat
    let height: CGFloat
    init(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }
}

/// Lays the document out with Core Text and answers geometry questions
/// (where is the caret, which character is under this point, …).
///
/// Each paragraph is typeset once and kept. An edit re-typesets only the
/// paragraphs it touched; everything after them is shifted with plain
/// arithmetic, so the cost of a keystroke does not grow with document length.
final class TextLayout {
    /// A line positioned relative to its paragraph's top and first character.
    struct Line {
        let line: CTLine
        let localRange: NSRange
        let x: CGFloat
        let baseline: CGFloat
        let top: CGFloat
        let height: CGFloat
        let width: CGFloat
    }

    /// The typeset form of one paragraph, independent of where it sits in the document.
    final class Typeset {
        let lines: [Line]
        let length: Int          // characters including the terminator
        let height: CGFloat
        let props: ParagraphProps
        let font: UIFont

        init(lines: [Line], length: Int, height: CGFloat, props: ParagraphProps, font: UIFont) {
            self.lines = lines
            self.length = length
            self.height = height
            self.props = props
            self.font = font
        }
    }

    struct Paragraph {
        var start: Int
        var top: CGFloat
        let content: Typeset
        var marker: String?
        /// For a table cell: the height of its row (cells in a row share top and height).
        var rowHeight: CGFloat? = nil

        var range: NSRange { NSRange(location: start, length: content.length) }
        var end: Int { start + content.length }
        var bottom: CGFloat { top + (rowHeight ?? content.height) }
    }

    private(set) var paragraphs: [Paragraph] = []
    private(set) var contentHeight: CGFloat = 0
    /// How many paragraphs the last rebuild or update had to typeset (for diagnostics).
    private(set) var lastTypesetCount = 0
    /// Supplies the picture for an image id when drawing.
    var imageProvider: ((String) -> UIImage?)?

    let insets = UIEdgeInsets(top: 20, left: 20, bottom: 60, right: 20)
    static let maxLevel = 8
    private let lineSpacing: CGFloat = 1.15
    private let levelIndent: CGFloat = 28
    private let quoteIndent: CGFloat = 16
    private let cellPadding: CGFloat = 7
    private var width: CGFloat = 0

    private var contentWidth: CGFloat { max(width - insets.left - insets.right, 50) }

    // MARK: Building

    /// Typesets the whole document. Needed when it is opened or its width changes.
    func rebuild(store: DocumentStore, width: CGFloat) {
        self.width = width
        var result: [Paragraph] = []
        store.enumerateParagraphs(in: NSRange(location: 0, length: store.length)) { range in
            let content = self.typeset(store.storage.attributedSubstring(from: range))
            result.append(Paragraph(start: range.location, top: 0, content: content, marker: nil))
        }
        paragraphs = result
        lastTypesetCount = result.count
        reflow()
    }

    /// Re-typesets only the paragraphs an edit touched. `old` is the span of
    /// whole paragraphs before the edit, `new` the span they became.
    /// Returns false if the layout was out of step and needs a full rebuild.
    func update(store: DocumentStore, replacing old: NSRange, with new: NSRange) -> Bool {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("layout.update", since: profStart) }
#endif
        guard width > 0,
              let first = paragraphs.firstIndexByBinarySearch(where: { $0.start >= old.location }),
              paragraphs[first].start == old.location else { return false }
        var last = first
        var covered = 0
        while last < paragraphs.count && covered < old.length {
            covered += paragraphs[last].content.length
            last += 1
        }
        guard covered == old.length else { return false }

        var replacement: [Paragraph] = []
        store.enumerateParagraphs(in: new) { range in
#if DEBUG
            let s0 = CFAbsoluteTimeGetCurrent()
#endif
            let piece = store.storage.attributedSubstring(from: range)
#if DEBUG
            Prof.add("update.substring", since: s0)
            let s1 = CFAbsoluteTimeGetCurrent()
#endif
            let content = self.typeset(piece)
#if DEBUG
            Prof.add("update.typeset", since: s1)
#endif
            replacement.append(Paragraph(start: range.location, top: 0, content: content, marker: nil))
        }
#if DEBUG
        let s2 = CFAbsoluteTimeGetCurrent()
#endif
        paragraphs.replaceSubrange(first..<last, with: replacement)
#if DEBUG
        Prof.add("update.replaceArray", since: s2)
#endif
        lastTypesetCount = replacement.count
        reflow()
        return true
    }

    /// Assigns positions and list markers in one pass. Pure arithmetic per paragraph.
    private func reflow() {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("layout.reflow", since: profStart) }
#endif
        var counters = [Int](repeating: 0, count: Self.maxLevel + 1)
        var listActive = false
        var y = insets.top
        var position = 0
        var index = 0
        while index < paragraphs.count {
            let props = paragraphs[index].content.props

            if let cell = props.table {
                // One table row: consecutive cells of the same table and row sit side by side.
                var end = index
                var rowHeight: CGFloat = 0
                while end < paragraphs.count, let other = paragraphs[end].content.props.table,
                      other.id == cell.id, other.row == cell.row {
                    rowHeight = max(rowHeight, paragraphs[end].content.height)
                    end += 1
                }
                for i in index..<end {
                    paragraphs[i].start = position
                    paragraphs[i].top = y
                    paragraphs[i].rowHeight = rowHeight
                    paragraphs[i].marker = nil
                    position += paragraphs[i].content.length
                }
                y += rowHeight
                let tableContinues = end < paragraphs.count && paragraphs[end].content.props.table?.id == cell.id
                if !tableContinues { y += 10 }
                if listActive {
                    for i in counters.indices { counters[i] = 0 }
                    listActive = false
                }
                index = end
                continue
            }

            defer { index += 1 }
            paragraphs[index].rowHeight = nil
            paragraphs[index].start = position
            paragraphs[index].top = y

            switch props.list {
            case .none:
                if listActive {
                    for i in counters.indices { counters[i] = 0 }
                    listActive = false
                }
                paragraphs[index].marker = nil
            case .bullet:
                listActive = true
                for i in props.level..<counters.count { counters[i] = 0 }
                paragraphs[index].marker = ["•", "◦", "▪"][props.level % 3]
            case .numbered:
                listActive = true
                counters[props.level] += 1
                for i in (props.level + 1)..<counters.count { counters[i] = 0 }
                paragraphs[index].marker = Self.numberMarker(counters[props.level], level: props.level)
            }

            position += paragraphs[index].content.length
            y += paragraphs[index].content.height
        }
        contentHeight = y + insets.bottom
    }

    /// Numbers at the top level, letters one level in, roman numerals below that, then repeating.
    private static func numberMarker(_ n: Int, level: Int) -> String {
        switch level % 3 {
        case 0:
            return "\(n)."
        case 1:
            var value = n, text = ""
            while value > 0 {
                value -= 1
                text = String(UnicodeScalar(UInt8(97 + value % 26))) + text
                value /= 26
            }
            return text + "."
        default:
            let table: [(Int, String)] = [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"),
                                           (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
            var value = n, text = ""
            for (amount, symbol) in table {
                while value >= amount {
                    text += symbol
                    value -= amount
                }
            }
            return text + "."
        }
    }

    /// The horizontal slot of a table cell's column.
    private func columnFrame(_ cell: TableCell) -> (x: CGFloat, width: CGFloat) {
        let width = contentWidth / CGFloat(cell.columns)
        return (insets.left + CGFloat(cell.column) * width, width)
    }

    private func textIndent(_ props: ParagraphProps) -> CGFloat {
        CGFloat(props.level) * levelIndent + (props.list == .none ? 0 : levelIndent) + (props.quote ? quoteIndent : 0)
    }

    /// Typesets one paragraph (the attributed text including its terminator).
    private func typeset(_ paragraph: NSAttributedString) -> Typeset {
        let terminatorAttrs = paragraph.attributes(at: paragraph.length - 1, effectiveRange: nil)
        let props = ParagraphProps(terminatorAttrs)
        let left: CGFloat
        let available: CGFloat
        if let cell = props.table {
            // A cell's position depends only on its own column, so it can be typeset on its own.
            let column = columnFrame(cell)
            left = column.x + cellPadding
            available = max(column.width - 2 * cellPadding, 20)
        } else {
            let indent = textIndent(props)
            left = insets.left + indent
            available = max(contentWidth - indent, 40)
        }
        let baseFont = ResolvedCharStyle(terminatorAttrs).font
        let contentLength = paragraph.length - 1
        var lines: [Line] = []
        var y = props.table == nil ? props.style.spaceBefore : cellPadding

        if contentLength == 0 {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "", attributes: [.font: baseFont]))
            let height = (baseFont.ascender - baseFont.descender + baseFont.leading) * lineSpacing
            let baseline = y + (height - (baseFont.ascender - baseFont.descender)) / 2 + baseFont.ascender
            lines.append(Line(line: line, localRange: NSRange(location: 0, length: 0),
                              x: left + available * props.align.flushFactor,
                              baseline: baseline, top: y, height: height, width: 0))
            y += height
        } else {
            let content = paragraph.attributedSubstring(from: NSRange(location: 0, length: contentLength))
            let text = content.string as NSString
            let hasImages = text.range(of: "\u{FFFC}").location != NSNotFound
#if DEBUG
            let d0 = CFAbsoluteTimeGetCurrent()
#endif
            let drawing = drawingString(for: content, available: available)
#if DEBUG
            Prof.add("typeset.drawingString", since: d0)
            let d1 = CFAbsoluteTimeGetCurrent()
            defer { Prof.add("typeset.coreText", since: d1) }
#endif
            let typesetter = CTTypesetterCreateWithAttributedString(drawing)
            var start = 0
            while start < contentLength {
                let count = max(CTTypesetterSuggestLineBreak(typesetter, start, Double(available)), 1)
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
                let fullWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
                let lineWidth = fullWidth - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
                let natural = ascent + descent + leading
                // Text lines get proportional spacing; a line holding a picture gets a fixed margin.
                let lineHasImage = hasImages
                    && text.range(of: "\u{FFFC}", options: [], range: NSRange(location: start, length: count)).location != NSNotFound
                let height = lineHasImage ? natural + 10 : natural * lineSpacing
                let baseline = y + (height - (ascent + descent)) / 2 + ascent
                let pen = CGFloat(CTLineGetPenOffsetForFlush(line, props.align.flushFactor, Double(available)))
                lines.append(Line(line: line, localRange: NSRange(location: start, length: count),
                                  x: left + pen, baseline: baseline, top: y, height: height, width: lineWidth))
                y += height
                start += count
            }
        }
        y += props.table == nil ? props.style.spaceAfter : cellPadding
        return Typeset(lines: lines, length: paragraph.length, height: y, props: props, font: baseFont)
    }

    /// Converts stored style keys into the attributes Core Text draws with.
    private func drawingString(for content: NSAttributedString, available: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(string: content.string)
        content.enumerateAttributes(in: NSRange(location: 0, length: content.length), options: []) { attrs, runRange, _ in
            let style = ResolvedCharStyle(attrs)
            var drawing: Attrs = [
                .font: style.font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): style.color.cgColor,
            ]
            if style.underline {
                drawing[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] = CTUnderlineStyle.single.rawValue
            }
            if let highlight = style.highlight { drawing[.drawHighlight] = highlight }
            if style.strike { drawing[.drawStrike] = style.color }

            if let imageID = attrs[.cImage] as? String {
                // An image is one placeholder character whose size comes from a run delegate.
                let naturalWidth = CGFloat((attrs[.cImageWidth] as? Double) ?? 100)
                let naturalHeight = CGFloat((attrs[.cImageHeight] as? Double) ?? 100)
                // Fit the page width, and keep tall pictures from filling the whole screen.
                let scale = min(1, available / max(naturalWidth, 1), 360 / max(naturalHeight, 1))
                let info = ImageRunInfo(width: naturalWidth * scale, height: naturalHeight * scale)
                var callbacks = CTRunDelegateCallbacks(
                    version: kCTRunDelegateVersion1,
                    dealloc: { Unmanaged<ImageRunInfo>.fromOpaque($0).release() },
                    getAscent: { Unmanaged<ImageRunInfo>.fromOpaque($0).takeUnretainedValue().height },
                    getDescent: { _ in 0 },
                    getWidth: { Unmanaged<ImageRunInfo>.fromOpaque($0).takeUnretainedValue().width })
                if let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(info).toOpaque()) {
                    drawing[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = delegate
                }
                drawing[.drawImage] = imageID
                drawing[.drawImageSize] = NSValue(cgSize: CGSize(width: info.width, height: info.height))
            }
            result.setAttributes(drawing, range: runRange)
        }

        // Tags (@word) are found in the text itself and tinted, except inside links.
        for tagRange in TagScanner.ranges(in: content.string)
        where content.attribute(.cLink, at: tagRange.location, effectiveRange: nil) == nil {
            result.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                                value: Palette.tagColor.cgColor, range: tagRange)
            result.addAttribute(.drawTag, value: true, range: tagRange)
        }
        return result
    }

    // MARK: Drawing

    /// Draws the lines that intersect `rect` (document coordinates).
    func draw(in context: CGContext, rect: CGRect) {
        guard var index = paragraphs.firstIndexByBinarySearch(where: { $0.bottom >= rect.minY }) else { return }
        while index < paragraphs.count, paragraphs[index].top <= rect.maxY {
            let paragraph = paragraphs[index]
            let content = paragraph.content
            index += 1

            if let cell = content.props.table, let rowHeight = paragraph.rowHeight {
                let column = columnFrame(cell)
                context.setStrokeColor(UIColor(white: 0.62, alpha: 1).cgColor)
                context.setLineWidth(1)
                context.stroke(CGRect(x: column.x, y: paragraph.top, width: column.width, height: rowHeight))
            }

            if content.props.quote {
                let x = insets.left + CGFloat(content.props.level) * levelIndent + 2
                context.setFillColor(UIColor(white: 0.78, alpha: 1).cgColor)
                context.fill(CGRect(x: x, y: paragraph.top, width: 3, height: content.height))
            }

            if let marker = paragraph.marker, let first = content.lines.first {
                let baseline = paragraph.top + first.baseline
                let x = insets.left + CGFloat(content.props.level) * levelIndent + (content.props.quote ? quoteIndent : 0) + 4
                if content.props.list == .bullet {
                    // Bullets are drawn as shapes, not glyphs, so every level has the same
                    // size whatever the font: disc, ring, square, then the cycle repeats.
                    let side = max(4, (content.font.pointSize * 0.34).rounded())
                    let box = CGRect(x: x + 2, y: (baseline - content.font.xHeight / 2 - side / 2).rounded(),
                                     width: side, height: side)
                    context.setFillColor(UIColor.black.cgColor)
                    context.setStrokeColor(UIColor.black.cgColor)
                    switch content.props.level % 3 {
                    case 0:
                        context.fillEllipse(in: box)
                    case 1:
                        context.setLineWidth(1)
                        context.strokeEllipse(in: box.insetBy(dx: 0.5, dy: 0.5))
                    default:
                        context.fill(box.insetBy(dx: 0.5, dy: 0.5))
                    }
                } else {
                    let attrs: Attrs = [.font: content.font, .foregroundColor: UIColor.black]
                    (marker as NSString).draw(at: CGPoint(x: x, y: baseline - content.font.ascender), withAttributes: attrs)
                }
            }

            for line in content.lines {
                let top = paragraph.top + line.top
                guard top + line.height >= rect.minY && top <= rect.maxY else { continue }
                let origin = CGPoint(x: line.x, y: paragraph.top + line.baseline)
                let runs = CTLineGetGlyphRuns(line.line) as? [CTRun] ?? []

                for run in runs {
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    let highlight = attrs[NSAttributedString.Key.drawHighlight] as? UIColor
                    let isTag = attrs[NSAttributedString.Key.drawTag] != nil
                    guard highlight != nil || isTag else { continue }
                    let runRange = CTRunGetStringRange(run)
                    let x1 = origin.x + CTLineGetOffsetForStringIndex(line.line, runRange.location, nil)
                    let x2 = origin.x + CTLineGetOffsetForStringIndex(line.line, runRange.location + runRange.length, nil)
                    if let highlight {
                        context.setFillColor(highlight.cgColor)
                        context.fill(CGRect(x: min(x1, x2), y: top, width: abs(x2 - x1), height: line.height))
                    }
                    if isTag {
                        let pill = CGRect(x: min(x1, x2) - 3, y: top + 2, width: abs(x2 - x1) + 6, height: line.height - 4)
                        context.setFillColor(Palette.tagBackground.cgColor)
                        context.addPath(UIBezierPath(roundedRect: pill, cornerRadius: 6).cgPath)
                        context.fillPath()
                    }
                }

                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                context.textPosition = origin
                CTLineDraw(line.line, context)

                for run in runs {
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    let runRange = CTRunGetStringRange(run)
                    let x1 = origin.x + CTLineGetOffsetForStringIndex(line.line, runRange.location, nil)

                    if let imageID = attrs[NSAttributedString.Key.drawImage] as? String,
                       let size = (attrs[NSAttributedString.Key.drawImageSize] as? NSValue)?.cgSizeValue {
                        let frame = CGRect(x: x1, y: origin.y - size.height, width: size.width, height: size.height)
                        if let image = imageProvider?(imageID) {
                            image.draw(in: frame)
                        } else {
                            context.setFillColor(UIColor(white: 0.9, alpha: 1).cgColor)
                            context.fill(frame)
                        }
                    }

                    if let color = attrs[NSAttributedString.Key.drawStrike] as? UIColor,
                       let font = attrs[NSAttributedString.Key.font] as? UIFont {
                        let x2 = origin.x + CTLineGetOffsetForStringIndex(line.line, runRange.location + runRange.length, nil)
                        let y = origin.y - font.xHeight / 2
                        context.setStrokeColor(color.cgColor)
                        context.setLineWidth(max(1, font.pointSize / 16))
                        context.move(to: CGPoint(x: x1, y: y))
                        context.addLine(to: CGPoint(x: x2, y: y))
                        context.strokePath()
                    }
                }
            }
        }
    }

    // MARK: Geometry

    private func absolute(_ paragraph: Paragraph, _ index: Int) -> LineLayout {
        let line = paragraph.content.lines[index]
        return LineLayout(line: line.line,
                          range: NSRange(location: paragraph.start + line.localRange.location, length: line.localRange.length),
                          origin: CGPoint(x: line.x, y: paragraph.top + line.baseline),
                          top: paragraph.top + line.top, height: line.height, width: line.width,
                          paragraphStart: paragraph.start)
    }

    /// The line a caret at `index` sits on.
    func line(containing index: Int) -> LineLayout? {
        guard let p = paragraphs.firstIndexByBinarySearch(where: { index < $0.end }) ?? paragraphs.indices.last else {
            return nil
        }
        let paragraph = paragraphs[p]
        let local = index - paragraph.start
        let lines = paragraph.content.lines
        let lineIndex = lines.firstIndex { local < NSMaxRange($0.localRange) } ?? lines.count - 1
        return absolute(paragraph, lineIndex)
    }

    func caretRect(at index: Int) -> CGRect {
        guard let line = line(containing: index) else {
            return CGRect(x: insets.left, y: insets.top, width: 2, height: 20)
        }
        return CGRect(x: line.x(for: index) - 1, y: line.top, width: 2, height: line.height)
    }

    func closestIndex(to point: CGPoint) -> Int {
        guard var p = paragraphs.firstIndexByBinarySearch(where: { point.y < $0.bottom }) ?? paragraphs.indices.last else { return 0 }
        // In a table row, pick the cell whose column is under the point.
        if let first = paragraphs[p].content.props.table {
            var candidate = p
            while candidate < paragraphs.count, let cell = paragraphs[candidate].content.props.table,
                  cell.id == first.id, cell.row == first.row {
                p = candidate
                let column = columnFrame(cell)
                if point.x < column.x + column.width { break }
                candidate += 1
            }
        }
        let paragraph = paragraphs[p]
        let lines = paragraph.content.lines
        let localY = point.y - paragraph.top
        let lineIndex = lines.firstIndex { localY < $0.top + $0.height } ?? lines.count - 1
        let line = absolute(paragraph, lineIndex)
        guard line.range.length > 0 else { return line.range.location }

        let local = CTLineGetStringIndexForPosition(line.line, CGPoint(x: point.x - line.origin.x, y: 0))
        var index = local == kCFNotFound ? line.range.location : line.paragraphStart + local
        index = min(max(index, line.range.location), NSMaxRange(line.range))
        // At a soft wrap the position after the last character belongs to the next line.
        if index == NSMaxRange(line.range) && lineIndex < lines.count - 1 {
            index -= 1
        }
        return index
    }

    func selectionRects(for range: NSRange) -> [CGRect] {
        guard range.length > 0,
              var p = paragraphs.firstIndexByBinarySearch(where: { $0.end > range.location }) else { return [] }
        var rects: [CGRect] = []
        let end = NSMaxRange(range)
        while p < paragraphs.count, paragraphs[p].start < end {
            let paragraph = paragraphs[p]
            p += 1
            let count = paragraph.content.lines.count
            for i in 0..<count {
                let line = absolute(paragraph, i)
                let isLast = i == count - 1
                let lineEnd = NSMaxRange(line.range) + (isLast ? 1 : 0)   // last line owns the terminator
                guard lineEnd > range.location && line.range.location < end else { continue }
                let x1 = line.x(for: max(range.location, line.range.location))
                var x2: CGFloat
                if end >= lineEnd {
                    x2 = line.origin.x + line.width + (isLast ? 6 : 0)
                } else {
                    x2 = line.x(for: end)
                }
                x2 = max(x2, x1 + 2)
                rects.append(CGRect(x: x1, y: line.top, width: x2 - x1, height: line.height))
            }
        }
        return rects
    }
}

private extension Array {
    /// First index whose element satisfies `predicate`, assuming the array is
    /// partitioned (all false, then all true).
    func firstIndexByBinarySearch(where predicate: (Element) -> Bool) -> Int? {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if predicate(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low < count ? low : nil
    }
}
