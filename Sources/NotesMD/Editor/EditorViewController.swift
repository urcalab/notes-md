import AppKit
import NotesMDCore

/// Shows one file at a time and saves it on its own: shortly after typing stops, when switching
/// files, and when the app goes to the background or quits.
///
/// In a Git repository it marks the lines changed since the last commit, and can switch to a
/// read-only view of those changes ("Compare with Last Commit").
final class EditorViewController: NSViewController, NSTextViewDelegate {
    private(set) var fileURL: URL?
    /// A file deleted since the last commit, whose changes are on screen. (It can't be edited.)
    private(set) var deletedFileURL: URL?
    private(set) var isShowingChanges = false
    /// Called when the file, or whether its changes are on screen, changes.
    var onFileChange: ((URL?) -> Void)?
    /// Called for links to text files, so they open inside Notes MD.
    var onOpenFile: ((URL) -> Void)?
    /// What to compare a file against. Unset outside a Git repository.
    var gitBase: ((URL) async -> GitBase)?
    /// The open folder. Dropped images from inside it are linked where they are.
    var folderURL: URL?

    private let styler = MarkdownStyler()
    private let markdownLayout = MarkdownLayoutManager()
    private var textView: MarkdownTextView!
    private var scrollView: NSScrollView!
    private let placeholder = NSTextField(labelWithString: "")
    private let openFolderButton = NSButton(title: "Open Folder…", target: nil, action: #selector(AppDelegate.openFolder(_:)))

    private var documentUndo = UndoManager()
    /// The text as last read from or written to disk.
    private var savedText = ""
    private var isDirty = false
    private var saveTimer: Timer?
    private var reportedSaveError = false
    private var isEditing = false

    private let diffViewController = DiffViewController()
    private let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 800, height: StatusBarView.height))
    private let images = ImageStore()
    private var wordCountTask: Task<Void, Never>?
    private var totalWords: Int?
    private var markersTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var placeholderOffersFolder = true

    static let saveDelay: TimeInterval = 0.6
    static let maxFileSize = 20 * 1024 * 1024

    // MARK: View

    override func loadView() {
        let storage = NSTextStorage()
        storage.delegate = styler
        storage.addLayoutManager(markdownLayout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        markdownLayout.addTextContainer(container)

        let textView = MarkdownTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.typingAttributes = Theme.bodyAttributes
        textView.delegate = self
        textView.onOpenLink = { [weak self] link in self?.openLink(link) }
        textView.onFocusChange = { [weak self] focused in
            self?.isEditing = focused
            self?.updateActiveLines()
        }
        textView.onChangeMarkerClick = { [weak self] in self?.setShowingChanges(true) }
        textView.onImageDrop = { [weak self] source in self?.storeImage(source) }
        markdownLayout.imageProvider = { [weak self] link in
            guard let self else { return nil }
            return self.images.image(for: link, relativeTo: self.fileURL?.deletingLastPathComponent())
        }
        self.textView = textView

        let barHeight = StatusBarView.height
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: barHeight, width: 800, height: 600 - barHeight))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        self.scrollView = scrollView

        placeholder.alignment = .center
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        openFolderButton.bezelStyle = .push
        openFolderButton.translatesAutoresizingMaskIntoConstraints = false

        let root = BackgroundView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        root.addSubview(scrollView)
        statusBar.frame = NSRect(x: 0, y: 0, width: 800, height: barHeight)
        statusBar.autoresizingMask = [.width, .maxYMargin]
        root.addSubview(statusBar)
        addChild(diffViewController)
        diffViewController.view.frame = scrollView.frame
        diffViewController.view.autoresizingMask = [.width, .height]
        diffViewController.view.isHidden = true
        root.addSubview(diffViewController.view)
        root.addSubview(placeholder)
        root.addSubview(openFolderButton)
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -12),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
            openFolderButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            openFolderButton.topAnchor.constraint(equalTo: placeholder.bottomAnchor, constant: 12),
        ])
        view = root
        applyThemeColors()
        NotificationCenter.default.addObserver(self, selector: #selector(themeDidChange(_:)), name: ThemeSettings.didChange, object: nil)
        showPlaceholder("Open a folder to get started.", offerFolder: true)
    }

    // MARK: Theme

    @objc private func themeDidChange(_ notification: Notification) {
        applyThemeColors()
        if let storage = textView.textStorage, fileURL != nil { styler.restyleAll(storage) }
        textView.needsDisplay = true
        updateChanges()
    }

    private func applyThemeColors() {
        let palette = Theme.palette
        textView.backgroundColor = palette.background
        scrollView.backgroundColor = palette.background
        textView.insertionPointColor = palette.id == Palette.system.id ? .textColor : palette.accent
        var selected = textView.selectedTextAttributes
        selected[.backgroundColor] = palette.selection ?? .selectedTextBackgroundColor
        textView.selectedTextAttributes = selected
        textView.typingAttributes = styler.fileKind == .code ? Theme.plainCodeAttributes : Theme.bodyAttributes
        placeholder.textColor = palette.secondaryText
        view.needsDisplay = true
        statusBar.applyTheme()
        diffViewController.applyThemeColors()
    }

    // MARK: Status bar

    /// Updates the cursor position right away and the word count shortly after: the whole
    /// note is counted again only when its text changes, not when the cursor moves.
    private func updateStatus(textChanged: Bool) {
        guard fileURL != nil else {
            wordCountTask?.cancel()
            totalWords = nil
            statusBar.show(words: "", position: "")
            return
        }
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        let position = TextStatistics.position(of: selection.location, in: text)
        statusBar.show(words: statusBar.wordsText, position: selection.length > 0 ? "\(position) (\(selection.length) selected)" : position)
        if textChanged { totalWords = nil }
        if let totalWords, selection.length == 0 {
            wordCountTask?.cancel()
            statusBar.show(words: TextStatistics.wordsLabel(selected: nil, total: totalWords), position: statusBar.positionText)
            return
        }
        wordCountTask?.cancel()
        wordCountTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(textChanged ? 200 : 60))
            guard !Task.isCancelled, let self, let storage = self.textView.textStorage else { return }
            let all = NSRange(location: 0, length: storage.length)
            let total = self.totalWords ?? TextStatistics.words(in: storage, range: all)
            self.totalWords = total
            let range = NSIntersectionRange(self.textView.selectedRange(), all)
            let selected = range.length > 0 ? TextStatistics.words(in: storage, range: range) : nil
            self.statusBar.show(words: TextStatistics.wordsLabel(selected: selected, total: total), position: self.statusBar.positionText)
        }
    }

    var statusText: (words: String, position: String) { (statusBar.wordsText, statusBar.positionText) }
    var syncText: String { statusBar.syncText }

    func showSync(symbol: String?, text: String, help: String, onClick: @escaping () -> Void) {
        statusBar.onSyncClick = onClick
        statusBar.showSync(symbol: symbol, text: text, help: help)
    }

    // MARK: Images

    /// Stores a dropped or pasted image for the open note and returns the Markdown linking it.
    private func storeImage(_ source: ImageSource) -> String? {
        guard let note = fileURL else { return nil }
        do {
            let image = try ImageImporter.store(source, forNote: note, root: folderURL)
            images.invalidate([image.path])
            return ImageImporter.markdown(for: image, fromNote: note)
        } catch {
            if let window = view.window { NSAlert(error: error).beginSheetModal(for: window) }
            return nil
        }
    }

    private func showPlaceholder(_ message: String, offerFolder: Bool = false) {
        placeholder.stringValue = message
        placeholderOffersFolder = offerFolder
        updateVisibility()
    }

    /// Shows the editor, the changes, or the placeholder, whichever applies.
    private func updateVisibility() {
        let hasFile = fileURL != nil
        let showsChanges = isShowingChanges && (hasFile || deletedFileURL != nil)
        scrollView.isHidden = !hasFile || showsChanges
        diffViewController.view.isHidden = !showsChanges
        placeholder.isHidden = hasFile || showsChanges
        openFolderButton.isHidden = placeholder.isHidden || !placeholderOffersFolder
    }

    func focus() {
        if isShowingChanges, fileURL != nil || deletedFileURL != nil {
            view.window?.makeFirstResponder(diffViewController.textViewForFocus)
        } else if fileURL != nil {
            view.window?.makeFirstResponder(textView)
        }
    }

    // MARK: Opening and closing

    /// Opens `url`, saving the current file first. Returns false if it can't be read as text.
    @discardableResult
    func open(_ url: URL) -> Bool {
        if url == fileURL { return true }
        saveNow()
        deletedFileURL = nil
        let text: String
        do {
            text = try Self.read(url)
        } catch {
            close(message: "Can’t open “\(url.lastPathComponent)”: \(error.localizedDescription)")
            return false
        }
        fileURL = url
        let kind = FileKind(url)
        styler.fileKind = kind
        textView.markdownEnabled = kind == .markdown
        textView.typingAttributes = kind == .code ? Theme.plainCodeAttributes : Theme.bodyAttributes
        load(text, keepingSelection: false)
        updateVisibility()
        updateChanges()
        updateStatus(textChanged: true)
        onFileChange?(url)
        return true
    }

    /// Saves and closes the current file, leaving a message in its place.
    func close(message: String = "Select a file.") {
        saveNow()
        fileURL = nil
        deletedFileURL = nil
        styler.reset()
        textView.textStorage?.setAttributedString(NSAttributedString())
        textView.changeMarkers = LineDiff.Markers()
        documentUndo.removeAllActions()
        showPlaceholder(message)
        updateStatus(textChanged: true)
        onFileChange?(nil)
    }

    func showNoFolder() {
        close()
        showPlaceholder("Open a folder to get started.", offerFolder: true)
    }

    private func load(_ text: String, keepingSelection: Bool) {
        let selection = textView.selectedRange()
        styler.reset()
        if let storage = textView.textStorage {
            storage.setAttributedString(NSAttributedString(string: text))
            styler.flush(storage)
        }
        savedText = text
        isDirty = false
        documentUndo = UndoManager()
        let length = (text as NSString).length
        if keepingSelection {
            let location = min(selection.location, length)
            textView.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
        } else {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scroll(.zero)
        }
        updateActiveLines()
        updateStatus(textChanged: true)
    }

    static func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maxFileSize else { throw AppError("the file is too large") }
        guard !data.prefix(8192).contains(0), let text = String(data: data, encoding: .utf8) else {
            throw AppError("it isn’t a UTF-8 text file")
        }
        return text
    }

    // MARK: Saving

    func textDidChange(_ notification: Notification) {
        if let storage = textView.textStorage { styler.flush(storage) }
        isDirty = true
        updateChanges(after: .milliseconds(250))
        updateStatus(textChanged: true)
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    func saveNow() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard isDirty, let url = fileURL else { return }
        do {
            // A sync (or another app) may have changed the file since it was read: keep both.
            var text = textView.string
            switch SaveMerge.resolve(base: savedText, ours: text, disk: try? Self.read(url)) {
            case .write(let merged):
                text = merged
            case .conflict(_, let theirs):
                try Self.write(theirs, to: SaveMerge.conflictCopy(of: url, device: "Mac"))
            }
            try Self.write(text, to: url)
            if text != textView.string { replaceTextKeepingPosition(with: text) }
            savedText = text
            isDirty = false
            reportedSaveError = false
        } catch {
            // Stay dirty so the next change or switch tries again; report the problem once.
            guard !reportedSaveError, let window = view.window else { return }
            reportedSaveError = true
            NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    /// Writes through a temporary file, so a crash never leaves half a file, and keeps the
    /// original's permissions, tags and other metadata.
    static func write(_ text: String, to url: URL) throws {
        let data = Data(text.utf8)
        let target = url.canonical
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: target.path),
              let scratch = try? fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        else {
            try data.write(to: target, options: .atomic)
            return
        }
        defer { try? fileManager.removeItem(at: scratch) }
        let temporary = scratch.appendingPathComponent(target.lastPathComponent)
        try data.write(to: temporary)
        _ = try fileManager.replaceItemAt(target, withItemAt: temporary)
    }

    /// Shows text merged with changes from disk, keeping the cursor on its line, as an edit
    /// that can be undone.
    private func replaceTextKeepingPosition(with text: String) {
        guard let storage = textView.textStorage else { return }
        let selection = textView.selectedRange()
        let whole = NSRange(location: 0, length: storage.length)
        guard textView.shouldChangeText(in: whole, replacementString: text) else { return }
        storage.replaceCharacters(in: whole, with: text)
        styler.flush(storage)
        let length = (text as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        textView.didChangeText()
        // The merge isn't a new change to save.
        saveTimer?.invalidate()
        saveTimer = nil
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        documentUndo
    }

    // MARK: Changes on disk

    /// Reloads the open file if something else changed it and there are no unsaved edits.
    func filesChanged(_ paths: Set<String>) {
        if images.invalidate(paths) { markdownLayout.invalidateImages() }
        guard let url = fileURL, paths.contains(url.path) else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            if !isDirty { close(message: "“\(url.lastPathComponent)” no longer exists.") }
            return
        }
        guard !isDirty, let text = try? Self.read(url), text != savedText, text != textView.string else { return }
        load(text, keepingSelection: true)
    }

    /// Keeps the open file when it (or a folder that holds it) is renamed in the sidebar.
    func itemMoved(from old: URL, to new: URL) {
        guard let url = fileURL, let moved = url.moved(from: old, to: new) else { return }
        fileURL = moved
        onFileChange?(moved)
    }

    /// Saves and closes the open file if it is about to be moved to the trash.
    func itemWillBeRemoved(_ removed: URL) {
        guard let url = fileURL, url.moved(from: removed, to: removed) != nil else { return }
        close()
    }

    // MARK: Changes since the last commit

    /// Shows (or hides) the changes of the open file instead of the editor.
    func setShowingChanges(_ showing: Bool) {
        guard showing != isShowingChanges, gitBase != nil || !showing else { return }
        if showing { saveNow() }
        isShowingChanges = showing
        if !showing, deletedFileURL != nil {
            deletedFileURL = nil
            showPlaceholder("Select a file.")
        }
        updateVisibility()
        updateChanges()
        focus()
        onFileChange?(fileURL)
    }

    /// Shows what a file deleted since the last commit used to contain.
    func showDeletedFile(_ url: URL) {
        close()
        deletedFileURL = url
        isShowingChanges = true
        updateVisibility()
        updateChanges()
        onFileChange?(nil)
    }

    /// Call when the Git status or the last commit changed.
    func gitDidChange() {
        updateChanges()
    }

    /// Recomputes the margin markers and, when it's on screen, the list of changes.
    private func updateChanges(after delay: Duration = .zero) {
        markersTask?.cancel()
        guard let gitBase, let url = fileURL ?? deletedFileURL else {
            textView.changeMarkers = LineDiff.Markers()
            return
        }
        let deleted = fileURL == nil
        let text = deleted ? "" : textView.string
        let showsChanges = isShowingChanges
        markersTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let base = await gitBase(url)
            guard !Task.isCancelled, let self, url == self.fileURL ?? self.deletedFileURL else { return }
            if !deleted {
                let old = base.text
                let markers: LineDiff.Markers
                switch base {
                case .none: markers = LineDiff.Markers()
                default: markers = await Task.detached { LineDiff.markers(old: old, new: text) }.value
                }
                guard !Task.isCancelled else { return }
                self.textView.changeMarkers = markers
            }
            if showsChanges {
                await self.diffViewController.show(fileName: url.lastPathComponent, base: base, text: text, deleted: deleted)
            }
        }
    }

    // MARK: Active lines and links

    func textViewDidChangeSelection(_ notification: Notification) {
        updateActiveLines()
        updateStatus(textChanged: false)
    }

    /// Shows the Markdown syntax of the lines with the cursor; hides it everywhere else.
    private func updateActiveLines() {
        guard textView.markdownEnabled, isEditing else {
            markdownLayout.setActiveRange(NSRange(location: 0, length: 0))
            return
        }
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        guard selection.location <= text.length else { return }
        markdownLayout.setActiveRange(text.paragraphRange(for: selection))
    }

    private func openLink(_ link: String) {
        if let url = URL(string: link), let scheme = url.scheme, !scheme.isEmpty {
            NSWorkspace.shared.open(url)
            return
        }
        guard let base = fileURL?.deletingLastPathComponent() else { return }
        let decoded = link.removingPercentEncoding ?? link
        guard let path = decoded.split(separator: "#", omittingEmptySubsequences: false).first, !path.isEmpty else { return }
        let target = (path.hasPrefix("/")
            ? URL(fileURLWithPath: String(path))
            : base.appendingPathComponent(String(path))).canonical
        guard FileManager.default.fileExists(atPath: target.path) else {
            NSSound.beep()
            return
        }
        if FileKind(target) == .markdown || FileKind(target) == .prose {
            onOpenFile?(target)
        } else {
            NSWorkspace.shared.open(target)
        }
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A plain view filled with the theme's background, behind the editor and its placeholder.
private final class BackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        dirtyRect.fill()
    }
}
