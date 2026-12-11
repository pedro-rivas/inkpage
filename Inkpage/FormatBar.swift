import UIKit

/// The strip of formatting controls that rides on top of the keyboard.
final class FormatBar: UIInputView {
    private weak var canvas: EditorCanvasView?
    private let stack = UIStackView()

    private let boldButton = FormatBar.makeButton(symbol: "bold", label: "Bold")
    private let italicButton = FormatBar.makeButton(symbol: "italic", label: "Italic")
    private let underlineButton = FormatBar.makeButton(symbol: "underline", label: "Underline")
    private let strikeButton = FormatBar.makeButton(symbol: "strikethrough", label: "Strikethrough")
    private let styleButton = FormatBar.makeButton(symbol: "textformat.size", label: "Paragraph style")
    private let fontButton = FormatBar.makeButton(symbol: "textformat", label: "Font")
    private let smallerButton = FormatBar.makeButton(symbol: "textformat.size.smaller", label: "Smaller text")
    private let largerButton = FormatBar.makeButton(symbol: "textformat.size.larger", label: "Larger text")
    private let colorButton = FormatBar.makeButton(symbol: "paintpalette", label: "Text color")
    private let highlightButton = FormatBar.makeButton(symbol: "highlighter", label: "Highlight color")
    private let alignButton = FormatBar.makeButton(symbol: "text.alignleft", label: "Alignment")
    private let bulletButton = FormatBar.makeButton(symbol: "list.bullet", label: "Bulleted list")
    private let numberButton = FormatBar.makeButton(symbol: "list.number", label: "Numbered list")
    private let outdentButton = FormatBar.makeButton(symbol: "decrease.indent", label: "Decrease indent")
    private let indentButton = FormatBar.makeButton(symbol: "increase.indent", label: "Increase indent")
    /// Tables are switched off for now. The model and layout still understand
    /// them, so a table already in a document keeps displaying.
    static let tablesEnabled = false
    private let tableButton = FormatBar.makeButton(symbol: "tablecells", label: "Table")
    private let linkButton = FormatBar.makeButton(symbol: "link", label: "Link")
    /// Asked to show the link editor.
    var onEditLink: (() -> Void)?
    private let quoteButton = FormatBar.makeButton(symbol: "text.quote", label: "Block quote")
    private let imageButton = FormatBar.makeButton(symbol: "photo", label: "Insert image")
    /// Asked to show an image picker; the bar itself cannot present one.
    var onInsertImage: (() -> Void)?
    private let doneButton = FormatBar.makeButton(symbol: "keyboard.chevron.compact.down", label: "Hide keyboard")

