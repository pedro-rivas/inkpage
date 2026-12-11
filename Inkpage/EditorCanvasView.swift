import UIKit
import UIKit.UIGestureRecognizerSubclass

final class DocPosition: UITextPosition {
    let index: Int
    init(_ index: Int) { self.index = index }
}

final class DocRange: UITextRange {
    let range: NSRange
    init(_ range: NSRange) { self.range = range }
    override var start: UITextPosition { DocPosition(range.location) }
    override var end: UITextPosition { DocPosition(NSMaxRange(range)) }
    override var isEmpty: Bool { range.length == 0 }
}

final class DocSelectionRect: UITextSelectionRect {
    private let _rect: CGRect
    private let _containsStart: Bool
    private let _containsEnd: Bool
    init(rect: CGRect, containsStart: Bool, containsEnd: Bool) {
        _rect = rect
        _containsStart = containsStart
        _containsEnd = containsEnd
    }
    override var rect: CGRect { _rect }
    override var writingDirection: NSWritingDirection { .leftToRight }
    override var containsStart: Bool { _containsStart }
    override var containsEnd: Bool { _containsEnd }
    override var isVertical: Bool { false }
}

/// Draws the visible slice of the document. The canvas itself is as tall as
/// the document but has no bitmap; this view covers only what is on screen,
/// so memory and drawing time do not grow with document length.
final class RenderView: UIView {
    weak var layout: TextLayout?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Duration of the most recent draw pass, for diagnostics.
    static var lastDrawMilliseconds: Double = 0

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let layout else { return }
        let started = CFAbsoluteTimeGetCurrent()
        context.translateBy(x: -frame.minX, y: -frame.minY)
        layout.draw(in: context, rect: rect.offsetBy(dx: frame.minX, dy: frame.minY))
        Self.lastDrawMilliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1000
#if DEBUG
        PerfMonitor.shared.recordDraw(milliseconds: Self.lastDrawMilliseconds)
#endif
    }
}

/// What the format bar needs to know about the caret or selection.
struct FormatState {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var size: CGFloat = 17
    var style: NamedStyle = .normal
    var align: ParaAlignment = .left
    var list: ListKind = .none
    var level = 0
    var quote = false
    var inTable = false
    var link: String?
    var family: String?
}

/// The document canvas: a plain view that draws the whole document itself and
/// talks to the keyboard through `UITextInput`. Because it answers the
/// keyboard's questions about text and geometry, autocorrect, predictions,
/// dictation and the system selection UI all work without a `UITextView`.
final class EditorCanvasView: UIView, UITextInput {
    let store: DocumentStore
    let layout = TextLayout()
    private let assets: ImageAssets

    /// Fired after the content or selection changed (to refresh toolbars).
    var onStateChange: (() -> Void)?
    /// Fired when the laid-out height changed.
    var onHeightChange: (() -> Void)?
    /// Fired after an edit so the owner can keep the caret on screen.
    var onCaretMoved: (() -> Void)?
    /// Fired when the caret was placed by a tap and should be scrolled into view.
    var onRevealCaret: (() -> Void)?
    /// Fired when the user asks to add or edit a link from the edit menu.
    var onEditLink: (() -> Void)?

    private var selection = NSRange(location: 0, length: 0)
    private var marked: NSRange?
    /// Formatting chosen with nothing selected, applied to the next typed text.
    private var typingAttributes: Attrs?
    private var laidOutWidth: CGFloat = 0
    private var accessory: UIView?
    private lazy var textInteraction = UITextInteraction(for: .editable)
    private let renderView = RenderView()
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    private let tapObserver = TapObserver()
    /// Until this time, caret placements coming from the system's own tap handling are ignored.
    private var ignoreSystemCaretUntil: CFTimeInterval = 0
    private var editMenuTimer: Timer?

    init(store: DocumentStore, assets: ImageAssets) {
        self.store = store
        self.assets = assets
        super.init(frame: .zero)
        layout.imageProvider = { [assets] id in assets.image(id: id) }
        backgroundColor = .white
        renderView.layout = layout
        addSubview(renderView)

        textInteraction.textInput = self
        addInteraction(textInteraction)
        addInteraction(editMenu)

        tapObserver.delegate = self
        tapObserver.onTap = { [weak self] point, count in self?.handleTap(at: point, count: count) }
        tapObserver.onTouchBegan = { [weak self] in self?.silenceSystemTaps() }
        addGestureRecognizer(tapObserver)

        store.onEdit = { [weak self] old, new in self?.layoutEdited(old: old, new: new) }
        centerWindow(on: selection)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Layout and drawing

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != laidOutWidth { relayout() }
    }

    /// Full layout: on first display and whenever the width changes.
    func relayout() {
        guard bounds.width > 0 else { return }
        laidOutWidth = bounds.width
        let before = layout.contentHeight
#if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
#endif
        layout.rebuild(store: store, width: bounds.width)
#if DEBUG
        debugLog("Inkpage timing: full layout took %.1f ms for %d paragraphs", (CFAbsoluteTimeGetCurrent() - started) * 1000, layout.paragraphs.count)
#endif
        if layout.contentHeight != before { onHeightChange?() }
        renderView.setNeedsDisplay()
        placeCursorView()
    }

