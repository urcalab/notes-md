import Foundation

/// User preferences for the local English spelling and grammar checker, shared by Mac and iOS.
public enum WritingSettings {
    public static let didChange = Notification.Name("NotesMDWritingSettingsDidChange")
    private static let enabledKey = "writingCheckerEnabled"
    private static let ignoredWordsKey = "writingCheckerIgnoredWords"

    /// Whether live local English spelling and grammar checking is turned on.
    public static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            guard newValue != isEnabled else { return }
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// Custom words the user chose to ignore.
    public static var ignoredWords: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: ignoredWordsKey) ?? []) }
        set {
            UserDefaults.standard.set(newValue.sorted(), forKey: ignoredWordsKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    public static func ignoreWord(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var words = ignoredWords
        guard words.insert(trimmed).inserted else { return }
        ignoredWords = words
    }
}
