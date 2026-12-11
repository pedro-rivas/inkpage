import UIKit

// The document is one flat string. Formatting is stored as keyed values over
// ranges of that string. A missing character key means "inherit from the
// paragraph's named style"; a present key is an explicit override.

extension NSAttributedString.Key {
    // Character-level overrides
    static let cBold = NSAttributedString.Key("ink.c.bold")            // Bool
    static let cItalic = NSAttributedString.Key("ink.c.italic")        // Bool
    static let cUnderline = NSAttributedString.Key("ink.c.underline")  // Bool
    static let cStrike = NSAttributedString.Key("ink.c.strike")        // Bool
    static let cFont = NSAttributedString.Key("ink.c.font")            // String (font family)
    static let cSize = NSAttributedString.Key("ink.c.size")            // Double (points)
    static let cColor = NSAttributedString.Key("ink.c.color")          // String (#RRGGBB)
    static let cHighlight = NSAttributedString.Key("ink.c.highlight")  // String (#RRGGBB)

    // Paragraph-level properties (the same value on every character of a paragraph)
    static let pStyle = NSAttributedString.Key("ink.p.style")          // String (NamedStyle)
    static let pAlign = NSAttributedString.Key("ink.p.align")          // Int (ParaAlignment)
    static let pList = NSAttributedString.Key("ink.p.list")            // Int (ListKind)
    static let pLevel = NSAttributedString.Key("ink.p.level")          // Int (nesting depth, 0 = none)
    static let pQuote = NSAttributedString.Key("ink.p.quote")          // Bool (block quote)

    // Table cell: every cell is one paragraph that knows which table, row and column it belongs to.
    static let pTable = NSAttributedString.Key("ink.p.table")              // String (table id)
    static let pTableColumns = NSAttributedString.Key("ink.p.tableCols")   // Int (columns in the table)
    static let pRow = NSAttributedString.Key("ink.p.row")                  // Int
    static let pColumn = NSAttributedString.Key("ink.p.col")               // Int

    // Inline image: carried by one placeholder character (U+FFFC).
    // Deliberately not in `charKeys`, so text typed after a picture does not inherit them.
    static let cImage = NSAttributedString.Key("ink.c.image")              // String (asset id)
    static let cImageWidth = NSAttributedString.Key("ink.c.imageWidth")    // Double (points)
    static let cImageHeight = NSAttributedString.Key("ink.c.imageHeight")  // Double (points)

    // Link target. Not in `charKeys`: typing at the edge of a link does not extend it
    // (typing inside one keeps it; see DocumentStore.replace).
    static let cLink = NSAttributedString.Key("ink.c.link")                // String (URL)

    // Draw-time only (set on the Core Text string, never stored)
    static let drawHighlight = NSAttributedString.Key("ink.draw.highlight")
    static let drawStrike = NSAttributedString.Key("ink.draw.strike")
    static let drawTag = NSAttributedString.Key("ink.draw.tag")
    static let drawImage = NSAttributedString.Key("ink.draw.image")
    static let drawImageSize = NSAttributedString.Key("ink.draw.imageSize")
}

let charKeys: [NSAttributedString.Key] = [.cBold, .cItalic, .cUnderline, .cStrike, .cFont, .cSize, .cColor, .cHighlight]
let paraKeys: [NSAttributedString.Key] = [.pStyle, .pAlign, .pList, .pLevel, .pQuote, .pTable, .pTableColumns, .pRow, .pColumn]

typealias Attrs = [NSAttributedString.Key: Any]

enum NamedStyle: String, CaseIterable {
    case normal, title, heading1, heading2, heading3

    var displayName: String {
        switch self {
        case .normal: return "Normal text"
        case .title: return "Title"
        case .heading1: return "Heading 1"
        case .heading2: return "Heading 2"
        case .heading3: return "Heading 3"
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .normal: return 17
        case .title: return 30
        case .heading1: return 26
        case .heading2: return 22
        case .heading3: return 19
        }
    }