    /// Incremental layout after an edit: only the touched paragraphs are typeset again.
    private func layoutEdited(old: NSRange, new: NSRange) {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("layoutEdited", since: profStart) }
#endif
        guard bounds.width > 0, laidOutWidth == bounds.width else { return }
        let before = layout.contentHeight
        if !layout.update(store: store, replacing: old, with: new) {
            layout.rebuild(store: store, width: bounds.width)
        }
        if layout.contentHeight != before { onHeightChange?() }
        renderView.setNeedsDisplay()
    }

    /// The part of the document that is on screen. Only this part is drawn.
    func setVisibleRect(_ rect: CGRect) {
        let target = rect.intersection(bounds).integral
        guard !target.isNull, target != renderView.frame else { return }
#if DEBUG
        if UIView.inheritedAnimationDuration > 0, target.size != renderView.frame.size {
            debugLog("Inkpage stretch: drawn area resized %.0f -> %.0f pt high inside a %.2f s animation",
                     renderView.frame.height, target.height, UIView.inheritedAnimationDuration)
        }
#endif
        // Never animated: an animated change would stretch or slide the drawn text.
        UIView.performWithoutAnimation { renderView.frame = target }
        renderView.setNeedsDisplay()
    }

    // MARK: Taps

    /// The system text interaction snaps a tap to the nearest word boundary,
    /// which can leave the caret far from the finger, and its double tap does
    /// not select a word in a custom text view. Taps are therefore handled
    /// here, the moment the finger lifts: one tap places the caret on the
    /// character that was tapped, two select the word, three the paragraph.
    /// Long press, double-tap-and-drag and the selection handles stay with
    /// the system, so a selection can be extended by dragging.
    /// Turns off the system text interaction's plain tap gestures, which
    /// would otherwise act on the same taps a moment later. Called at the
    /// start of every touch because the system may switch them back on.
    private func silenceSystemTaps() {
#if DEBUG
        if ProcessInfo.processInfo.environment["INKPAGE_KEEP_SYSTEM_TAPS"] != nil { return }
#endif
        for recognizer in gestureRecognizers ?? [] where recognizer.isEnabled {
            // The system's multi-tap recogniser is not a tap recogniser by type,
            // so it is matched by name. It also switches the caret display on,
            // which the editor now does itself (see `refreshSelectionDisplay`).
            if recognizer is UITapGestureRecognizer || String(describing: type(of: recognizer)).contains("MultiTap") {
                recognizer.isEnabled = false
            }
        }
    }

    private func handleTap(at point: CGPoint, count: Int) {
        let index = layout.closestIndex(to: point)
        if !isFirstResponder { becomeFirstResponder() }
        // The system also reacts to the same tap; its caret placement must not replace this one.
        ignoreSystemCaretUntil = CACurrentMediaTime() + 0.45
        switch count {
        case 1:
            let tappedCaret = selection.length == 0 && selection.location == index
            moveSelection(to: NSRange(location: index, length: 0))
            // After scrolling far, the tap lands outside the stretch of text the
            // system currently knows about. The system then draws the caret at
            // the edge of that stretch, usually off screen, so the caret seemed
            // to vanish. Moving that stretch here, before the system handles
            // the same tap, keeps the caret where the finger was.
            if !windowComfortablyContains(selection) { flushKeyboardSync() }
            // A later tap on the caret, or a tap into a link, brings up the menu.
            if tappedCaret || linkAtCaret != nil { scheduleEditMenu() } else { editMenu.dismissMenu() }
            onRevealCaret?()
        case 2:
            // Any menu still on screen belongs to the caret, not to the word.
            editMenu.dismissMenu()
            let word = wordRange(at: index)
            moveSelection(to: word)
            flushKeyboardSync()
            if word.length > 0 { scheduleEditMenu() }
        default:
            editMenu.dismissMenu()
            let paragraph = store.paragraphRange(containing: index)
            moveSelection(to: NSRange(location: paragraph.location, length: max(paragraph.length - 1, 0)))
            flushKeyboardSync()
            scheduleEditMenu()
        }
#if DEBUG
        let caret = layout.caretRect(at: index)
        debugLog("Inkpage tap: t=%.3f tap %d at (%.0f, %.0f) -> index %d, caret at (%.0f, %.0f), selected %d+%d",
                 CACurrentMediaTime(), count, point.x, point.y, index, caret.midX, caret.midY, selection.location, selection.length)
#endif
    }

#if DEBUG
    /// Logs where the system has actually drawn the caret at several moments
    /// after a tap, next to where the editor wants it.
    private func traceDrawnCaret(tapNumber: Int) {
        Self.traceSerial += 1
        let serial = Self.traceSerial
        for delay in [0.0, 0.02, 0.05, 0.1, 0.2, 0.4, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let cursor = self.selectionDisplay?.cursorView else { return }
                let drawn = cursor.convert(cursor.bounds, to: self)
                let wanted = self.layout.caretRect(at: NSMaxRange(self.selection))
                debugLog("Inkpage caret: tap#%d +%.0fms drawn (%.0f, %.0f) wanted (%.0f, %.0f) off by %.0f pt hidden=%d",
                         serial, delay * 1000, drawn.midX, drawn.midY, wanted.midX, wanted.midY,
                         hypot(drawn.midX - wanted.midX, drawn.midY - wanted.midY), cursor.isHidden || cursor.alpha == 0 ? 1 : 0)
            }
        }
    }
    private static var traceSerial = 0
