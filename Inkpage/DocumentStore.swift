import Foundation

/// The document model: one flat attributed string that always ends with a
/// paragraph terminator ("\n"). Every paragraph, including the last, therefore
/// has a terminator character that carries its paragraph properties.
///
/// Every change goes through `transact`, which records the paragraphs it
/// touched before and after. That record is the undo step, so undo is exact.
///
/// Undo steps (see UNDO_RULES.md):
/// - typing in one place is grouped by time: keystrokes join the current step
///   until `typingStepWindow` has passed since that step's first keystroke
/// - every delete, every Return and every other action is a step by itself
/// - a new edit discards redo; moving the caret does not
final class DocumentStore {
    /// How long a typing step stays open, counted from its first keystroke.
    static let typingStepWindow: TimeInterval = 2.0

    /// The clock used to time typing steps (replaceable for checks).
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private(set) var storage: NSMutableAttributedString

    /// Called after every change to the content (edits, undo, redo) with the
    /// span of whole paragraphs before the change and the span they became.
    var onEdit: ((_ old: NSRange, _ new: NSRange) -> Void)?

    private struct EditRecord {
        var location: Int
        var old: NSAttributedString
        var new: NSAttributedString
        var selectionBefore: NSRange
        var selectionAfter: NSRange
        var isTyping: Bool
        /// When the step was created; merged keystrokes do not move it.
        var startedAt: TimeInterval
    }

    private var undoStack: [EditRecord] = []
    private var redoStack: [EditRecord] = []

    init() {
        storage = NSMutableAttributedString(string: "\n")
    }

    /// Wraps already-formatted content (every paragraph's properties must cover the whole paragraph).
    init(attributed: NSAttributedString) {
        storage = NSMutableAttributedString(attributedString: attributed)
        if !storage.string.hasSuffix("\n") {
            storage.append(NSAttributedString(string: "\n"))
        }
    }

    init(data: Data) throws {
        let classes: [AnyClass] = [NSAttributedString.self, NSDictionary.self, NSString.self, NSNumber.self]
        guard let loaded = try NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data) as? NSAttributedString else {
            throw CocoaError(.fileReadCorruptFile)
        }
        storage = NSMutableAttributedString(attributedString: loaded)
        if !storage.string.hasSuffix("\n") {
            storage.append(NSAttributedString(string: "\n"))
        }
    }

    func serialized() throws -> Data {
        try Self.serialize(snapshot())
    }

    /// An immutable copy of the content, safe to hand to another thread.
    func snapshot() -> NSAttributedString {
        NSAttributedString(attributedString: storage)
    }

    static func serialize(_ snapshot: NSAttributedString) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: snapshot, requiringSecureCoding: true)
    }

    // MARK: Reading

    var string: NSString { storage.mutableString }
    var length: Int { storage.length }

    /// The last position a caret can sit at (just before the final terminator).
    var maxPosition: Int { storage.length - 1 }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func attributes(at index: Int) -> Attrs {
        storage.attributes(at: min(max(index, 0), maxPosition), effectiveRange: nil)
    }

    /// Clamps a range so it never includes the final terminator.
    func clamp(_ range: NSRange) -> NSRange {
        let start = min(max(range.location, 0), maxPosition)
        let end = min(max(NSMaxRange(range), start), maxPosition)
        return NSRange(location: start, length: end - start)
    }

    /// The paragraph containing `index`, including its terminator.
    func paragraphRange(containing index: Int) -> NSRange {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("paragraphRange", since: profStart) }
