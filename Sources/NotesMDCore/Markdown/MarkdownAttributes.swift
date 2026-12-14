import Foundation

/// Attributes the styler puts on the text so the layout manager and the text view know what to do
/// with each range. They never reach the file: only the plain string is saved.
extension NSAttributedString.Key {
    /// Markdown syntax (`#`, `**`, `](url)`…) that is hidden unless its line is being edited.
    public static let mdHidden = NSAttributedString.Key("notesmd.hidden")
    /// A `-`, `*` or `+` list marker, drawn as a bullet.
    public static let mdBullet = NSAttributedString.Key("notesmd.bullet")
    /// The `[ ]` or `[x]` of a task, drawn as a checkbox. The value is whether it is checked.
    public static let mdTask = NSAttributedString.Key("notesmd.task")
    /// A line of a fenced code block or front matter, drawn on a shaded background.
    public static let mdCodeBlock = NSAttributedString.Key("notesmd.codeBlock")
    /// The text of an inline code span, drawn on a shaded background.
    public static let mdInlineCode = NSAttributedString.Key("notesmd.inlineCode")
    /// A block quote line, drawn with a bar on the left.
    public static let mdQuote = NSAttributedString.Key("notesmd.quote")
    /// A thematic break (`---`), drawn as a line.
    public static let mdRule = NSAttributedString.Key("notesmd.rule")
    /// The target of a link, as written in the document. Command-click opens it.
    public static let mdLink = NSAttributedString.Key("notesmd.link")
    /// An image alone on its line, `![alt](path)`. The value is the path; the layout manager
    /// draws the image there when it can load it.
    public static let mdImage = NSAttributedString.Key("notesmd.image")
}