#endif

    /// The word at `index`, or the single character there when it is not part of a word.
    private func wordRange(at index: Int) -> NSRange {
        let paragraph = store.paragraphRange(containing: index)
        let content = NSRange(location: paragraph.location, length: max(paragraph.length - 1, 0))
        guard content.length > 0 else { return NSRange(location: content.location, length: 0) }
        var found: NSRange?
        store.string.enumerateSubstrings(in: content, options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            if range.location <= index && index <= NSMaxRange(range) {
                found = range
                stop.pointee = true
            } else if range.location > index {
                stop.pointee = true
            }
        }
        if let found { return found }
        let at = min(max(index, content.location), NSMaxRange(content) - 1)
        return store.string.rangeOfComposedCharacterSequence(at: at)
    }

    // MARK: Responder

    override var canBecomeFirstResponder: Bool { true }

    override var inputAccessoryView: UIView? { accessory }

    func setAccessoryView(_ view: UIView) { accessory = view }

    // MARK: Input window
    //
    // iOS re-reads the text between `beginningOfDocument` and `endOfDocument`
    // whenever the selection changes. On a long document that costs tens of
    // milliseconds per tap. The keyboard only needs the text near the caret,
    // so the editor presents a window of the document around the selection
    // and moves that window as the selection moves.

    private static let windowPadding = 1500
    private static let windowMargin = 300
    private var windowStart = 0
    /// Characters between the end of the window and the end of the document.
    /// Stored this way so typing inside the window never invalidates it.
    private var windowTail = 0

    private var windowEnd: Int { min(max(windowStart, store.maxPosition - windowTail), store.maxPosition) }

    private func windowComfortablyContains(_ range: NSRange) -> Bool {
        let startOK = windowStart == 0 || range.location >= windowStart + Self.windowMargin
        let endOK = windowTail == 0 || NSMaxRange(range) <= windowEnd - Self.windowMargin
        return startOK && endOK && range.location >= windowStart && NSMaxRange(range) <= windowEnd
    }

    /// Re-centres the window on `range`, snapped to whole paragraphs.
    private func centerWindow(on range: NSRange) {
        let from = max(range.location - Self.windowPadding, 0)
        let to = min(NSMaxRange(range) + Self.windowPadding, store.maxPosition)
        windowStart = store.paragraphRange(containing: from).location
        let end = min(NSMaxRange(store.paragraphRange(containing: to)) - 1, store.maxPosition)
        windowTail = max(store.maxPosition - end, 0)
    }

    /// Typing can carry the caret to the edge of the window. The window is then
    /// moved on the next run-loop turn, outside the keyboard's own call.
    private func recenterWindowAfterTypingIfNeeded() {
        guard !windowComfortablyContains(selection) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.windowComfortablyContains(self.selection), self.marked == nil else { return }
            self.inputDelegate?.textWillChange(self)
            self.centerWindow(on: self.selection)
            self.inputDelegate?.textDidChange(self)
        }
    }

    // MARK: Selection helpers

    var selectedRange: NSRange { selection }

    var caretRectInView: CGRect { layout.caretRect(at: NSMaxRange(selection)) }

    // MARK: Telling the keyboard
    //
    // Telling iOS that the selection or text changed makes the keyboard
    // rebuild its suggestion bar, which blocks the app for tens of
    // milliseconds. So the editor first shows the result (caret, text), and
    // tells the keyboard a moment later, once per burst of changes.

    private var keyboardSyncTimer: Timer?
    /// The system drew the caret at a position the editor did not accept.
    private var displayOutOfSync = false
    /// The system is currently drawing a highlighted range.
    private var displayedRange = false
    private static let keyboardSyncDelay: TimeInterval = 0.06

    /// The system object that draws the caret and the selection handles.
    private var selectionDisplay: UITextSelectionDisplayInteraction? {
        interactions.lazy.compactMap { $0 as? UITextSelectionDisplayInteraction }.first
    }

    /// Redraws the caret or selection at once, without involving the keyboard.
    /// Returns false when that is not possible on this system.
    @discardableResult
    private func refreshSelectionDisplay() -> Bool {
        guard let selectionDisplay else { return false }
        if isFirstResponder, !selectionDisplay.isActivated { selectionDisplay.isActivated = true }
        selectionDisplay.setNeedsSelectionUpdate()
        placeCursorView()
        return true
    }

    /// The caret view. The system shows, hides and blinks it, but only the
    /// editor positions it. Left to the system, the caret is only moved once
    /// the keyboard has been told about a change (slow), and from a copy of
    /// the selection that can be out of date (the caret jumped or stayed behind).
    private let cursorView = PinnedCursorView()

    private func placeCursorView() {
        guard let display = selectionDisplay else { return }
        if display.cursorView !== cursorView { display.cursorView = cursorView }
        guard selection.length == 0, let container = cursorView.superview else { return }
        let caret = convert(layout.caretRect(at: selection.location), to: container)
        cursorView.pinnedFrame = CGRect(x: caret.midX - 1, y: caret.minY, width: 2, height: caret.height)
    }

    private func scheduleKeyboardSync() {
        keyboardSyncTimer?.invalidate()
        guard refreshSelectionDisplay() else {
            flushKeyboardSync()
            return
        }
        let timer = Timer(timeInterval: Self.keyboardSyncDelay, repeats: false) { [weak self] _ in
            self?.flushKeyboardSync()
        }
        // Default mode: the timer waits while a finger is scrolling or dragging
        // a selection handle, so the keyboard's work never interrupts a gesture.
        RunLoop.main.add(timer, forMode: .default)
        keyboardSyncTimer = timer
    }

    private func flushKeyboardSync() {
        keyboardSyncTimer?.invalidate()
        keyboardSyncTimer = nil
#if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
#endif
        // A "text changed" pair moves the stretch of text the system knows
        // about and, for a plain caret, is the cheapest way to tell the keyboard.
        // A "selection changed" pair is needed for a selected range (highlight
        // and handles are only drawn after it) and when the system has drawn
        // the caret somewhere else than the editor put it.
        let windowMoves = !windowComfortablyContains(selection)
        // (The pair is also needed to take a highlight away again.)
        let selectionPair = selection.length > 0 || displayedRange || displayOutOfSync
        displayOutOfSync = false
        displayedRange = selection.length > 0
        if windowMoves || !selectionPair {
            inputDelegate?.textWillChange(self)
            if windowMoves { centerWindow(on: selection) }
            inputDelegate?.textDidChange(self)
        }
        if selectionPair {
            inputDelegate?.selectionWillChange(self)
            inputDelegate?.selectionDidChange(self)
        }
#if DEBUG
        debugLog("Inkpage split: keyboard told in %.2f ms", (CFAbsoluteTimeGetCurrent() - started) * 1000)
#endif
    }

    /// Programmatic selection change.
    func moveSelection(to range: NSRange) {
#if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
#endif
        selection = store.clamp(range)
        marked = nil
        typingAttributes = nil
        scheduleKeyboardSync()
        onStateChange?()
#if DEBUG
        debugLog("Inkpage split: move shown in %.2f ms", (CFAbsoluteTimeGetCurrent() - started) * 1000)
        traceDrawnCaret(tapNumber: 0)
#endif
    }

    /// Runs a change that did not come from the keyboard (formatting, undo).
    private func programmaticChange(_ body: () -> NSRange?) {
#if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
        defer {
            PerfMonitor.shared.recordEdit(milliseconds: (CFAbsoluteTimeGetCurrent() - started) * 1000)
            debugLog("Inkpage split: change shown in %.2f ms", (CFAbsoluteTimeGetCurrent() - started) * 1000)
        }
#endif
        if let newSelection = body() { selection = store.clamp(newSelection) }
        marked = nil
        scheduleKeyboardSync()
        onStateChange?()
        onCaretMoved?()
    }

    // MARK: Formatting API

    private func attributesAtCaret() -> Attrs {
        let location = selection.location
        let source: Int
        if selection.length > 0 || location == 0 || store.string.character(at: location - 1) == 10 {
            source = location
        } else {
            source = location - 1
        }
        var attrs = store.attributes(at: source)
        let paragraph = store.attributes(at: location)
        for key in paraKeys { attrs[key] = paragraph[key] }
        if let typingAttributes {
            for key in charKeys { attrs[key] = typingAttributes[key] }
        }
        return attrs
    }

    var formatState: FormatState {
        let attrs = attributesAtCaret()
        let resolved = ResolvedCharStyle(attrs)
        let props = ParagraphProps(attrs)
        return FormatState(bold: resolved.bold, italic: resolved.italic, underline: resolved.underline,
                           strike: resolved.strike, size: resolved.size, style: props.style,
                           align: props.align, list: props.list, level: props.level, quote: props.quote, inTable: props.table != nil, link: linkAtCaret?.url, family: resolved.family)
    }

    func setCharacterAttribute(_ key: NSAttributedString.Key, value: Any?) {
        if selection.length == 0 {
            var attrs: Attrs = [:]
            let current = attributesAtCaret()
            for key in charKeys { attrs[key] = current[key] }
            attrs[key] = value
            typingAttributes = attrs
            onStateChange?()
        } else {
            programmaticChange {
                store.setCharacterAttribute(key, value: value, range: selection, selection: selection)
                return selection
            }
        }
    }

    func toggle(_ key: NSAttributedString.Key) {
        let state = formatState
        let current: Bool
        switch key {
        case .cBold: current = state.bold
        case .cItalic: current = state.italic
        case .cUnderline: current = state.underline
        default: current = state.strike
        }
        setCharacterAttribute(key, value: !current)
    }

    func changeFontSize(by delta: CGFloat) {
        let size = min(max(formatState.size + delta, 8), 96)
        setCharacterAttribute(.cSize, value: Double(size))
    }

    func setParagraphAttribute(_ key: NSAttributedString.Key, value: Any?) {
        // Lists, quotes and indents do not apply inside table cells.
        if [.pList, .pQuote, .pLevel].contains(key), store.tableCell(at: selection.location) != nil { return }
        let keepTyping = typingAttributes
        programmaticChange {
            store.setParagraphAttribute(key, value: value, range: selection, selection: selection)
            return selection
        }
        typingAttributes = keepTyping
    }

    func setNamedStyle(_ style: NamedStyle) {
        setParagraphAttribute(.pStyle, value: style == .normal ? nil : style.rawValue)
    }

    func toggleList(_ kind: ListKind) {
        let next: ListKind = formatState.list == kind ? .none : kind
        setParagraphAttribute(.pList, value: next == .none ? nil : next.rawValue)
    }

    /// Nests (delta 1) or un-nests (delta -1) the selected paragraphs.
    func changeLevel(by delta: Int) {
        guard store.tableCell(at: selection.location) == nil else { return }
        let keepTyping = typingAttributes
        programmaticChange {
            store.adjustParagraphLevel(by: delta, maxLevel: TextLayout.maxLevel, range: selection, selection: selection)
            return selection
        }
        typingAttributes = keepTyping
    }

    // MARK: Tables

    func insertTable(rows: Int, columns: Int) {
        programmaticChange {
            store.insertTable(rows: rows, columns: columns, at: NSMaxRange(selection), selectionBefore: selection)
        }
        typingAttributes = nil
    }

    func addTableRow() {
        programmaticChange { store.addTableRow(at: selection.location, selectionBefore: selection) }
    }

    func addTableColumn() {
        programmaticChange { store.addTableColumn(at: selection.location, selectionBefore: selection) }
    }

    func deleteTable() {
        programmaticChange { store.deleteTable(at: selection.location, selectionBefore: selection) }
    }

    /// Return inside a table moves to the next cell (or out of the table after the last one).
    private func moveToNextCell() {
        let paragraph = store.paragraphRange(containing: selection.location)
        moveSelection(to: NSRange(location: NSMaxRange(paragraph), length: 0))
        onCaretMoved?()
    }

    // MARK: Links

    /// The link under the caret (or at the start of the selection) and the text it covers.
    var linkAtCaret: (url: String, range: NSRange)? {
        let index = min(selection.location, store.maxPosition)
        var candidates = [index]
        if selection.length == 0 && index > 0 { candidates.append(index - 1) }
        let whole = NSRange(location: 0, length: store.length)
        for candidate in candidates {
            var range = NSRange()
            if let url = store.storage.attribute(.cLink, at: candidate, longestEffectiveRange: &range, in: whole) as? String {
                return (url, range)
            }
        }
        return nil
    }

    /// Sets, changes or (with nil) removes a link. With a selection it applies
    /// to the selection, inside a link to that link; otherwise the address is inserted as linked text.
    func setLink(_ rawURL: String?) {
        let url = rawURL.flatMap(Self.normalizedURL)
        if selection.length > 0 {
            programmaticChange {
                store.setCharacterAttribute(.cLink, value: url, range: selection, selection: selection)
                return selection
            }
        } else if let existing = linkAtCaret {
            programmaticChange {
                store.setCharacterAttribute(.cLink, value: url, range: existing.range, selection: selection)
                return selection
            }
        } else if let url {
            programmaticChange {
                store.replace(selection, with: url, typingAttributes: typingAttributes, selectionBefore: selection,
                              extraAttributes: [.cLink: url])
            }
        }
    }

    /// What the link editor starts from: the link under the caret, else the
    /// selected text, else nothing (a new link is inserted at the caret).
    struct LinkDraft {
        var range: NSRange
        var text: String
        var url: String?
    }

    var linkDraft: LinkDraft {
        if selection.length == 0, let link = linkAtCaret {
            return LinkDraft(range: link.range, text: store.string.substring(with: link.range), url: link.url)
        }
        if selection.length > 0 {
            let whole = selection.length > 0 ? linkAtCaret : nil
            return LinkDraft(range: selection, text: store.string.substring(with: selection), url: whole?.url)
        }
        return LinkDraft(range: selection, text: "", url: nil)
    }

    /// Applies the link editor's result to `draft.range`: the text is replaced
    /// when it was changed (or there was none), and the whole of it links to
    /// `rawURL`. With no text the address itself becomes the text. The caret
    /// ends up after the link.
    func applyLink(text: String, url rawURL: String, to draft: LinkDraft) {
        guard let url = Self.normalizedURL(rawURL) else { return }
        let shown = text.trimmingCharacters(in: .newlines).isEmpty ? url : text.replacingOccurrences(of: "\n", with: " ")
        let range = store.clamp(draft.range)
        programmaticChange {
            if shown == draft.text, range.length > 0 {
                // Same text: keep its formatting and only add the link.
                store.setCharacterAttribute(.cLink, value: url, range: range, selection: selection)
                return NSRange(location: NSMaxRange(range), length: 0)
            }
            return store.replace(range, with: shown, typingAttributes: typingAttributes, selectionBefore: selection,
                                 extraAttributes: [.cLink: url])
        }
        typingAttributes = nil
    }

    // MARK: Tags

    /// The tag being typed at the caret, if any: just the trigger character,
    /// or the trigger and some letters. This is the place a tag chooser would
    /// hook in: after each keystroke it would read this, offer tags matching
    /// `query`, and replace `range` with the chosen one. Nothing calls it yet.
    var tagBeingTyped: (range: NSRange, query: String)? {
        guard selection.length == 0 else { return nil }
        return TagScanner.partialTag(in: store.string, endingAt: selection.location)
    }

    func openLinkAtCaret() {
        guard let link = linkAtCaret, let url = URL(string: link.url) else { return }
        UIApplication.shared.open(url)
    }

    /// Adds https:// when the address has no scheme. Returns nil for empty input.
    static func normalizedURL(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") || trimmed.lowercased().hasPrefix("mailto:") { return trimmed }
        return "https://" + trimmed
    }

    func toggleQuote() {
        setParagraphAttribute(.pQuote, value: formatState.quote ? nil : true)
    }

    /// Stores the picture with the document and inserts it at the caret.
    func insertImage(_ image: UIImage) {
        guard let asset = assets.add(image) else { return }
        let attachment: Attrs = [.cImage: asset.id, .cImageWidth: Double(asset.size.width), .cImageHeight: Double(asset.size.height)]
        programmaticChange {
            store.insertAttachment(attachment, replacing: selection, selectionBefore: selection)
        }
        typingAttributes = nil
    }

    /// Steps out of list or quote structure one notch: un-nest first, then drop
    /// the bullet, then the quote. Returns false when the paragraph has none of them.
    private func stepOutOfList() -> Bool {
        let state = formatState
        if state.level > 0 {
            changeLevel(by: -1)
            return true
        }
        if state.list != .none {
            setParagraphAttribute(.pList, value: nil)
            return true
        }
        if state.quote {
            setParagraphAttribute(.pQuote, value: nil)
            return true
        }
        return false
    }

    func performUndo() {
        guard store.canUndo else { return }
        programmaticChange { store.undo() }
        typingAttributes = nil
    }

    func performRedo() {
        guard store.canRedo else { return }
        programmaticChange { store.redo() }
        typingAttributes = nil
    }

    // MARK: UIKeyInput

    var hasText: Bool { store.maxPosition > 0 }

    func insertText(_ text: String) {
        editMenu.dismissMenu()
        let target = marked ?? selection

        if text == "\n" && store.tableCell(at: target.location) != nil {
            moveToNextCell()
            return
        }

        // Return on an empty list item ends the list instead of adding another item.
        if text == "\n" && target.length == 0 {
            let paragraph = store.paragraphRange(containing: target.location)
            if paragraph.length == 1 && stepOutOfList() { return }
        }
#if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
        defer { PerfMonitor.shared.recordEdit(milliseconds: (CFAbsoluteTimeGetCurrent() - started) * 1000) }
#endif

        selection = store.replace(target, with: text, typingAttributes: typingAttributes, selectionBefore: selection)
        marked = nil
        typingAttributes = nil
        recenterWindowAfterTypingIfNeeded()
        placeCursorView()
        onStateChange?()
        onCaretMoved?()
    }

    func deleteBackward() {
        editMenu.dismissMenu()
#if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
        defer { PerfMonitor.shared.recordEdit(milliseconds: (CFAbsoluteTimeGetCurrent() - started) * 1000) }
#endif
        var target = marked ?? selection
        if target.length == 0 {
            // Backspace at the start of a list item un-nests it, then removes the bullet.
            let paragraph = store.paragraphRange(containing: target.location)
            if paragraph.location == target.location && stepOutOfList() { return }
            guard target.location > 0 else { return }
            target = store.string.rangeOfComposedCharacterSequence(at: target.location - 1)
        }
        selection = store.replace(target, with: "", typingAttributes: nil, selectionBefore: selection)
        marked = nil
        typingAttributes = nil
        recenterWindowAfterTypingIfNeeded()
        placeCursorView()
        onStateChange?()
        onCaretMoved?()
    }

    // MARK: UITextInput — text access

    func text(in range: UITextRange) -> String? {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("text(in:)", since: profStart) }