    init(canvas: EditorCanvasView) {
        self.canvas = canvas
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 48), inputViewStyle: .keyboard)
        autoresizingMask = .flexibleWidth

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        doneButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(doneButton)

        stack.axis = .horizontal
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        for button in [styleButton, boldButton, italicButton, underlineButton, strikeButton, colorButton,
                       highlightButton, fontButton, smallerButton, largerButton, alignButton, bulletButton, numberButton, outdentButton, indentButton, quoteButton, linkButton, imageButton] + (FormatBar.tablesEnabled ? [tableButton] : []) {
            stack.addArrangedSubview(button)
        }

        NSLayoutConstraint.activate([
            doneButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            doneButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: doneButton.leadingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])

        boldButton.addAction(UIAction { [weak self] _ in self?.canvas?.toggle(.cBold) }, for: .touchUpInside)
        italicButton.addAction(UIAction { [weak self] _ in self?.canvas?.toggle(.cItalic) }, for: .touchUpInside)
        underlineButton.addAction(UIAction { [weak self] _ in self?.canvas?.toggle(.cUnderline) }, for: .touchUpInside)
        strikeButton.addAction(UIAction { [weak self] _ in self?.canvas?.toggle(.cStrike) }, for: .touchUpInside)
        smallerButton.addAction(UIAction { [weak self] _ in self?.canvas?.changeFontSize(by: -1) }, for: .touchUpInside)
        largerButton.addAction(UIAction { [weak self] _ in self?.canvas?.changeFontSize(by: 1) }, for: .touchUpInside)
        bulletButton.addAction(UIAction { [weak self] _ in self?.canvas?.toggleList(.bullet) }, for: .touchUpInside)
        numberButton.addAction(UIAction { [weak self] _ in self?.canvas?.toggleList(.numbered) }, for: .touchUpInside)
        outdentButton.addAction(UIAction { [weak self] _ in self?.canvas?.changeLevel(by: -1) }, for: .touchUpInside)
        indentButton.addAction(UIAction { [weak self] _ in self?.canvas?.changeLevel(by: 1) }, for: .touchUpInside)
        quoteButton.addAction(UIAction { [weak self] _ in self?.canvas?.toggleQuote() }, for: .touchUpInside)
        linkButton.addAction(UIAction { [weak self] _ in self?.onEditLink?() }, for: .touchUpInside)
        imageButton.addAction(UIAction { [weak self] _ in self?.onInsertImage?() }, for: .touchUpInside)
        doneButton.addAction(UIAction { [weak self] _ in self?.canvas?.resignFirstResponder() }, for: .touchUpInside)

        for button in [styleButton, fontButton, colorButton, highlightButton, alignButton, tableButton] {
            button.showsMenuAsPrimaryAction = true
        }
        colorButton.menu = UIMenu(title: "Text color", children: Palette.textColors.map { entry in
            UIAction(title: entry.name, image: FormatBar.swatch(entry.hex)) { [weak self] _ in
                self?.canvas?.setCharacterAttribute(.cColor, value: entry.hex == "#000000" ? nil : entry.hex)
            }
        })
        highlightButton.menu = UIMenu(title: "Highlight", children:
            [UIAction(title: "None", image: UIImage(systemName: "circle.slash")) { [weak self] _ in
                self?.canvas?.setCharacterAttribute(.cHighlight, value: nil)
            }] + Palette.highlights.map { entry in
                UIAction(title: entry.name, image: FormatBar.swatch(entry.hex)) { [weak self] _ in
                    self?.canvas?.setCharacterAttribute(.cHighlight, value: entry.hex)
                }
            })
        update(FormatState())
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Reflects the caret's formatting in the buttons and rebuilds the checkmark menus.
    func update(_ state: FormatState) {
        boldButton.isSelected = state.bold
        italicButton.isSelected = state.italic
        underlineButton.isSelected = state.underline
        strikeButton.isSelected = state.strike
        bulletButton.isSelected = state.list == .bullet
        numberButton.isSelected = state.list == .numbered
        if !FormatBar.tablesEnabled {
            tableButton.menu = nil
        } else if state.inTable {
            tableButton.menu = UIMenu(title: "Table", children: [
                UIAction(title: "Add row below", image: UIImage(systemName: "plus.rectangle")) { [weak self] _ in
                    self?.canvas?.addTableRow()
                },
                UIAction(title: "Add column", image: UIImage(systemName: "plus.rectangle.portrait")) { [weak self] _ in
                    self?.canvas?.addTableColumn()
                },
                UIAction(title: "Delete table", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.canvas?.deleteTable()
                },
            ])
        } else {
            let sizes = [(2, 2), (3, 3), (4, 3), (5, 4)]
            tableButton.menu = UIMenu(title: "Insert table", children: sizes.map { rows, columns in
                UIAction(title: "\(rows) rows × \(columns) columns") { [weak self] _ in
                    self?.canvas?.insertTable(rows: rows, columns: columns)
                }
            })
        }
        tableButton.isSelected = state.inTable
        quoteButton.isSelected = state.quote
        linkButton.isSelected = state.link != nil
        outdentButton.isEnabled = state.level > 0
        indentButton.isEnabled = state.level < TextLayout.maxLevel
        alignButton.configuration?.image = UIImage(systemName: state.align.symbolName)

        styleButton.menu = UIMenu(title: "Paragraph style", children: NamedStyle.allCases.map { style in
            UIAction(title: style.displayName, state: style == state.style ? .on : .off) { [weak self] _ in
                self?.canvas?.setNamedStyle(style)
            }
        })
        alignButton.menu = UIMenu(title: "Alignment", children: ParaAlignment.allCases.map { align in
            UIAction(title: align.displayName, image: UIImage(systemName: align.symbolName),
                     state: align == state.align ? .on : .off) { [weak self] _ in
                self?.canvas?.setParagraphAttribute(.pAlign, value: align == .left ? nil : align.rawValue)
            }
        })
        fontButton.menu = UIMenu(title: "Font", children: Palette.fonts.map { entry in
            UIAction(title: entry.name, state: entry.family == state.family ? .on : .off) { [weak self] _ in
                self?.canvas?.setCharacterAttribute(.cFont, value: entry.family)
            }
        })
    }

    private static func makeButton(symbol: String, label: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9)
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        button.changesSelectionAsPrimaryAction = false
        button.configurationUpdateHandler = { button in
            var config = button.configuration
            config?.baseForegroundColor = button.isSelected ? .white : .label
            config?.background.backgroundColor = button.isSelected ? .tintColor : .clear
            button.configuration = config
        }
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        return button
    }

    private static func swatch(_ hex: String) -> UIImage? {
        UIImage(systemName: "circle.fill")?
            .withTintColor(UIColor(hex: hex) ?? .black, renderingMode: .alwaysOriginal)
    }
}
