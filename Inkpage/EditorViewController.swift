import UIKit
import PhotosUI

/// Hosts the canvas in a scroll view, wires the format bar and undo buttons,
/// and saves the document shortly after each change.
final class EditorViewController: UIViewController, UIScrollViewDelegate, PHPickerViewControllerDelegate {
    private let document: DocumentFile
    private let store: DocumentStore
    private let assets: ImageAssets
    private let scrollView = UIScrollView()
    private let canvas: EditorCanvasView
    private var formatBar: FormatBar!
    private var heightConstraint: NSLayoutConstraint!
    private var saveTimer: Timer?
    private var needsSave = false
    private var lastViewportHeight: CGFloat = 0

    private lazy var undoItem = UIBarButtonItem(image: UIImage(systemName: "arrow.uturn.backward"), primaryAction: UIAction { [weak self] _ in
        self?.canvas.performUndo()
    })
    private lazy var redoItem = UIBarButtonItem(image: UIImage(systemName: "arrow.uturn.forward"), primaryAction: UIAction { [weak self] _ in
        self?.canvas.performRedo()
    })

    init(document: DocumentFile) {
        self.document = document
#if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
#endif
        self.store = DocumentLibrary.shared.load(document)
#if DEBUG
        debugLog("Inkpage timing: load took %.1f ms for %d chars", (CFAbsoluteTimeGetCurrent() - started) * 1000, store.length)
#endif
        self.assets = ImageAssets(folder: document.assetsFolder)
        self.canvas = EditorCanvasView(store: store, assets: assets)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = document.name
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .white
        undoItem.accessibilityLabel = "Undo"
        redoItem.accessibilityLabel = "Redo"
        navigationItem.rightBarButtonItems = [redoItem, undoItem]

        scrollView.backgroundColor = .white
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        scrollView.delegate = self
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        canvas.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(canvas)

        heightConstraint = canvas.heightAnchor.constraint(equalToConstant: 400)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            canvas.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            canvas.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            heightConstraint,
        ])

        formatBar = FormatBar(canvas: canvas)
        formatBar.onInsertImage = { [weak self] in self?.presentImagePicker() }
        formatBar.onEditLink = { [weak self] in self?.presentLinkEditor() }
        canvas.setAccessoryView(formatBar)

        canvas.onHeightChange = { [weak self] in self?.updateCanvasHeight() }
        canvas.onStateChange = { [weak self] in self?.refreshControls() }
        canvas.onRevealCaret = { [weak self] in self?.scrollCaretIntoView(animated: true) }
        // When the keyboard has finished appearing, make sure it is not covering the caret.
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.canvas.isFirstResponder else { return }
            self.scrollCaretIntoView(animated: true)
        }
        canvas.onCaretMoved = { [weak self] in
            self?.scheduleSave()
            self?.scrollCaretIntoView()
        }
        refreshControls()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateCanvasHeight()
        updateVisibleRect()

        // The visible area shrank (the keyboard is coming up): keep the caret in view.
        let height = scrollView.bounds.height
        if height < lastViewportHeight - 1, canvas.isFirstResponder {
            DispatchQueue.main.async { [weak self] in self?.scrollCaretIntoView(animated: true) }
        }
        lastViewportHeight = height
    }

#if DEBUG
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        PerfMonitor.shared.isScrolling = { [weak self] in
            guard let scrollView = self?.scrollView else { return false }
            return scrollView.isDragging || scrollView.isDecelerating
        }
        PerfMonitor.shared.start()
    }
#endif

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
#if DEBUG
        PerfMonitor.shared.stop()
#endif
        saveNow()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisibleRect()
    }

    private func updateVisibleRect() {
        // The drawn area keeps the height of the whole screen even when the
        // keyboard makes the scroll view shorter. Resizing it with the keyboard
        // made iOS animate the change and stretch the text while it did.
        let visible = scrollView.bounds
        let height = max(visible.height, view.bounds.height)
        canvas.setVisibleRect(CGRect(x: visible.minX, y: visible.minY - 120, width: visible.width, height: height + 240))
    }

    private func updateCanvasHeight() {
        let height = max(canvas.layout.contentHeight, scrollView.bounds.height)
        if heightConstraint.constant != height { heightConstraint.constant = height }
    }

    private func refreshControls() {
        undoItem.isEnabled = store.canUndo
        redoItem.isEnabled = store.canRedo
        formatBar.update(canvas.formatState)
    }

    private func scrollCaretIntoView(animated: Bool = false) {
        view.layoutIfNeeded()
        let caret = canvas.caretRectInView.insetBy(dx: 0, dy: -24)
        scrollView.scrollRectToVisible(canvas.convert(caret, to: scrollView), animated: animated)
        updateVisibleRect()
    }