#endif
        guard let range = range as? DocRange else { return nil }
#if DEBUG
        if range.range.length > 2000 { debugLog("Inkpage split: system asked for %d characters of text", range.range.length) }
#endif
        return store.string.substring(with: store.clamp(range.range))
    }

    func replace(_ range: UITextRange, withText text: String) {
        guard let range = range as? DocRange else { return }
        selection = store.replace(range.range, with: text, typingAttributes: nil, selectionBefore: selection)
        marked = nil
        typingAttributes = nil
        placeCursorView()
        onStateChange?()
        onCaretMoved?()
    }

    var selectedTextRange: UITextRange? {
        get { DocRange(selection) }
        set {
            guard let range = newValue as? DocRange else { return }
            let clamped = store.clamp(range.range)
            guard !NSEqualRanges(clamped, selection) else {
                // The system repeating what the editor already did for this tap.
                // (It used to bring up the caret menu here, after every plain tap
                // that happened to land where the system would put the caret too.)
                return
            }
#if DEBUG
            debugLog("Inkpage tap: t=%.3f system set selection to %d+%d", CACurrentMediaTime(), clamped.location, clamped.length)
#endif
            if CACurrentMediaTime() < ignoreSystemCaretUntil {
                // The system's version of a tap the editor already handled: a
                // caret at a slightly different place, or a word it wants to
                // re-open for autocorrection. The editor's selection stands:
                // the caret view is put back at once, and the system is told
                // with the next message to the keyboard.
                displayOutOfSync = true
                scheduleKeyboardSync()
                return
            }
            // Handle drags arrive here from the system text interaction, many
            // per second; the keyboard hears about them once the drag pauses.
                selection = clamped
            marked = nil
            typingAttributes = nil
            displayedRange = clamped.length > 0
            scheduleKeyboardSync()
            // Selecting text, or tapping into a link, brings up the menu.
            if clamped.length > 0 || linkAtCaret != nil { scheduleEditMenu() } else { editMenu.dismissMenu() }
            onStateChange?()
        }
    }

    var markedTextRange: UITextRange? { marked.map { DocRange($0) } }

    var markedTextStyle: [NSAttributedString.Key: Any]?

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        let target = marked ?? selection
        let text = markedText ?? ""
        _ = store.replace(target, with: text, typingAttributes: typingAttributes, selectionBefore: selection)
        let length = (text as NSString).length
        marked = length > 0 ? NSRange(location: target.location, length: length) : nil
        selection = store.clamp(NSRange(location: target.location + selectedRange.location, length: selectedRange.length))
        placeCursorView()
        onStateChange?()
        onCaretMoved?()
    }

    func unmarkText() {
        marked = nil
    }

    // The "document" the system sees is the window around the caret, not the whole text.
    var beginningOfDocument: UITextPosition { DocPosition(min(windowStart, store.maxPosition)) }
    var endOfDocument: UITextPosition { DocPosition(windowEnd) }

    weak var inputDelegate: UITextInputDelegate?

    lazy var tokenizer: UITextInputTokenizer = ExactTapTokenizer(editor: self)

    /// True for a moment after the editor placed the caret for a tap. See `ExactTapTokenizer`.
    fileprivate var isPlacingTapCaret: Bool { CACurrentMediaTime() < ignoreSystemCaretUntil }

    // MARK: UITextInput — positions

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("textRange", since: profStart) }
#endif
        guard let from = fromPosition as? DocPosition, let to = toPosition as? DocPosition else { return nil }
        let start = min(from.index, to.index)
        return DocRange(NSRange(location: start, length: abs(to.index - from.index)))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("position(offset)", since: profStart) }
