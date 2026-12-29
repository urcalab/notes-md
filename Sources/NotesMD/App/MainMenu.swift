import AppKit
import NotesMDCore

/// The menu bar, built in code. Actions without a target go up the responder chain to the text
/// view, the split view controller or, for file commands, the app delegate.
enum MainMenu {
    @MainActor
    static func build() -> NSMenu {
        let bar = NSMenu()

        bar.addSubmenu("Notes MD", [
            item("About Notes MD", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
            .separator(),
            item("Hide Notes MD", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Notes MD", #selector(NSApplication.terminate(_:)), "q"),
        ])

        bar.addSubmenu("File", [
            item("New Note", #selector(AppDelegate.newFile(_:)), "n"),
            .separator(),
            item("Choose Repository…", #selector(AppDelegate.openFolder(_:)), "o"),
            item("Browse Repository…", #selector(MainWindowController.browseRepository(_:)), "o", [.command, .shift]),
            .separator(),
            item("Delete Note", #selector(MainWindowController.moveToTrash(_:)), "\u{08}"),
            .separator(),
            item("Sync with GitHub", #selector(MainWindowController.toggleSync(_:))),
            item("Sync Now", #selector(MainWindowController.syncNow(_:)), "s", [.command, .option]),
            .separator(),
            item("Save", #selector(AppDelegate.saveDocument(_:)), "s"),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])

        let find = NSMenu(title: "Find")
        for (title, action, key, modifiers) in [
            ("Find…", NSTextFinder.Action.showFindInterface, "f", NSEvent.ModifierFlags.command),
            ("Find and Replace…", .showReplaceInterface, "f", [.command, .option]),
            ("Find Next", .nextMatch, "g", .command),
            ("Find Previous", .previousMatch, "g", [.command, .shift]),
            ("Use Selection for Find", .setSearchString, "e", .command),
        ] {
            let entry = item(title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers)
            entry.tag = action.rawValue
            find.addItem(entry)
        }
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = find

        bar.addSubmenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            findItem,
            .separator(),
            item("Check English Spelling & Grammar", #selector(MarkdownTextView.toggleWritingChecker(_:))),
            item("Next Spelling or Grammar Issue", #selector(MarkdownTextView.checkNextWritingIssue(_:)), ";"),
        ])

        bar.addSubmenu("Format", [
            item("Bold", #selector(MarkdownTextView.toggleBoldMarkdown(_:)), "b"),
            item("Italic", #selector(MarkdownTextView.toggleItalicMarkdown(_:)), "i"),
            item("Add Link…", #selector(MarkdownTextView.insertLink(_:)), "k"),
        ])

        bar.addSubmenu("View", [
            item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])

        let window = bar.addSubmenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.windowsMenu = window

        return bar
    }

    @MainActor
    private static func item(
        _ title: String,
        _ action: Selector,
        _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

private extension NSMenu {
    @discardableResult
    func addSubmenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        addItem(item)
        return menu
    }
}