#if DEBUG
    // MARK: Self-test

    /// Drives the editor from inside the app, with no automation tool attached,
    /// so the numbers reflect the editor alone: caret moves across the whole
    /// document, typing, deleting, undo, redo, then a scripted scroll.
    func runSelfTest() {
        Task { @MainActor in
            func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            func phase(_ name: String) { debugLog("Inkpage selftest: phase %@", name) }
            func timed(_ label: String, _ body: () -> Void) {
                let started = CFAbsoluteTimeGetCurrent()
                body()
                debugLog("Inkpage selftest: %@ took %.2f ms", label, (CFAbsoluteTimeGetCurrent() - started) * 1000)
                Prof.report(label)
            }

            phase("idle")
            await pause(3)
            canvas.becomeFirstResponder()
            await pause(2)

            phase("caret")
            let length = store.maxPosition
            for step in 0..<14 {
                let index = length * ((step * 5) % 14) / 14 + step * 7
                timed("caretMove") {
                    canvas.moveSelection(to: NSRange(location: index, length: 0))
                    scrollCaretIntoView()
                }
                await pause(0.5)
            }

            phase("caretNear")
            for step in 0..<8 {
                let index = canvas.selectedRange.location + (step % 2 == 0 ? 40 : -25)
                timed("caretMoveNear") {
                    canvas.moveSelection(to: NSRange(location: index, length: 0))
                    scrollCaretIntoView()
                }
                await pause(0.4)
            }

            // Baseline: the same caret moves in a stock UITextView holding the same text.
            phase("baselineTextView")
            let baseline = UITextView(frame: scrollView.frame)
            baseline.text = store.storage.string
            view.addSubview(baseline)
            baseline.becomeFirstResponder()
            await pause(2)
            for step in 0..<8 {
                let index = length * ((step * 5) % 14) / 14 + step * 7
                timed("textViewCaretMove") { baseline.selectedRange = NSRange(location: index, length: 0) }
                await pause(0.4)
            }
            for step in 0..<6 {
                let index = baseline.selectedRange.location + (step % 2 == 0 ? 40 : -25)
                timed("textViewCaretMoveNear") { baseline.selectedRange = NSRange(location: index, length: 0) }
                await pause(0.4)
            }
            baseline.removeFromSuperview()
            canvas.becomeFirstResponder()
            await pause(1.5)

            phase("typing")
            Prof.report("beforeTyping")
            for character in "The quick brown fox jumps over the lazy dog, twice over. " {
                canvas.insertText(String(character))
                await pause(0.04)
            }
            await pause(0.5)

            Prof.report("typing57")
            phase("deleting")
            for _ in 0..<20 {
                canvas.deleteBackward()
                await pause(0.04)
            }
            await pause(0.5)

            phase("undo")
            for _ in 0..<5 {
                timed("undo") { canvas.performUndo() }
                await pause(0.4)
            }
            phase("redo")
            for _ in 0..<5 {
                timed("redo") { canvas.performRedo() }
                await pause(0.4)
            }

            phase("formatting")
            canvas.moveSelection(to: NSRange(location: canvas.selectedRange.location, length: 0))
            timed("heading") { canvas.setNamedStyle(.heading2) }
            await pause(0.4)
            timed("bulletList") { canvas.toggleList(.bullet) }
            await pause(0.4)
            timed("indent") { canvas.changeLevel(by: 1) }
            await pause(0.4)
            timed("quote") { canvas.toggleQuote() }
            await pause(0.6)

            canvas.resignFirstResponder()
            await pause(1)

            // Scripted scroll: 3,000 points per second down, then back up, one step per frame.
            for (name, direction) in [("scrollDown", 1.0), ("scrollUp", -1.0)] {
                phase(name)
                PerfMonitor.shared.scriptedScroll = true
                let maxOffset = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
                let frames = 60 * 6
                for _ in 0..<frames {
                    let next = min(max(scrollView.contentOffset.y + direction * 50, 0), maxOffset)
                    scrollView.contentOffset.y = next
                    await pause(1.0 / 60)
                }
                PerfMonitor.shared.scriptedScroll = false
                await pause(1)
            }
            phase("done")
        }
    }
#endif

    // MARK: Links

    private func presentLinkEditor() {
        let existing = canvas.linkAtCaret?.url
        let alert = UIAlertController(title: existing == nil ? "Add link" : "Edit link", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "example.com"
            field.text = existing
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.accessibilityLabel = "Link address"
        }
        let finish: () -> Void = { [weak self] in self?.canvas.becomeFirstResponder() }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in finish() })
        if existing != nil {
            alert.addAction(UIAlertAction(title: "Remove Link", style: .destructive) { [weak self] _ in
                self?.canvas.setLink(nil)
                finish()
            })
        }
        alert.addAction(UIAlertAction(title: "Apply", style: .default) { [weak self, weak alert] _ in
            self?.canvas.setLink(alert?.textFields?.first?.text)
            finish()
        })
        present(alert, animated: true)
    }

    // MARK: Images

    private func presentImagePicker() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
            canvas.becomeFirstResponder()
            return
        }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.canvas.becomeFirstResponder()
                if let image = object as? UIImage {
                    self.canvas.insertImage(image)
                }
            }
        }
    }

    // MARK: Saving

    private func scheduleSave() {
        needsSave = true
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            self?.saveNow()
        }
    }

    private func saveNow() {
        saveTimer?.invalidate()
        guard needsSave else { return }
        needsSave = false
        DocumentLibrary.shared.save(store, to: document)
    }
}