#endif
        guard let position = position as? DocPosition else { return nil }
        let index = position.index + offset
        guard index >= windowStart && index <= windowEnd else { return nil }
        return DocPosition(index)
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("position(direction)", since: profStart) }
#endif
        guard let position = position as? DocPosition else { return nil }
        switch direction {
        case .left: return self.position(from: position, offset: -offset)
        case .right: return self.position(from: position, offset: offset)
        case .up, .down:
            let caret = layout.caretRect(at: position.index)
            let step = caret.height * CGFloat(offset) * (direction == .up ? -1 : 1)
            return DocPosition(layout.closestIndex(to: CGPoint(x: caret.midX, y: caret.midY + step)))
        @unknown default: return nil
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        guard let a = position as? DocPosition, let b = other as? DocPosition else { return .orderedSame }
        if a.index < b.index { return .orderedAscending }
        if a.index > b.index { return .orderedDescending }
        return .orderedSame
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        guard let a = from as? DocPosition, let b = toPosition as? DocPosition else { return 0 }
        return b.index - a.index
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        guard let range = range as? DocRange else { return nil }
        switch direction {
        case .left, .up: return DocPosition(range.range.location)
        default: return DocPosition(NSMaxRange(range.range))
        }
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let position = position as? DocPosition else { return nil }
        switch direction {
        case .left, .up: return DocRange(store.clamp(NSRange(location: max(position.index - 1, 0), length: 1)))
        default: return DocRange(store.clamp(NSRange(location: position.index, length: 1)))
        }
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .leftToRight
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    // MARK: UITextInput — geometry

    func firstRect(for range: UITextRange) -> CGRect {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("firstRect", since: profStart) }
#endif
        guard let range = range as? DocRange else { return .zero }
        return layout.selectionRects(for: range.range).first ?? layout.caretRect(at: range.range.location)
    }

    func caretRect(for position: UITextPosition) -> CGRect {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("caretRect", since: profStart) }
