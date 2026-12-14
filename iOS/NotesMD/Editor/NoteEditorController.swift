import NotesMDCore
import Observation
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Edits one note: the same live-preview Markdown as the Mac, saved on its own shortly after
/// typing stops. A note started here takes its file name from its first line, and follows it
/// while it's being written.
@MainActor
@Observable
final class NoteEditorController: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, PHPickerViewControllerDelegate {
    let textView: NoteTextView
    private(set) var fileURL: URL?
    private(set) var isEditing = false
    /// The folder a new note goes in.
    private var folder: URL
    /// Notes created here are renamed after their title until the editor closes.
    private var namesFollowTitle = false
    @ObservationIgnored private var savedText = ""
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var saveTimer: Timer?
    @ObservationIgnored private let images = ImageStore()
    @ObservationIgnored var onSave: (() -> Void)?
    @ObservationIgnored var deviceName = "iPhone"

    static let saveDelay: TimeInterval = 0.8

    init(note: URL?, folder: URL) {
        textView = NoteTextView()
        self.folder = folder
        super.init()
        textView.delegate = self
        textView.markdownLayout.imageProvider = { [weak self] link in
            guard let self else { return nil }
            return self.images.image(for: link, relativeTo: (self.fileURL ?? self.folder).deletingLastPathComponent())
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        textView.addGestureRecognizer(tap)
        textView.inputAccessoryView = makeAccessoryBar()
        NotificationCenter.default.addObserver(self, selector: #selector(themeDidChange), name: AppModel.themeDidChange, object: nil)
        if let note { open(note) } else { namesFollowTitle = true }
    }

    var isNew: Bool { fileURL == nil }

    // MARK: Loading and saving

    private func open(_ url: URL) {
        fileURL = url
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        textView.load(text)
        savedText = text
        isDirty = false
    }

    /// Reads the note again if a sync changed it and there's nothing unsaved.
    func reloadIfChanged() {
        guard let url = fileURL else { return }
        images.invalidate(Set(textView.imageLinks.compactMap { ImageStore.fileURL(for: $0, relativeTo: url.deletingLastPathComponent())?.path }))
        guard !isDirty else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8), text != savedText else { return }
        let selection = textView.selectedRange
        textView.load(text)
        savedText = text
        let length = (text as NSString).length
        textView.selectedRange = NSRange(location: min(selection.location, length), length: 0)
    }

    func save() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard isDirty else { return }
        var text = textView.text ?? ""
        let blank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if fileURL == nil, blank { return }  // an empty new note isn't kept
        do {
            if namesFollowTitle { try followTitle(text) }
            guard let url = fileURL else { return }
            let disk = try? String(contentsOf: url, encoding: .utf8)
            switch SaveMerge.resolve(base: savedText, ours: text, disk: disk) {
            case .write(let merged):
                text = merged
            case .conflict(_, let theirs):
                try Data(theirs.utf8).write(to: SaveMerge.conflictCopy(of: url, device: deviceName), options: .atomic)
            }
            try Data(text.utf8).write(to: url, options: .atomic)
            if text != textView.text { textView.replaceAllKeepingCursor(with: text) }
            savedText = text
            isDirty = false
            onSave?()
        } catch {
            // Stays dirty, so the next save tries again.
        }
    }

    /// Names (or renames) a note started here after its first line.
    private func followTitle(_ text: String) throws {
        let title = NoteIndex.titleAndPreview(of: text).title
        let wanted = NoteIndex.fileName(forTitle: title, in: folder, keeping: fileURL)
        guard wanted != fileURL else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let current = fileURL, FileManager.default.fileExists(atPath: current.path) {
            try FileManager.default.moveItem(at: current, to: wanted)
        }
        fileURL = wanted
    }

    /// Saves and stops following the title; called when the editor goes away.
    func close() {
        save()
        namesFollowTitle = false
        // A new note left empty isn't kept.
        if let url = fileURL, (textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? FileManager.default.removeItem(at: url)
            onSave?()
        }
    }

    /// Deletes the note. Its last synced version stays in the repository's history.
    func delete() {
        saveTimer?.invalidate()
        isDirty = false
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        onSave?()
    }

    // MARK: UITextViewDelegate