    var bold: Bool { self == .heading3 }

    var spaceBefore: CGFloat {
        switch self {
        case .normal: return 0
        case .title: return 4
        case .heading1: return 16
        case .heading2: return 14
        case .heading3: return 12
        }
    }

    var spaceAfter: CGFloat { self == .normal ? 6 : 4 }

    var isHeading: Bool { self != .normal }
}

enum ParaAlignment: Int, CaseIterable {
    case left, center, right

    var flushFactor: CGFloat {
        switch self {
        case .left: return 0
        case .center: return 0.5
        case .right: return 1
        }
    }

    var symbolName: String {
        switch self {
        case .left: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .right: return "text.alignright"
        }
    }

    var displayName: String {
        switch self {
        case .left: return "Left"
        case .center: return "Center"
        case .right: return "Right"
        }
    }
}

enum ListKind: Int {
    case none, bullet, numbered
}

struct TableCell: Equatable {
    let id: String
    let columns: Int
    let row: Int
    let column: Int
}

let tableKeys: [NSAttributedString.Key] = [.pTable, .pTableColumns, .pRow, .pColumn]

struct ParagraphProps {
    var style: NamedStyle = .normal
    var align: ParaAlignment = .left
    var list: ListKind = .none
    var level = 0
    var quote = false
    var table: TableCell?

    init(_ attrs: Attrs) {
        if let id = attrs[.pTable] as? String {
            let columns = max((attrs[.pTableColumns] as? Int) ?? 1, 1)
            table = TableCell(id: id, columns: columns, row: (attrs[.pRow] as? Int) ?? 0,
                              column: min(max((attrs[.pColumn] as? Int) ?? 0, 0), columns - 1))
        }
        quote = (attrs[.pQuote] as? Bool) ?? false
        if let raw = attrs[.pLevel] as? Int { level = min(max(raw, 0), 8) }
        if let raw = attrs[.pStyle] as? String, let s = NamedStyle(rawValue: raw) { style = s }
        if let raw = attrs[.pAlign] as? Int, let a = ParaAlignment(rawValue: raw) { align = a }
        if let raw = attrs[.pList] as? Int, let l = ListKind(rawValue: raw) { list = l }
    }
}

/// The effective look of a run of text: named style defaults with overrides applied.
struct ResolvedCharStyle {
    var bold: Bool
    var italic: Bool
    var underline: Bool
    var strike: Bool
    var family: String?
    var size: CGFloat
    var color: UIColor
    var highlight: UIColor?
    var link: String?

    init(_ attrs: Attrs) {
        link = attrs[.cLink] as? String
        let props = ParagraphProps(attrs)
        let named = props.style
        bold = (attrs[.cBold] as? Bool) ?? named.bold
        italic = (attrs[.cItalic] as? Bool) ?? false
        underline = (attrs[.cUnderline] as? Bool) ?? (link != nil)
        strike = (attrs[.cStrike] as? Bool) ?? false
        family = attrs[.cFont] as? String
        size = (attrs[.cSize] as? Double).map { CGFloat($0) } ?? named.fontSize
        color = (attrs[.cColor] as? String).flatMap { UIColor(hex: $0) } ?? (link != nil ? Palette.linkColor : (props.quote ? UIColor(white: 0.36, alpha: 1) : .black))
        highlight = (attrs[.cHighlight] as? String).flatMap { UIColor(hex: $0) }
    }

    /// Creating a font from a family name is slow, and the same few fonts are
    /// needed over and over, so they are built once and reused.
    private static var fontCache: [String: UIFont] = [:]

    var font: UIFont {
        let key = "\(family ?? "")|\(size)|\(bold)|\(italic)"
        if let cached = Self.fontCache[key] { return cached }
        let built = makeFont()
        Self.fontCache[key] = built
        return built
    }

    private func makeFont() -> UIFont {
        var font: UIFont
        if let family {
            font = UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: family]), size: size)
        } else {
            font = .systemFont(ofSize: size)
        }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
            font = UIFont(descriptor: descriptor, size: size)
        }
        return font
    }
}