#endif
        guard let position = position as? DocPosition else { return .zero }
        return layout.caretRect(at: position.index)
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("selectionRects", since: profStart) }
#endif
        guard let range = range as? DocRange else { return [] }
        let rects = layout.selectionRects(for: range.range)
        return rects.enumerated().map { index, rect in
            DocSelectionRect(rect: rect, containsStart: index == 0, containsEnd: index == rects.count - 1)
        }
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("closestPosition", since: profStart) }
#endif
        return DocPosition(layout.closestIndex(to: point))
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        guard let range = range as? DocRange else { return nil }
        let index = layout.closestIndex(to: point)
        return DocPosition(min(max(index, range.range.location), NSMaxRange(range.range)))
    }

    func characterRange(at point: CGPoint) -> UITextRange? {
#if DEBUG
        let profStart = CFAbsoluteTimeGetCurrent()
        defer { Prof.add("characterRange(at)", since: profStart) }
#endif
        // The character under the point. `closestIndex` gives the nearest gap
        // between characters, so the character is the one before that gap when
        // the point lies to its left. (Always returning the character after
        // the gap made the system place its caret one character off.)
        var index = layout.closestIndex(to: point)
        let gap = layout.caretRect(at: index)
        if point.x < gap.midX, index > 0, store.paragraphRange(containing: index).location < index { index -= 1 }
        return DocRange(store.clamp(NSRange(location: index, length: 1)))
    }

    // MARK: Edit menu actions

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)), #selector(cut(_:)),
             #selector(toggleBoldface(_:)), #selector(toggleItalics(_:)), #selector(toggleUnderline(_:)):
            return selection.length > 0
        case #selector(paste(_:)):
            return UIPasteboard.general.hasStrings
        case #selector(selectAll(_:)):
            return hasText && selection.length < store.maxPosition
        case #selector(select(_:)):
            return hasText && selection.length == 0
        default:
            return false
        }
    }

    override func copy(_ sender: Any?) {
        guard selection.length > 0 else { return }
        UIPasteboard.general.string = store.string.substring(with: selection)
    }

    override func cut(_ sender: Any?) {
        guard selection.length > 0 else { return }
        copy(sender)
        programmaticChange {
            store.replace(selection, with: "", typingAttributes: nil, selectionBefore: selection)
        }
    }

    override func paste(_ sender: Any?) {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        programmaticChange {
            store.replace(selection, with: text, typingAttributes: typingAttributes, selectionBefore: selection)
        }
        typingAttributes = nil
    }

    override func selectAll(_ sender: Any?) {
        moveSelection(to: NSRange(location: 0, length: store.maxPosition))
    }

    override func select(_ sender: Any?) {
        let position = DocPosition(selection.location)
        if let word = tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.forward))
            ?? tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.backward)),
           let range = word as? DocRange {
            moveSelection(to: range.range)
        }
    }

    /// The system text interaction asks here for its own edit menu after a
    /// double tap. The editor already shows one (see "Edit menu" below), and
    /// the two appeared one after the other, so the system's is left empty.
    func editMenu(for textRange: UITextRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
#if DEBUG
        debugLog("Inkpage menu: t=%.3f system asked for its own menu (suppressed)", CACurrentMediaTime())
#endif
        return UIMenu(children: [])
    }

    override func toggleBoldface(_ sender: Any?) { toggle(.cBold) }
    override func toggleItalics(_ sender: Any?) { toggle(.cItalic) }
    override func toggleUnderline(_ sender: Any?) { toggle(.cUnderline) }
}

