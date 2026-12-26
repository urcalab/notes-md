import AppKit
import NotesMDCore

/// Pure Markdown link formatting and parsing helpers for the link popover.
enum MarkdownLink {
    struct Existing: Equatable {
        let range: NSRange
        let label: String
        let url: String
    }

    private static let linkRegex = try! NSRegularExpression(pattern: #"(!?)\[([^\]\n]*)\]\(([^)\n]*)\)"#)
    private static let bareAutolinkRegex = try! NSRegularExpression(
        pattern: #"^https?://[^\s<>()\[\]]*[^\s<>()\[\].,;:!?'"]$"#,
        options: .caseInsensitive
    )

    /// Finds an existing Markdown link `[label](url)` enclosing `selection` on the same line.
    static func existing(in text: NSString, selection: NSRange) -> Existing? {
        guard selection.location <= text.length else { return nil }
        let lineRange = text.paragraphRange(for: NSRange(location: selection.location, length: 0))
        guard NSMaxRange(selection) <= NSMaxRange(lineRange) else { return nil }
        for match in linkRegex.matches(in: text as String, range: lineRange) {
            // Skip images (`![alt](path)`).
            if match.range(at: 1).length == 1 { continue }
            let inside: Bool
            if selection.length == 0 {
                inside = selection.location >= match.range.location && selection.location < NSMaxRange(match.range)
            } else {
                inside = selection.location >= match.range.location && NSMaxRange(selection) <= NSMaxRange(match.range)
            }
            guard inside else { continue }
            let label = text.substring(with: match.range(at: 2))
            let url = MarkdownStyler.linkTarget(text.substring(with: match.range(at: 3)))
            return Existing(range: match.range, label: label, url: url)
        }
        return nil
    }

    /// Returns `raw` if it looks like a single-line URL suitable for prefilling the link field.
    static func clipboardURL(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace) else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else { return nil }
            return trimmed
        }
        if lower.hasPrefix("mailto:"), trimmed.count > "mailto:".count {
            return trimmed
        }
        return nil
    }

    /// Formats `label` and `url` as Markdown that Notes MD styles and opens as a link.
    static func markdown(label: String, url: String) -> String {
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else { return "" }
        let cleanLabel = label
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let destination = cleanURL.contains(where: { $0.isWhitespace || $0 == "(" || $0 == ")" })
            ? "<\(cleanURL)>"
            : cleanURL
        if !cleanLabel.isEmpty {
            return "[\(cleanLabel)](\(destination))"
        }
        let lower = cleanURL.lowercased()
        if (lower.hasPrefix("http://") || lower.hasPrefix("https://")),
           !cleanURL.contains(where: \.isWhitespace) {
            let whole = NSRange(location: 0, length: (cleanURL as NSString).length)
            if bareAutolinkRegex.firstMatch(in: cleanURL, range: whole) != nil {
                return cleanURL
            }
            if !cleanURL.contains(">") {
                return "<\(cleanURL)>"
            }
        }
        return "[\(cleanURL)](\(destination))"
    }
}

/// Compact popover form for pasting or editing a Markdown link (⌃K / ⌘K).
final class LinkPopoverViewController: NSViewController, NSTextFieldDelegate {
    let urlField = NSTextField()
    let labelField = NSTextField()
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let submitButton = NSButton(title: "Insert", target: nil, action: nil)

    private let initialURL: String
    private let initialLabel: String
    private let isEditing: Bool

    var onSubmit: ((_ label: String, _ url: String) -> Void)?
    var onCancel: (() -> Void)?

    init(initialURL: String, initialLabel: String, isEditing: Bool) {
        self.initialURL = initialURL
        self.initialLabel = initialLabel
        self.isEditing = isEditing
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 112))

        urlField.placeholderString = "Paste or enter a link…"
        urlField.stringValue = initialURL
        urlField.usesSingleLineMode = true
        urlField.cell?.isScrollable = true
        urlField.delegate = self

        labelField.placeholderString = "Text (optional)"
        labelField.stringValue = initialLabel
        labelField.usesSingleLineMode = true
        labelField.cell?.isScrollable = true
        labelField.delegate = self

        urlField.nextKeyView = labelField
        labelField.nextKeyView = urlField

        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))

        submitButton.title = isEditing ? "Save" : "Insert"
        submitButton.bezelStyle = .rounded
        submitButton.keyEquivalent = "\r"
        submitButton.target = self
        submitButton.action = #selector(submitClicked(_:))

        let buttons = NSStackView(views: [NSView(), cancelButton, submitButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [urlField, labelField, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            urlField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            labelField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])

        view = root
        preferredContentSize = NSSize(width: 320, height: 112)
        updateSubmitState()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(urlField)
        if !urlField.stringValue.isEmpty {
            urlField.currentEditor()?.selectAll(nil)
        }
    }

    private var trimmedURL: String {
        urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateSubmitState() {
        submitButton.isEnabled = !trimmedURL.isEmpty
    }

    func controlTextDidChange(_ obj: Notification) {
        updateSubmitState()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            submitClicked(nil)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelClicked(nil)
            return true
        }
        return false
    }

    @objc private func submitClicked(_ sender: Any?) {
        let url = trimmedURL
        guard !url.isEmpty else {
            NSSound.beep()
            return
        }
        onSubmit?(labelField.stringValue, url)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        onCancel?()
    }
}
