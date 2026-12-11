#if DEBUG
import UIKit

/// Debug-only: builds a long chapter that uses every text component the
/// editor supports (except tables), for performance testing.
enum SampleChapter {
    private static let subjects = ["Mara", "The harbour master", "Old Tobias", "The lighthouse keeper", "Her brother",
                                   "The stranger", "The ferryman", "Captain Ilse", "The baker's daughter", "Nobody in the village"]
    private static let verbs = ["watched", "remembered", "counted", "followed", "ignored", "mended", "carried",
                                "questioned", "sketched", "buried"]
    private static let objects = ["the last boat of the season", "a ledger nobody had opened in years",
                                  "the frozen ropes along the quay", "every lantern on the north road",
                                  "the letter she never sent", "a map with the coastline drawn wrong",
                                  "the bells that rang without wind", "three crates marked for the mainland",
                                  "the names carved under the pier", "a winter that would not end"]
    private static let tails = ["while the tide went out", "long before the snow arrived", "as if nothing had changed",
                                "and said nothing to the others", "until the lamps burned low",
                                "because the ice had reached the harbour mouth", "though the storm was already turning",
                                "with a patience that frightened people", "and the gulls fell silent",
                                "when the first ship failed to return"]
    private static let partTitles = ["The Quay at Dusk", "What the Ledger Said", "Salt and Lamp Oil", "The North Road",
                                     "A Map Drawn Wrong", "Bells Without Wind", "Crates for the Mainland", "Under the Pier"]

    private final class Builder {
        let out = NSMutableAttributedString()
        var words = 0
        private var seed: UInt64 = 20_261_210

        func pick(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }

        func sentence() -> String {
            "\(subjects[pick(subjects.count)]) \(verbs[pick(verbs.count)]) \(objects[pick(objects.count)]) \(tails[pick(tails.count)])."
        }

        func sentences(_ count: Int) -> String {
            (0..<count).map { _ in sentence() }.joined(separator: " ")
        }

        func paragraph(_ runs: [(String, Attrs)], _ props: Attrs = [:]) {
            let start = out.length
            for (text, attrs) in runs {
                out.append(NSAttributedString(string: text, attributes: attrs))
                words += text.split(whereSeparator: { $0 == " " || $0 == "\u{FFFC}" }).count
            }
            out.append(NSAttributedString(string: "\n"))
            if !props.isEmpty {
                out.addAttributes(props, range: NSRange(location: start, length: out.length - start))
            }
        }

        func plain(_ text: String, _ props: Attrs = [:]) {
            paragraph([(text, [:])], props)
        }
    }

    static func build(words target: Int, assets: ImageAssets) -> DocumentStore {
        let b = Builder()
        b.plain("Chapter Seven: The Long Winter", [.pStyle: NamedStyle.title.rawValue, .pAlign: ParaAlignment.center.rawValue])
        b.plain("A generated test chapter for measuring the editor", [.pAlign: ParaAlignment.center.rawValue])

        var part = 0
        while b.words < target {
            part += 1
            b.plain("Part \(part): \(partTitles[(part - 1) % partTitles.count])", [.pStyle: NamedStyle.heading1.rawValue])

            // Every character style in one paragraph, plus a link and tags.
            b.paragraph([
                (b.sentence() + " ", [:]),
                ("This part is set in bold. ", [.cBold: true]),
                (b.sentence() + " ", [:]),
                ("This aside is in italics, ", [.cItalic: true]),
                ("this phrase is underlined, ", [.cUnderline: true]),
                ("and this one is struck out. ", [.cStrike: true]),
                ("A warning written in red. ", [.cColor: "#C62828"]),
                ("A line she marked in yellow. ", [.cHighlight: "#FFF59D"]),
                ("A larger remark. ", [.cSize: 22.0]),
                ("A small footnote-sized remark. ", [.cSize: 13.0]),
                ("A sentence set in Georgia. ", [.cFont: "Georgia"]),
                ("Bold, italic and blue at once. ", [.cBold: true, .cItalic: true, .cColor: "#1565C0"]),
                ("See ", [:]),
                ("the harbour records", [.cLink: "https://example.com/records/\(part)"]),
                (" for more, filed under #winter and #harbour. ", [:]),
                (b.sentences(2), [:]),
            ])
            b.plain(b.sentences(6))

            b.plain("What was known", [.pStyle: NamedStyle.heading2.rawValue])
            b.plain(b.sentence(), [.pList: ListKind.bullet.rawValue])
            b.plain(b.sentence(), [.pList: ListKind.bullet.rawValue])
            b.plain(b.sentence(), [.pList: ListKind.bullet.rawValue, .pLevel: 1])
            b.plain(b.sentence(), [.pList: ListKind.bullet.rawValue, .pLevel: 1])
            b.plain(b.sentence(), [.pList: ListKind.bullet.rawValue, .pLevel: 2])
            b.plain(b.sentence(), [.pList: ListKind.bullet.rawValue])

            b.plain(b.sentences(2), [.pAlign: ParaAlignment.center.rawValue])
            b.plain(b.sentences(1), [.pAlign: ParaAlignment.right.rawValue])

            b.plain("In order", [.pStyle: NamedStyle.heading3.rawValue])
            b.plain(b.sentence(), [.pList: ListKind.numbered.rawValue])
            b.plain(b.sentence(), [.pList: ListKind.numbered.rawValue, .pLevel: 1])
            b.plain(b.sentence(), [.pList: ListKind.numbered.rawValue, .pLevel: 1])
            b.plain(b.sentence(), [.pList: ListKind.numbered.rawValue, .pLevel: 2])
            b.plain(b.sentence(), [.pList: ListKind.numbered.rawValue])
            b.plain(b.sentence(), [.pList: ListKind.numbered.rawValue])

            b.plain(b.sentences(2), [.pQuote: true])
            b.plain(b.sentences(1), [.pQuote: true])

            b.paragraph([
                (b.sentences(3) + " ", [:]),
                ("A note typed on the old machine. ", [.cFont: "Courier New"]),
                (b.sentences(3) + " Tagged #ledger for part \(part).", [:]),
            ])

            if part % 4 == 1, let asset = assets.add(picture(number: part)) {
                b.paragraph([("\u{FFFC}", [.cImage: asset.id, .cImageWidth: Double(asset.size.width),
                                           .cImageHeight: Double(asset.size.height)])],
                            [.pAlign: ParaAlignment.center.rawValue])
            }

            b.plain(b.sentences(8))
        }
        return DocumentStore(attributed: b.out)
    }

    /// A simple coloured picture with a label, so no photo library is needed.
    private static func picture(number: Int) -> UIImage {
        let size = CGSize(width: 800, height: 450)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(hue: CGFloat(number % 10) / 10, saturation: 0.45, brightness: 0.8, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 1, alpha: 0.35).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 520, y: 60, width: 200, height: 200))
            let text = "Illustration for part \(number)" as NSString
            text.draw(at: CGPoint(x: 40, y: 360), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.white,
            ])
        }
    }
}
#endif
