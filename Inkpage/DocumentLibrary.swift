import UIKit

struct DocumentFile: Hashable {
    let url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }
    /// Pictures used by the document live in a folder next to it.
    var assetsFolder: URL { url.deletingPathExtension().appendingPathExtension("assets") }
    var modified: Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}

/// Documents are files in the app's Documents folder, one per document.
final class DocumentLibrary {
    static let shared = DocumentLibrary()
    private let fileExtension = "inkdoc"
    /// Writes happen here so a large document never blocks typing.
    private let saveQueue = DispatchQueue(label: "inkpage.save", qos: .utility)

    private var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func allDocuments() -> [DocumentFile] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { $0.pathExtension == fileExtension }
            .map(DocumentFile.init)
            .sorted { $0.modified > $1.modified }
    }

    /// Creates an empty document, adding a number if the name is taken.
    func create(named rawName: String) throws -> DocumentFile {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let base = trimmed.isEmpty ? "Untitled document" : trimmed
        var url = folder.appendingPathComponent(base).appendingPathExtension(fileExtension)
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(counter)").appendingPathExtension(fileExtension)
            counter += 1
        }
        try DocumentStore().serialized().write(to: url, options: .atomic)
        return DocumentFile(url: url)
    }

    func load(_ document: DocumentFile) -> DocumentStore {
        // Wait for any write still in flight so we never read a stale file.
        saveQueue.sync {}
        guard let data = try? Data(contentsOf: document.url), let store = try? DocumentStore(data: data) else {
            return DocumentStore()
        }
        return store
    }

    private var tagCache: [URL: (modified: Date, tags: [String])] = [:]

    /// The tags used in a document's text. Cached until the file changes.
    func tags(in document: DocumentFile) -> [String] {
        saveQueue.sync {}
        let modified = document.modified
        if let cached = tagCache[document.url], cached.modified == modified { return cached.tags }
        let tags = TagScanner.tags(in: load(document).storage.string)
        tagCache[document.url] = (modified, tags)
        return tags
    }

    func save(_ store: DocumentStore, to document: DocumentFile) {
        let snapshot = store.snapshot()
        saveQueue.async {
            do {
                let started = CFAbsoluteTimeGetCurrent()
                try DocumentStore.serialize(snapshot).write(to: document.url, options: .atomic)
#if DEBUG
                debugLog("Inkpage timing: background save took %.1f ms for %d chars", (CFAbsoluteTimeGetCurrent() - started) * 1000, snapshot.length)
#endif
            } catch {
                print("Inkpage: could not save \(document.name): \(error)")
            }
        }
    }

    func delete(_ document: DocumentFile) throws {
        saveQueue.sync {}
        try FileManager.default.removeItem(at: document.url)
        try? FileManager.default.removeItem(at: document.assetsFolder)
    }
}

/// Stores a document's pictures as JPEG files and hands them back for drawing.
final class ImageAssets {
    private let folder: URL
    private let cache = NSCache<NSString, UIImage>()

    init(folder: URL) {
        self.folder = folder
    }

    func image(id: String) -> UIImage? {
        if let cached = cache.object(forKey: id as NSString) { return cached }
        guard let image = UIImage(contentsOfFile: folder.appendingPathComponent(id).path) else { return nil }
        cache.setObject(image, forKey: id as NSString)
        return image
    }

    /// Scales the picture down if it is very large, saves it, and returns its id
    /// and the size it should be shown at (in points, before fitting to the page).
    func add(_ image: UIImage) -> (id: String, size: CGSize)? {
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let shrink = min(1, 1600 / max(pixelSize.width, pixelSize.height))
        let target = CGSize(width: (pixelSize.width * shrink).rounded(), height: (pixelSize.height * shrink).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let scaled = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let data = scaled.jpegData(compressionQuality: 0.85) else { return nil }
        let id = UUID().uuidString + ".jpg"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(id), options: .atomic)
        } catch {
            return nil
        }
        cache.setObject(scaled, forKey: id as NSString)
        return (id, CGSize(width: target.width / 2, height: target.height / 2))
    }
}

final class DocumentListViewController: UITableViewController {
    private var documents: [DocumentFile] = []
    private var tagsByDocument: [DocumentFile: [String]] = [:]
    /// When set, only documents containing this tag are listed.
    private var filterTag: String?
    private lazy var filterItem = UIBarButtonItem(image: UIImage(systemName: "tag"), menu: nil)
    private let dateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Documents"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "doc")
        let addItem = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] _ in self?.promptForNewDocument() })
        addItem.accessibilityLabel = "New document"
        navigationItem.rightBarButtonItem = addItem
        filterItem.accessibilityLabel = "Filter by tag"
        navigationItem.leftBarButtonItem = filterItem
#if DEBUG
        importSampleIfRequested()
        DispatchQueue.main.async { [weak self] in self?.runSelfTestIfRequested() }
