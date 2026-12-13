<p align="center"><img src="docs/icon.png" width="128" height="128" alt="Notes MD icon"></p>

# Notes MD

A native Markdown editor for macOS, in the spirit of Notes. Open a folder: its files are on the left, and the note you pick is on the right, already formatted (headings, bold, lists, tasks, quotes, code, links, images). The Markdown syntax shows, dimmed, only on the line with the cursor. Files are saved exactly as you wrote them: Notes MD never reformats your Markdown.

In a Git repository it also shows what changed since the last commit.

Swift and AppKit, no dependencies. The app is about 0.7 MB.

![Notes MD with a folder of notes, a note with a list, tasks and an image, and changes since the last commit marked in the margin](docs/screenshot.png)

## Install

There are no prebuilt downloads yet. Build it with Xcode (or its Command Line Tools); the app runs on macOS 14 or later. It's developed with Xcode 27 and Swift 6.4; older toolchains may need small changes.

```sh
git clone https://github.com/urcalab/notes-md.git
cd notes-md
./build.sh install    # builds "Notes MD.app" and copies it to /Applications
```

`./build.sh` alone leaves the app in `build/`. It builds for Apple Silicon and signs the app ad hoc, which is enough to run it on the Mac that built it.

To open a folder from the terminal:

```sh
open -a "Notes MD" ~/notes
```

## Use

| Action | How |
| --- | --- |
| Open a folder | ⌘O |
| New note / folder | ⌘N / ⇧⌘N, the buttons under the file tree, or right-click |
| Rename | Return on the file, or right-click |
| Move to Trash | ⌘⌫ in the tree, the trash button under it, or File › Move to Trash |
| Go to the editor | Double-click the file |
| Bold / italic | ⌘B / ⌘I |
| Add an image | Drop it on the note, or paste it |
| Check a task | Click its checkbox |
| Open a link | ⌘-click |
| Find / replace | ⌘F / ⌥⌘F |
| Files / Changes tab | ⌘1 / ⌘2 |
| Compare with last commit | ⇧⌘D, the ± toolbar button, or a click on a margin mark |
| Discard a change | The ↩ arrow next to it in Changes, or right-click |
| Hide the sidebar | ⌃⌘S |
| Theme and appearance | Notes MD › Settings… (⌘,) |

Return continues lists, tasks and quotes; on an empty item it ends the list. Tab and ⇧Tab change an item's level.

The bar under the note counts its words (or the selection's), leaving out the Markdown syntax, and shows the line and column of the cursor.

Images dropped or pasted from elsewhere are copied into an `assets` folder next to the note; images already inside the open folder are linked where they are. An image alone on its line, `![alt](path)`, is shown in the note.

Changes are saved on their own: 0.6 s after you stop typing, when you switch files, and when you switch to another app. If another program changes the open file (git, another editor) and you have no unsaved edits, Notes MD reloads it. The tree updates on its own too.

Settings offers four color themes (Default, which follows the system's accent color; Emerald; Paper; Ocean), each with light and dark variants, and lets you keep the app light, dark, or following the system.

### Git

When the folder is inside a Git repository:

- The tree colors changed files and shows their status: **M** modified, **A** added, **U** untracked, **R** renamed, **D** deleted, **C** conflict. A folder with changes inside gets a dot.
- The editor marks changed lines in the left margin, as you type: green for added, orange for modified, a red wedge where lines were removed.
- The **Changes** tab lists the changed files. Selecting one shows its changes; double-clicking opens it for editing. Deleted files can be reviewed there too.
- The arrow next to a change discards it, after asking: the file goes back to how it was in the last commit, and a copy of your version goes to the Trash. A new file goes to the Trash. Conflicts are left to Git.
- The toolbar shows the branch, and how far it is ahead of or behind its upstream.

Notes MD reads the repository with `git status` and `git show`, without taking Git's locks. It only changes the repository when you discard a change (`git restore`, or `git rm --cached` for a new file), and never stages or commits.

## How it works

- `MarkdownStyler` formats the text after each edit. It restyles only the lines you touched, plus the ones whose kind changes (for example, when a code block opens).
- `MarkdownLayoutManager` (TextKit 1) gives the syntax zero width outside the active line, and draws code backgrounds, quote bars, rules, checkboxes and images.
- `ListEditing` handles Return and Tab in lists, as pure functions with tests.
- `FileTreeViewController` shows the tree and follows changes on disk with FSEvents (`FolderWatcher`).
- `GitMonitor` keeps `git status` current; `LineDiff` compares a file with its committed version, for the margin marks and for `DiffViewController`.
- `ImageImporter` stores dropped images; `ImageStore` loads them at display size.
- `Palette` defines the themes; `ThemeSettings` saves the choice and tells the views to redraw.
- `Tools/make-icon.swift` draws the icon (`swift Tools/make-icon.swift Resources/AppIcon.icns`).

## Contributing

Issues and pull requests are welcome. Run the tests before sending a change:

```sh
swift test
```

To see how the app looks without opening it, render snapshots of the window to PNG files:

```sh
NOTESMD_SNAPSHOT_DIR=/tmp/notesmd swift test --filter SnapshotTests
```

## License

[MIT](LICENSE)