/// Tags are plain text of the form @word. They are recognised wherever they
/// appear rather than stored as formatting, so they survive copy, paste and undo for free.
///
/// Typing the trigger character is meant to open a tag chooser later on.
/// Nothing does that yet; `partialTag(in:endingAt:)` is what such a chooser
/// would ask for after each keystroke (see `EditorCanvasView.tagBeingTyped`).
enum TagScanner {
    /// The character that starts a tag.
    static let trigger: Character = "@"

    // Not preceded by a letter, digit or "_" (so the "@" in an e-mail address
    // does not start a tag), nor by another trigger, "/" or "&".
    private static let pattern = try! NSRegularExpression(pattern: "(?<![\\p{L}\\d_@/&])@[\\p{L}_][\\p{L}\\d_-]{0,49}")

    static func ranges(in text: String) -> [NSRange] {
        guard text.contains(trigger) else { return [] }
        return pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
    }

    /// Distinct tags in order of first appearance, lowercased, without the trigger.
    static func tags(in text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for range in ranges(in: text) {
            let tag = (text as NSString).substring(with: NSRange(location: range.location + 1, length: range.length - 1)).lowercased()
            if seen.insert(tag).inserted { result.append(tag) }
        }
        return result
    }

    /// How a tag is shown to the user, for example "@winter".
    static func display(_ tag: String) -> String { String(trigger) + tag }

    /// The tag being typed just before `caret`: the trigger alone, or the
    /// trigger and the letters typed so far. `range` covers the trigger and
    /// the letters; `query` is the letters. Nil when the caret is not right
    /// after a trigger or a partial tag.
    static func partialTag(in text: NSString, endingAt caret: Int) -> (range: NSRange, query: String)? {
        guard caret > 0, caret <= text.length else { return nil }
        let triggerUnit = String(trigger).utf16.first!
        // Walk back over the letters typed so far, to the trigger.
        var start = caret
        while start > 0, caret - start < 50, text.character(at: start - 1) != triggerUnit {
            guard let scalar = Unicode.Scalar(text.character(at: start - 1)), nameCharacters.contains(scalar) else { return nil }
            start -= 1
        }
        guard start > 0, text.character(at: start - 1) == triggerUnit else { return nil }
        let triggerIndex = start - 1
        // The same rule as the pattern: the trigger must not follow a word character.
        if triggerIndex > 0, let before = Unicode.Scalar(text.character(at: triggerIndex - 1)),
           nameCharacters.contains(before) || "@/&".unicodeScalars.contains(before) { return nil }
        return (NSRange(location: triggerIndex, length: caret - triggerIndex),
                text.substring(with: NSRange(location: start, length: caret - start)))
    }

    private static let nameCharacters = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "_-"))
}

enum Palette {
    static let linkColor = UIColor(hex: "#1558D6") ?? .blue
    static let tagColor = UIColor(hex: "#6A1B9A") ?? .purple
    static let tagBackground = UIColor(hex: "#F1E4F7") ?? .lightGray
    static let textColors: [(name: String, hex: String)] = [
        ("Black", "#000000"), ("Gray", "#666666"), ("Red", "#C62828"), ("Orange", "#EF6C00"),
        ("Green", "#2E7D32"), ("Blue", "#1565C0"), ("Purple", "#6A1B9A"),
    ]
    static let highlights: [(name: String, hex: String)] = [
        ("Yellow", "#FFF59D"), ("Green", "#A5D6A7"), ("Blue", "#90CAF9"), ("Pink", "#F48FB1"),
    ]
    static let fonts: [(name: String, family: String?)] = [
        ("Default", nil), ("Georgia", "Georgia"), ("Helvetica Neue", "Helvetica Neue"),
        ("Courier New", "Courier New"), ("Times New Roman", "Times New Roman"),
    ]
}

extension UIColor {
    convenience init?(hex: String) {
        var text = hex
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