// MARK: Edit menu

extension EditorCanvasView: UIEditMenuInteractionDelegate {
    /// Shows Cut / Copy / Paste / Select once the selection has settled
    /// (handles are still being dragged while changes keep arriving).
    private func scheduleEditMenu() {
        editMenuTimer?.invalidate()
        // Longer than the double-tap window (0.4 s), so the caret menu of a first
        // tap can never appear just before the word menu of the second.
        editMenuTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            guard let self, self.isFirstResponder else { return }
            let anchor = self.layout.selectionRects(for: self.selection).first ?? self.caretRectInView
            let configuration = UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: anchor.midX, y: anchor.minY))
#if DEBUG
            debugLog("Inkpage menu: t=%.3f editor presents its menu", CACurrentMediaTime())
#endif
            self.editMenu.presentEditMenu(with: configuration)
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        // Only the entries the editor supports. The system also suggests
        // Replace, Look Up, Share and others, shows the menu with them, then
        // rebuilds it without them a moment later, so the menu visibly changed.
        let kept: Set<UIMenu.Identifier> = [.standardEdit, .format]
        let actions = suggestedActions.filter { element in
            guard let menu = element as? UIMenu else { return false }
            return kept.contains(menu.identifier)
        }
        guard linkAtCaret != nil else {
            // With text selected, the menu offers to link it (as in Google Docs).
            guard selection.length > 0 else { return UIMenu(children: actions) }
            let insert = UIAction(title: "Insert Link", image: UIImage(systemName: "link")) { [weak self] _ in
                self?.onEditLink?()
            }
            return UIMenu(children: actions + [insert])
        }
        let open = UIAction(title: "Open Link", image: UIImage(systemName: "safari")) { [weak self] _ in
            self?.openLinkAtCaret()
        }
        let edit = UIAction(title: "Edit Link", image: UIImage(systemName: "pencil")) { [weak self] _ in
            self?.onEditLink?()
        }
        let remove = UIAction(title: "Remove Link", image: UIImage(systemName: "link.badge.minus")) { [weak self] _ in
            self?.setLink(nil)
        }
        return UIMenu(children: [open, edit, remove] + actions)
    }