#endif
        let text = string
        let i = min(max(index, 0), maxPosition)
        var start = 0
        if i > 0 {
            let before = text.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: i))
            if before.location != NSNotFound { start = before.location + 1 }
        }
        let after = text.range(of: "\n", options: [], range: NSRange(location: i, length: text.length - i))
        return NSRange(location: start, length: after.location - start + 1)
    }

    /// All whole paragraphs that `range` touches.
    func paragraphSpan(for range: NSRange) -> NSRange {
        let first = paragraphRange(containing: range.location)
        let last = paragraphRange(containing: NSMaxRange(range))
        return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
    }

    func enumerateParagraphs(in span: NSRange, _ body: (NSRange) -> Void) {
        var index = span.location
        let end = min(NSMaxRange(span), length)
        while index < end {
            let paragraph = paragraphRange(containing: index)
            body(paragraph)
            index = NSMaxRange(paragraph)
        }
    }

    // MARK: Mutations

    /// Replaces `range` with plain text. Returns the selection to use afterwards.
    @discardableResult
    func replace(_ range: NSRange, with text: String, typingAttributes: Attrs?, selectionBefore: NSRange,
                 extraAttributes: Attrs = [:]) -> NSRange {
        let target = clamp(range)
        var clean = Self.sanitize(text)
        // A table cell is a single paragraph: line breaks typed or pasted into one become spaces.
        if tableCell(at: target.location) != nil {
            clean = clean.replacingOccurrences(of: "\n", with: " ")
        }
        // Deleting a paragraph break must not tear a table apart.
        if target.length > 0, string.substring(with: target).contains("\n"), !canRemoveParagraphBreaks(in: target) {
            return selectionBefore
        }
        if target.length == 0 && clean.isEmpty { return selectionBefore }
        let isTyping = target.length == 0 && !clean.contains("\n")

        return transact(target, selectionBefore: selectionBefore, isTyping: isTyping) {
            let text = self.string
            let location = target.location
            let removedNewline = target.length > 0 && text.substring(with: target).contains("\n")
            var startParagraphProps = self.paragraphProps(at: location)
            if removedNewline && startParagraphProps[.pTable] != nil {
                // The deletion swallowed a whole table from its first cell: what is left
                // takes after the paragraph at the end of the deletion, never a cell.
                startParagraphProps = self.paragraphProps(at: NSMaxRange(target))
                for key in tableKeys { startParagraphProps[key] = nil }
            }

            // Character formatting comes from the text just before the caret
            // (or the pending typing attributes); paragraph properties come
            // from the paragraph the caret is in.
            let source: Int
            if target.length > 0 || location == 0 || text.character(at: location - 1) == 10 {
                source = location
            } else {
                source = location - 1
            }
            let charSource = typingAttributes ?? self.storage.attributes(at: source, effectiveRange: nil)
            var attrs: Attrs = [:]
            for key in charKeys { attrs[key] = charSource[key] }
            for (key, value) in startParagraphProps { attrs[key] = value }
            // Typing in the middle of a link keeps the link; typing at its edge does not extend it.
            if target.length == 0, location > 0,
               let before = self.storage.attribute(.cLink, at: location - 1, effectiveRange: nil) as? String,
               let after = self.storage.attribute(.cLink, at: location, effectiveRange: nil) as? String,
               before == after {
                attrs[.cLink] = before
            }
            for (key, value) in extraAttributes { attrs[key] = value }

            self.storage.replaceCharacters(in: target, with: NSAttributedString(string: clean, attributes: attrs))

            if removedNewline {
                // Merging paragraphs: the merged paragraph keeps the first one's properties.
                let merged = self.paragraphRange(containing: location)
                self.setParagraphProps(startParagraphProps, onTerminatorOf: merged)
            }

            let cleanLength = (clean as NSString).length
            if clean == "\n" && target.length == 0 {
                // Return at the end of a heading starts a normal paragraph.
                let next = self.paragraphRange(containing: location + 1)
                if next.length == 1, ParagraphProps(self.attributes(at: next.location)).style.isHeading {
                    self.storage.removeAttribute(.pStyle, range: next)
                }
            }
            return NSRange(location: location + cleanLength, length: 0)
        }
    }

    // MARK: Tables

    func tableCell(at index: Int) -> TableCell? {
        ParagraphProps(attributes(at: index)).table
    }

    /// The range of every cell of the table containing `index`.
    func tableRange(containing index: Int) -> NSRange? {
        let i = min(max(index, 0), maxPosition)
        var range = NSRange()
        guard storage.attribute(.pTable, at: i, longestEffectiveRange: &range,
                                in: NSRange(location: 0, length: length)) != nil else { return nil }
        return range
    }

    /// Paragraph breaks may only be deleted if no table is left half removed:
    /// every table the deletion touches must lie entirely inside it.
    private func canRemoveParagraphBreaks(in target: NSRange) -> Bool {
        var allowed = true
        enumerateParagraphs(in: paragraphSpan(for: target)) { paragraph in
            guard allowed, self.tableCell(at: paragraph.location) != nil,
                  let table = self.tableRange(containing: paragraph.location) else { return }
            if table.location < target.location || NSMaxRange(table) > NSMaxRange(target) { allowed = false }
        }
        return allowed
    }

    private func cellTerminator(table: String, columns: Int, row: Int, column: Int) -> NSAttributedString {
        NSAttributedString(string: "\n", attributes: [.pTable: table, .pTableColumns: columns, .pRow: row, .pColumn: column])
    }

    /// Inserts an empty table at `location`, splitting the paragraph there so
    /// that ordinary text always follows the table. Returns the caret position in the first cell.
    func insertTable(rows: Int, columns: Int, at location: Int, selectionBefore: NSRange) -> NSRange? {
        let target = clamp(NSRange(location: location, length: 0))
        guard tableCell(at: target.location) == nil else { return nil }
        return transact(target, selectionBefore: selectionBefore, isTyping: false) {
            let piece = NSMutableAttributedString(string: "\n", attributes: self.paragraphProps(at: target.location))
            let id = UUID().uuidString
            for row in 0..<rows {
                for column in 0..<columns {
                    piece.append(self.cellTerminator(table: id, columns: columns, row: row, column: column))
                }
            }
            self.storage.insert(piece, at: target.location)
            return NSRange(location: target.location + 1, length: 0)
        }
    }

    /// Adds an empty row below the row containing `index`. Returns the caret position in its first cell.
    func addTableRow(at index: Int, selectionBefore: NSRange) -> NSRange? {
        guard let cell = tableCell(at: index), let table = tableRange(containing: index) else { return nil }
        return transact(table, selectionBefore: selectionBefore, isTyping: false) {
            var insertAt = table.location
            self.enumerateParagraphs(in: table) { paragraph in
                if let other = self.tableCell(at: paragraph.location), other.row <= cell.row {
                    insertAt = NSMaxRange(paragraph)
                }
            }
            let rest = NSRange(location: insertAt, length: NSMaxRange(table) - insertAt)
            self.enumerateParagraphs(in: rest) { paragraph in
                if let other = self.tableCell(at: paragraph.location) {
                    self.storage.addAttribute(.pRow, value: other.row + 1, range: paragraph)
                }
            }
            let piece = NSMutableAttributedString()
            for column in 0..<cell.columns {
                piece.append(self.cellTerminator(table: cell.id, columns: cell.columns, row: cell.row + 1, column: column))
            }
            self.storage.insert(piece, at: insertAt)
            return NSRange(location: insertAt, length: 0)
        }
    }

    /// Adds an empty column at the right edge of the table containing `index`.
    func addTableColumn(at index: Int, selectionBefore: NSRange) -> NSRange? {
        guard let cell = tableCell(at: index), cell.columns < Self.maxTableColumns,
              let table = tableRange(containing: index) else { return nil }
        return transact(table, selectionBefore: selectionBefore, isTyping: false) {
            var rowEnds: [(position: Int, row: Int)] = []
            self.enumerateParagraphs(in: table) { paragraph in
                if let other = self.tableCell(at: paragraph.location), other.column == cell.columns - 1 {
                    rowEnds.append((NSMaxRange(paragraph), other.row))
                }
            }
            var caret = selectionBefore.location
            for end in rowEnds.reversed() {
                self.storage.insert(self.cellTerminator(table: cell.id, columns: cell.columns + 1, row: end.row, column: cell.columns),
                                    at: end.position)
                if end.position <= selectionBefore.location { caret += 1 }
            }
            self.storage.addAttribute(.pTableColumns, value: cell.columns + 1,
                                      range: NSRange(location: table.location, length: table.length + rowEnds.count))
            return NSRange(location: caret, length: 0)
        }
    }

    /// Removes the whole table containing `index`.
    func deleteTable(at index: Int, selectionBefore: NSRange) -> NSRange? {
        guard let table = tableRange(containing: index) else { return nil }
        return transact(table, selectionBefore: selectionBefore, isTyping: false) {
            self.storage.deleteCharacters(in: table)
            return NSRange(location: table.location, length: 0)
        }
    }

    static let maxTableColumns = 6

    /// Replaces `range` with one attachment character carrying `attachment` (an inline image).
    @discardableResult
    func insertAttachment(_ attachment: Attrs, replacing range: NSRange, selectionBefore: NSRange) -> NSRange {
        let target = clamp(range)
        return transact(target, selectionBefore: selectionBefore, isTyping: false) {
            var attrs = attachment
            for (key, value) in self.paragraphProps(at: target.location) { attrs[key] = value }
            self.storage.replaceCharacters(in: target, with: NSAttributedString(string: "\u{FFFC}", attributes: attrs))
            return NSRange(location: target.location + 1, length: 0)
        }
    }

    /// Sets or clears (value nil) one character-level override over a range.
    func setCharacterAttribute(_ key: NSAttributedString.Key, value: Any?, range: NSRange, selection: NSRange) {
        let target = clamp(range)
        guard target.length > 0 else { return }
        transact(target, selectionBefore: selection, isTyping: false) {
            if let value {
                self.storage.addAttribute(key, value: value, range: target)
            } else {
                self.storage.removeAttribute(key, range: target)
            }
            return selection
        }
    }

    /// Sets or clears one paragraph property on every paragraph the range touches.
    func setParagraphAttribute(_ key: NSAttributedString.Key, value: Any?, range: NSRange, selection: NSRange) {
        let target = clamp(range)
        transact(target, selectionBefore: selection, isTyping: false) {
            let span = self.paragraphSpan(for: target)
            if let value {
                self.storage.addAttribute(key, value: value, range: span)
            } else {
                self.storage.removeAttribute(key, range: span)
            }
            return selection
        }
    }

    /// Moves every paragraph the range touches one nesting level in or out.
    func adjustParagraphLevel(by delta: Int, maxLevel: Int, range: NSRange, selection: NSRange) {
        let target = clamp(range)
        transact(target, selectionBefore: selection, isTyping: false) {
            self.enumerateParagraphs(in: self.paragraphSpan(for: target)) { paragraph in
                let current = ParagraphProps(self.attributes(at: paragraph.location)).level
                let next = min(max(current + delta, 0), maxLevel)
                if next == 0 {
                    self.storage.removeAttribute(.pLevel, range: paragraph)
                } else {
                    self.storage.addAttribute(.pLevel, value: next, range: paragraph)
                }
            }
            return selection
        }
    }

    /// Reverts the last step. Returns the selection to restore.
    func undo() -> NSRange? {
        guard let record = undoStack.popLast() else { return nil }
        storage.replaceCharacters(in: NSRange(location: record.location, length: record.new.length), with: record.old)
        redoStack.append(record)
        onEdit?(NSRange(location: record.location, length: record.new.length),
                NSRange(location: record.location, length: record.old.length))
        return record.selectionBefore
    }

    func redo() -> NSRange? {
        guard let record = redoStack.popLast() else { return nil }
        storage.replaceCharacters(in: NSRange(location: record.location, length: record.old.length), with: record.new)
        undoStack.append(record)
        onEdit?(NSRange(location: record.location, length: record.old.length),
                NSRange(location: record.location, length: record.new.length))
        return record.selectionAfter
    }

    // MARK: Internals

    @discardableResult
    private func transact(_ range: NSRange, selectionBefore: NSRange, isTyping: Bool, _ body: () -> NSRange) -> NSRange {
        let span = paragraphSpan(for: range)
        let old = storage.attributedSubstring(from: span)
        let lengthBefore = storage.length

        let selectionAfter = body()

        let newSpan = NSRange(location: span.location, length: span.length + storage.length - lengthBefore)
        normalizeParagraphProps(in: newSpan)
        let new = storage.attributedSubstring(from: newSpan)

        // Consecutive keystrokes in one place join the current undo step until
        // the step is `typingStepWindow` old; a pause between keys does not end it.
        let time = now()
        if isTyping, let last = undoStack.last, last.isTyping,
           time - last.startedAt < Self.typingStepWindow,
           last.location == span.location,
           NSEqualRanges(last.selectionAfter, selectionBefore),
           last.new.isEqual(to: old) {
            undoStack[undoStack.count - 1].new = new
            undoStack[undoStack.count - 1].selectionAfter = selectionAfter
        } else {
            undoStack.append(EditRecord(location: span.location, old: old, new: new,
                                        selectionBefore: selectionBefore, selectionAfter: selectionAfter,
                                        isTyping: isTyping, startedAt: time))
        }
        redoStack.removeAll()
        onEdit?(span, newSpan)
        return selectionAfter
    }

    private func paragraphProps(at index: Int) -> Attrs {
        let paragraph = paragraphRange(containing: index)
        let attrs = storage.attributes(at: NSMaxRange(paragraph) - 1, effectiveRange: nil)
        var props: Attrs = [:]
        for key in paraKeys { props[key] = attrs[key] }
        return props
    }

    private func setParagraphProps(_ props: Attrs, onTerminatorOf paragraph: NSRange) {
        let terminator = NSRange(location: NSMaxRange(paragraph) - 1, length: 1)
        for key in paraKeys {
            if let value = props[key] {
                storage.addAttribute(key, value: value, range: terminator)
            } else {
                storage.removeAttribute(key, range: terminator)
            }
        }
    }

    /// Makes every character of each paragraph carry the properties of its terminator.
    private func normalizeParagraphProps(in span: NSRange) {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("normalize", since: profStart) }
#endif
        enumerateParagraphs(in: span) { paragraph in
            let attrs = self.storage.attributes(at: NSMaxRange(paragraph) - 1, effectiveRange: nil)
            for key in paraKeys {
                if let value = attrs[key] {
                    self.storage.addAttribute(key, value: value, range: paragraph)
                } else {
                    self.storage.removeAttribute(key, range: paragraph)
                }
            }
        }
    }

    private static func sanitize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }
}