#endif
    }

#if DEBUG
    /// Test hook: launching with INKPAGE_IMPORT_TEXT=<path> creates a document from that text file.
    /// Test hook: INKPAGE_SELFTEST=1 opens "Chapter sample" and runs the scripted performance test.
    private func runSelfTestIfRequested() {
        guard ProcessInfo.processInfo.environment["INKPAGE_SELFTEST"] != nil,
              let document = DocumentLibrary.shared.allDocuments().first(where: { $0.name == "Chapter sample" }) else { return }
        let editor = EditorViewController(document: document)
        navigationController?.pushViewController(editor, animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { editor.runSelfTest() }
    }

    private func importSampleIfRequested() {
        // Test hook: INKPAGE_GENERATE_SAMPLE=<words> creates a long formatted chapter.
        if let text = ProcessInfo.processInfo.environment["INKPAGE_GENERATE_SAMPLE"], let words = Int(text),
           let document = try? DocumentLibrary.shared.create(named: "Chapter sample") {
            let started = CFAbsoluteTimeGetCurrent()
            let store = SampleChapter.build(words: words, assets: ImageAssets(folder: document.assetsFolder))
            debugLog("Inkpage timing: generated sample of %d chars in %.0f ms", store.length, (CFAbsoluteTimeGetCurrent() - started) * 1000)
            DocumentLibrary.shared.save(store, to: document)
        }
        guard let path = ProcessInfo.processInfo.environment["INKPAGE_IMPORT_TEXT"],
              let text = try? String(contentsOfFile: path, encoding: .utf8),
              let document = try? DocumentLibrary.shared.create(named: "Imported sample") else { return }
        let store = DocumentStore()
        store.replace(NSRange(location: 0, length: 0), with: text, typingAttributes: nil,
                      selectionBefore: NSRange(location: 0, length: 0))
        DocumentLibrary.shared.save(store, to: document)
    }
#endif

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        let all = DocumentLibrary.shared.allDocuments()
        tagsByDocument = Dictionary(uniqueKeysWithValues: all.map { ($0, DocumentLibrary.shared.tags(in: $0)) })
        let allTags = Set(tagsByDocument.values.joined()).sorted()
        if let tag = filterTag, !allTags.contains(tag) { filterTag = nil }
        documents = all.filter { document in
            filterTag.map { tagsByDocument[document]?.contains($0) ?? false } ?? true
        }
        title = filterTag.map(TagScanner.display) ?? "Documents"

        var choices = [UIAction(title: "All documents", state: filterTag == nil ? .on : .off) { [weak self] _ in
            self?.filterTag = nil
            self?.reload()
        }]
        choices += allTags.map { tag in
            UIAction(title: TagScanner.display(tag), state: tag == filterTag ? .on : .off) { [weak self] _ in
                self?.filterTag = tag
                self?.reload()
            }
        }
        filterItem.menu = UIMenu(title: allTags.isEmpty ? "No tags yet. Type \(TagScanner.display("word")) in a document." : "Filter by tag", children: choices)
        filterItem.image = UIImage(systemName: filterTag == nil ? "tag" : "tag.fill")
        tableView.reloadData()
        if documents.isEmpty {
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "doc.text")
            empty.text = "No documents yet"
            empty.secondaryText = "Tap + to create your first document."
            contentUnavailableConfiguration = empty
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    private func promptForNewDocument() {
        let alert = UIAlertController(title: "New document", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Untitled document"
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Create", style: .default) { [weak self, weak alert] _ in
            self?.createDocument(named: alert?.textFields?.first?.text ?? "")
        })
        present(alert, animated: true)
    }

    private func createDocument(named name: String) {
        do {
            let document = try DocumentLibrary.shared.create(named: name)
            navigationController?.pushViewController(EditorViewController(document: document), animated: true)
        } catch {
            showError("The document could not be created.", error)
        }
    }

    private func showError(_ message: String, _ error: Error) {
        let alert = UIAlertController(title: message, message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        documents.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "doc", for: indexPath)
        let document = documents[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = document.name
        let age = Date().timeIntervalSince(document.modified)
        let edited = age < 60
            ? "Edited just now"
            : "Edited " + dateFormatter.localizedString(for: document.modified, relativeTo: Date())
        let tags = (tagsByDocument[document] ?? []).prefix(4).map(TagScanner.display).joined(separator: " ")
        content.secondaryText = tags.isEmpty ? edited : tags + " · " + edited
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = UIImage(systemName: "doc.text.fill")
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        navigationController?.pushViewController(EditorViewController(document: documents[indexPath.row]), animated: true)
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            guard let self else { return done(false) }
            do {
                try DocumentLibrary.shared.delete(self.documents[indexPath.row])
                self.reload()
                done(true)
            } catch {
                self.showError("The document could not be deleted.", error)
                done(false)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