#if DEBUG
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willPresentMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        debugLog("Inkpage menu: t=%.3f a menu is appearing (editor's own: %d)", CACurrentMediaTime(), interaction === editMenu ? 1 : 0)
    }
#endif

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        layout.selectionRects(for: selection).first ?? caretRectInView
    }
}

extension EditorCanvasView: UIGestureRecognizerDelegate {
    /// The tap observer never blocks the system's long-press, drag and handle gestures.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === tapObserver
    }
}

/// Watches touches and reports taps the moment the finger lifts, with the
/// number of taps in a row. It never takes part in the contest between
/// gesture recognisers, so no other gesture can delay or swallow a tap,
/// and it never delays or blocks another gesture.
final class TapObserver: UIGestureRecognizer {
    var onTap: ((CGPoint, Int) -> Void)?
    var onTouchBegan: (() -> Void)?

    private var startPoint: CGPoint = .zero
    private var startTime: CFTimeInterval = 0
    private var isTap = false
    private var lastTapTime: CFTimeInterval = 0
    private var lastTapPoint: CGPoint = .zero
    private var tapCount = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func shouldRequireFailure(of otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouchBegan?()
        guard let touch = touches.first, let view, (event.allTouches?.count ?? 1) == 1 else {
            isTap = false
            return
        }
        startPoint = touch.location(in: view)
        startTime = CACurrentMediaTime()
        isTap = true
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard isTap, let touch = touches.first, let view else { return }
        let point = touch.location(in: view)
        if hypot(point.x - startPoint.x, point.y - startPoint.y) > 10 { isTap = false }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        // The state is deliberately left alone: a recogniser that has ended or
        // failed gets no more touches until every system text gesture has timed
        // out, which is how the second tap of a double tap used to get lost.
        guard isTap, let touch = touches.first, let view else { return }
        let now = CACurrentMediaTime()
        // A longer press is the system's loupe gesture, not a tap.
        guard now - startTime < 0.45 else { return }
        let point = touch.location(in: view)
        let follows = now - lastTapTime < 0.4 && hypot(point.x - lastTapPoint.x, point.y - lastTapPoint.y) < 30
        tapCount = follows && tapCount < 3 ? tapCount + 1 : 1
        lastTapTime = now
        lastTapPoint = point
#if DEBUG
        debugLog("Inkpage tap: t=%.3f finger down for %.0f ms", now, (now - startTime) * 1000)
#endif
        onTap?(point, tapCount)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        isTap = false
    }
}

/// The system handles the same tap after the editor and moves its caret to the
/// nearest word boundary. For that moment this tokenizer reports every
/// position as a boundary, so the system leaves the caret exactly where the
/// editor put it. At all other times it behaves like the standard tokenizer.
final class ExactTapTokenizer: UITextInputStringTokenizer {
    private weak var editor: EditorCanvasView?

    init(editor: EditorCanvasView) {
        self.editor = editor
        super.init(textInput: editor)
    }

    override func isPosition(_ position: UITextPosition, atBoundary granularity: UITextGranularity,
                             inDirection direction: UITextDirection) -> Bool {
        if granularity == .word, editor?.isPlacingTapCaret == true { return true }
        return super.isPosition(position, atBoundary: granularity, inDirection: direction)
    }

    override func position(from position: UITextPosition, toBoundary granularity: UITextGranularity,
                           inDirection direction: UITextDirection) -> UITextPosition? {
        if granularity == .word, editor?.isPlacingTapCaret == true { return position }
        return super.position(from: position, toBoundary: granularity, inDirection: direction)
    }
}

/// A caret that only moves when the editor says so. The system owns the view
/// (it shows, hides and blinks it) but its attempts to position it are ignored.
final class PinnedCursorView: UIView, UITextCursorView {
    var pinnedFrame: CGRect = .zero {
        didSet {
            guard pinnedFrame != oldValue else { return }
            super.frame = pinnedFrame
            restartBlink()
        }
    }

    var isBlinking = false {
        didSet { if isBlinking != oldValue { restartBlink() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 1
        backgroundColor = tintColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var frame: CGRect {
        get { super.frame }
        set { super.frame = pinnedFrame }
    }

    override var center: CGPoint {
        get { super.center }
        set { super.center = CGPoint(x: pinnedFrame.midX, y: pinnedFrame.midY) }
    }

    override var bounds: CGRect {
        get { super.bounds }
        set { super.bounds = CGRect(origin: .zero, size: pinnedFrame.size) }
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        backgroundColor = tintColor
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restartBlink()
    }

    func resetBlinkAnimation() { restartBlink() }

    /// Solid for half a second after any change, then on and off once a second.
    private func restartBlink() {
        layer.removeAnimation(forKey: "blink")
        guard isBlinking, window != nil else { return }
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 0]
        blink.keyTimes = [0, 0.5, 1]
        blink.calculationMode = .discrete
        blink.duration = 1
        blink.repeatCount = .infinity
        layer.add(blink, forKey: "blink")
    }
}
