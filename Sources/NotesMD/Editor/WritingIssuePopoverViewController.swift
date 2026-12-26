import AppKit
import NotesMDCore

/// Compact popover showing a spelling or grammar explanation and one-click fixes.
final class WritingIssuePopoverViewController: NSViewController {
    private let issue: WritingIssue
    private let index: Int
    private let total: Int

    var onApply: ((WritingIssue.Suggestion) -> Void)?
    var onIgnore: (() -> Void)?
    var onNext: (() -> Void)?

    init(issue: WritingIssue, index: Int, total: Int) {
        self.issue = issue
        self.index = index
        self.total = total
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let width: CGFloat = 300
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 120))

        let kindLabel = NSTextField(labelWithString: issue.kind == .spelling ? "Spelling" : "Grammar")
        kindLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        kindLabel.textColor = issue.kind == .spelling ? Theme.spellingUnderline : Theme.grammarUnderline

        let header = NSStackView(views: [kindLabel, NSView()])
        header.orientation = .horizontal
        if total > 1 {
            let counter = NSTextField(labelWithString: "\(index + 1) of \(total)")
            counter.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            counter.textColor = .secondaryLabelColor
            header.addArrangedSubview(counter)
        }

        let message = NSTextField(wrappingLabelWithString: issue.message)
        message.font = .systemFont(ofSize: 12.5)
        message.textColor = .labelColor
        message.preferredMaxLayoutWidth = width - 24

        let stack = NSStackView(views: [header, message])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        if !issue.suggestions.isEmpty {
            let suggestionsStack = NSStackView()
            suggestionsStack.orientation = .vertical
            suggestionsStack.alignment = .leading
            suggestionsStack.spacing = 4
            for (idx, suggestion) in issue.suggestions.prefix(5).enumerated() {
                let button = NSButton(title: suggestion.label, target: self, action: #selector(suggestionClicked(_:)))
                button.tag = idx
                button.bezelStyle = .rounded
                button.controlSize = .small
                if idx == 0 { button.keyEquivalent = "\r" }
                suggestionsStack.addArrangedSubview(button)
            }
            stack.addArrangedSubview(suggestionsStack)
        }

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        if issue.kind == .spelling {
            let ignore = NSButton(title: "Ignore “\(issue.original)”", target: self, action: #selector(ignoreClicked(_:)))
            ignore.bezelStyle = .inline
            ignore.controlSize = .small
            footer.addArrangedSubview(ignore)
        }
        footer.addArrangedSubview(NSView())
        if total > 1 {
            let next = NSButton(title: "Next", target: self, action: #selector(nextClicked(_:)))
            next.bezelStyle = .rounded
            next.controlSize = .small
            footer.addArrangedSubview(next)
        }
        if footer.arrangedSubviews.count > 1 {
            stack.addArrangedSubview(footer)
        }

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            root.widthAnchor.constraint(equalToConstant: width),
        ])

        view = root
        root.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: width, height: root.fittingSize.height)
    }

    @objc private func suggestionClicked(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < issue.suggestions.count else { return }
        onApply?(issue.suggestions[idx])
    }

    @objc private func ignoreClicked(_ sender: Any?) {
        onIgnore?()
    }

    @objc private func nextClicked(_ sender: Any?) {
        onNext?()
    }
}
