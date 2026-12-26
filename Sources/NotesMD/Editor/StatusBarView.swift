import AppKit
import NotesMDCore

/// The thin bar under the editor, like VS Code's status bar: how many words the note has (or
/// the selection, when there is one) and where the cursor is.
final class StatusBarView: NSView {
    static let height: CGFloat = 24

    private let words = NSTextField(labelWithString: "")
    private let position = NSTextField(labelWithString: "")
    private let sync = NSButton(title: "", target: nil, action: nil)
    private let issues = NSButton(title: "", target: nil, action: nil)
    private var wordsAfterSync: NSLayoutConstraint!
    private var wordsAtStart: NSLayoutConstraint!
    private var positionAfterIssues: NSLayoutConstraint!
    private var positionAfterWords: NSLayoutConstraint!
    var onSyncClick: (() -> Void)?
    var onIssuesClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        for field in [words, position] {
            field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            field.lineBreakMode = .byTruncatingTail
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
        }
        position.alignment = .right
        position.setContentCompressionResistancePriority(.required, for: .horizontal)
        sync.isBordered = false
        sync.imagePosition = .imageLeading
        sync.font = .systemFont(ofSize: 11)
        sync.target = self
        sync.action = #selector(syncClicked(_:))
        sync.isHidden = true
        sync.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sync)
        issues.isBordered = false
        issues.imagePosition = .imageLeading
        issues.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        issues.target = self
        issues.action = #selector(issuesClicked(_:))
        issues.isHidden = true
        issues.setContentCompressionResistancePriority(.required, for: .horizontal)
        issues.translatesAutoresizingMaskIntoConstraints = false
        addSubview(issues)
        wordsAtStart = words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
        wordsAfterSync = words.leadingAnchor.constraint(equalTo: sync.trailingAnchor, constant: 16)
        positionAfterWords = position.leadingAnchor.constraint(greaterThanOrEqualTo: words.trailingAnchor, constant: 12)
        positionAfterIssues = position.leadingAnchor.constraint(equalTo: issues.trailingAnchor, constant: 14)
        NSLayoutConstraint.activate([
            sync.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            sync.centerYAnchor.constraint(equalTo: centerYAnchor),
            wordsAtStart,
            words.centerYAnchor.constraint(equalTo: centerYAnchor),
            issues.leadingAnchor.constraint(greaterThanOrEqualTo: words.trailingAnchor, constant: 12),
            issues.centerYAnchor.constraint(equalTo: centerYAnchor),
            positionAfterWords,
            position.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            position.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the sync state, or hides it when the folder doesn't sync.
    func showSync(symbol: String?, text: String, help: String) {
        sync.isHidden = symbol == nil
        wordsAtStart.isActive = sync.isHidden
        wordsAfterSync.isActive = !sync.isHidden
        guard let symbol else { return }
        sync.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
        sync.attributedTitle = NSAttributedString(string: " " + text, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.secondaryText,
        ])
        sync.contentTintColor = symbol.hasPrefix("exclamation") ? .systemOrange : Theme.secondaryText
        sync.toolTip = help
    }

    var syncText: String { sync.isHidden ? "" : sync.attributedTitle.string.trimmingCharacters(in: .whitespaces) }

    @objc private func syncClicked(_ sender: Any?) {
        onSyncClick?()
    }

    func showIssues(count: Int) {
        issues.isHidden = count == 0
        positionAfterWords.isActive = count == 0
        positionAfterIssues.isActive = count > 0
        guard count > 0 else { return }
        let label = count == 1 ? " 1 issue" : " \(count) issues"
        issues.image = NSImage(systemSymbolName: "text.badge.checkmark", accessibilityDescription: "Spelling and grammar issues")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
        issues.attributedTitle = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: Theme.secondaryText,
        ])
        issues.contentTintColor = Theme.grammarUnderline
        issues.toolTip = "Jump to next English spelling or grammar issue (⌘;)"
    }

    @objc private func issuesClicked(_ sender: Any?) {
        onIssuesClick?()
    }

    var wordsText: String { words.stringValue }
    var positionText: String { position.stringValue }

    func show(words: String, position: String) {
        self.words.stringValue = words
        self.position.stringValue = position
    }

    func applyTheme() {
        words.textColor = Theme.secondaryText
        position.textColor = Theme.secondaryText
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        Theme.codeBackground.setFill()
        bounds.fill()
        Theme.rule.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

/// Counts for the status bar.
enum TextStatistics {
    /// Words a reader sees in `range`: Markdown syntax the styler hides (`**`, `](url)`…) doesn't count.
    static func words(in text: NSAttributedString, range: NSRange) -> Int {
        let string = text.string as NSString
        var visible = ""
        text.enumerateAttribute(.mdHidden, in: range) { value, subrange, _ in
            if value == nil { visible += string.substring(with: subrange) }
        }
        return words(in: visible)
    }

    static func words(in text: String) -> Int {
        var count = 0
        let string = text as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    /// "Ln 3, Col 14" for a location: 1-based line, and column in characters (not UTF-16 units).
    static func position(of location: Int, in text: NSString) -> String {
        let location = min(max(location, 0), text.length)
        var line = 1
        var lineStart = 0
        for index in 0..<location where text.character(at: index) == 0x0A {
            line += 1
            lineStart = index + 1
        }
        let column = text.substring(with: NSRange(location: lineStart, length: location - lineStart)).count + 1
        return "Ln \(line), Col \(column)"
    }

    static func wordsLabel(selected: Int?, total: Int) -> String {
        let unit = total == 1 ? "word" : "words"
        if let selected { return "\(selected.formatted()) of \(total.formatted()) \(unit)" }
        return "\(total.formatted()) \(unit)"
    }
}
