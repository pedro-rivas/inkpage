import UIKit

/// The "Insert link" / "Edit link" screen: the text to show and the address
/// it leads to, with Cancel on the left and Done on the right. Done is only
/// available once there is an address.
final class LinkEditorViewController: UIViewController, UITextFieldDelegate {
    /// Called with the result, or nil when cancelled.
    var onFinish: (((text: String, url: String)?) -> Void)?

    private let isEditingLink: Bool
    private let textField = LinkEditorViewController.makeField(placeholder: "Text to show")
    private let urlField = LinkEditorViewController.makeField(placeholder: "example.com")
    private lazy var doneItem = UIBarButtonItem(image: UIImage(systemName: "checkmark"), style: .done,
                                                target: self, action: #selector(done))

    init(text: String, url: String?) {
        isEditingLink = url != nil
        super.init(nibName: nil, bundle: nil)
        textField.text = text
        urlField.text = url
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = isEditingLink ? "Edit link" : "Insert link"
        navigationItem.leftBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "xmark"), style: .plain,
                                                           target: self, action: #selector(cancel))
        navigationItem.leftBarButtonItem?.accessibilityLabel = "Cancel"
        navigationItem.rightBarButtonItem = doneItem
        doneItem.accessibilityLabel = "Done"

        textField.accessibilityLabel = "Link text"
        textField.returnKeyType = .next
        urlField.accessibilityLabel = "Link address"
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.returnKeyType = .done
        for field in [textField, urlField] {
            field.delegate = self
            field.addTarget(self, action: #selector(changed), for: .editingChanged)
        }

        let stack = UIStackView(arrangedSubviews: [
            Self.makeLabel("Text"), textField, Self.makeLabel("Link"), urlField,
        ])
        stack.axis = .vertical
        stack.spacing = 6
        stack.setCustomSpacing(16, after: textField)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            textField.heightAnchor.constraint(equalToConstant: 44),
            urlField.heightAnchor.constraint(equalToConstant: 44),
        ])
        changed()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Straight to the field that still needs filling in.
        ((textField.text ?? "").isEmpty ? textField : urlField).becomeFirstResponder()
    }

    private var address: String { (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    @objc private func changed() {
        doneItem.isEnabled = !address.isEmpty
    }

    @objc private func cancel() { onFinish?(nil) }

    @objc private func done() {
        guard !address.isEmpty else { return }
        onFinish?((textField.text ?? "", address))
    }

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        if field === textField { urlField.becomeFirstResponder() } else { done() }
        return false
    }

    private static func makeField(placeholder: String) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.borderStyle = .roundedRect
        field.clearButtonMode = .always
        field.font = .preferredFont(forTextStyle: .body)
        return field
    }

    private static func makeLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        return label
    }
}