    func textViewDidChange(_ textView: UITextView) {
        self.textView.didEdit()
        isDirty = true
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        self.textView.updateActiveLines()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        isEditing = true
        self.textView.updateActiveLines()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        isEditing = false
        self.textView.updateActiveLines()
        save()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard text == "\n", !self.textView.isInCodeBlock,
              let edit = ListEditing.newline(in: textView.text as NSString, selection: range) else { return true }
        self.textView.replace(edit.range, with: edit.text)
        return false
    }

    func endEditing() {
        textView.resignFirstResponder()
    }

    func beginEditing() {
        textView.becomeFirstResponder()
    }

    @objc private func themeDidChange() {
        textView.applyTheme()
    }

    // MARK: Taps on checkboxes and links

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = gestureRecognizer.location(in: textView)
        return textView.taskRange(at: point) != nil || (!textView.isFirstResponder && textView.link(at: point) != nil)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // The text view's own taps (placing the cursor) wait for ours to fail.
        other.view === textView
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: textView)
        if let (range, checked) = textView.taskRange(at: point) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            textView.replace(NSRange(location: range.location + 1, length: 1), with: checked ? " " : "x")
        } else if let link = textView.link(at: point), let url = URL(string: link), url.scheme != nil {
            UIApplication.shared.open(url)
        }
    }

    // MARK: Keyboard bar

    private func makeAccessoryBar() -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        func button(_ symbol: String, _ label: String, _ action: Selector) -> UIBarButtonItem {
            let item = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain, target: self, action: action)
            item.accessibilityLabel = label
            return item
        }
        bar.items = [
            button("checklist", "Checklist", #selector(toggleChecklist)),
            .flexibleSpace(),
            button("list.bullet", "Bulleted List", #selector(toggleBullets)),
            .flexibleSpace(),
            button("textformat.size", "Heading", #selector(cycleHeading)),
            .flexibleSpace(),
            button("bold", "Bold", #selector(bold)),
            .flexibleSpace(),
            button("italic", "Italic", #selector(italic)),
            .flexibleSpace(),
            button("photo", "Add Photo", #selector(pickPhoto)),
            .flexibleSpace(),
            button("keyboard.chevron.compact.down", "Hide Keyboard", #selector(hideKeyboard)),
        ]
        return bar
    }

    @objc private func toggleChecklist() { textView.toggleLinePrefix("- [ ] ", replacing: ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "]) }
    @objc private func toggleBullets() { textView.toggleLinePrefix("- ", replacing: ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "]) }
    @objc private func cycleHeading() { textView.cycleHeading() }
    @objc private func bold() { textView.wrapSelection(with: "**") }
    @objc private func italic() { textView.wrapSelection(with: "*") }
    @objc private func hideKeyboard() { endEditing() }

    // MARK: Photos

    @objc private func pickPhoto() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 0
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        textView.window?.rootViewController?.topmost.present(picker, animated: true)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        // Read the images here, where the providers are, then insert them on the main actor.
        let group = DispatchGroup()
        let images = PickedImages()
        for (index, result) in results.enumerated() {
            group.enter()
            result.itemProvider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                if let data { images.set(data, at: index) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                picker.dismiss(animated: true)
                self.insert(images.all)
            }
        }
    }

    private func insert(_ pictures: [Data]) {
        var links: [String] = []
        for data in pictures {
            if fileURL == nil { isDirty = true; save() }  // a new note needs a file to put images next to
            let note = fileURL ?? folder.appendingPathComponent("Untitled.md")
            // Photos are stored as JPEG, at most 2048 px on their longest side.
            guard let jpeg = ImageImporter.convert(data, to: .jpeg, maxPixelSize: 2048),
                  let stored = try? ImageImporter.store(.data(jpeg, type: .jpeg), forNote: note, root: nil) else { continue }
            links.append(ImageImporter.markdown(for: stored, fromNote: note))
        }
        guard !links.isEmpty else { return }
        textView.insertBlock(links.joined(separator: "\n"))
    }

}

/// Images read by the photo picker, in the order they were picked.
private final class PickedImages: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [Int: Data] = [:]

    func set(_ data: Data, at index: Int) {
        lock.lock()
        images[index] = data
        lock.unlock()
    }

    var all: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return images.keys.sorted().compactMap { images[$0] }
    }
}

extension UIViewController {
    var topmost: UIViewController {
        presentedViewController?.topmost ?? self
    }
}
