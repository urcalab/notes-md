import NotesMDCore
import SwiftUI

/// A folder's notes, newest first and grouped by when they changed, like Notes. Subfolders
/// come first.
struct NotesListView: View {
    @Environment(AppModel.self) private var model
    let repository: GitHubRepository
    let folder: URL
    @State private var folders: [URL] = []
    @State private var notes: [NoteSummary] = []
    @State private var query = ""
    @State private var results: [NoteSummary] = []

    private var isRoot: Bool { folder.standardizedFileURL == model.folder(for: repository).standardizedFileURL }

    var body: some View {
        List {
            if query.isEmpty {
                if !folders.isEmpty {
                    Section {
                        ForEach(folders, id: \.self) { subfolder in
                            NavigationLink(value: Route.folder(repository, subfolder)) {
                                FolderRow(name: subfolder.lastPathComponent, count: NoteIndex.noteCount(in: subfolder))
                            }
                        }
                    }
                }
                ForEach(NoteSections.group(notes), id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.notes) { note in row(note) }
                    }
                }
            } else {
                ForEach(results) { note in row(note) }
            }
        }
        .navigationTitle(isRoot ? repository.name : folder.lastPathComponent)
        .searchable(text: $query, prompt: "Search")
        .onChange(of: query) { search() }
        .refreshable { await model.sync(repository) }
        .onAppear(perform: reload)
        .onChange(of: model.revision) { reload() }
        .overlay {
            if query.isEmpty && notes.isEmpty && folders.isEmpty {
                ContentUnavailableView("No Notes", systemImage: "note.text", description: Text(model.statusText(for: repository)))
            } else if !query.isEmpty && results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                VStack(spacing: 0) {
                    Text(notes.count == 1 ? "1 Note" : "\(notes.count) Notes")
                        .font(.caption)
                    Text(model.statusText(for: repository))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                NavigationLink(value: Route.note(repository, folder: folder, note: nil)) {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("New Note")
            }
        }
    }

    private func row(_ note: NoteSummary) -> some View {
        NavigationLink(value: Route.note(repository, folder: note.url.deletingLastPathComponent(), note: note.url)) {
            VStack(alignment: .leading, spacing: 3) {
                Text(note.title)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(NoteSections.shortDate(note.modified))
                    Text(note.preview.isEmpty ? "No additional text" : note.preview)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { delete(note) }
        }
    }

    private func reload() {
        let contents = NoteIndex.contents(of: folder)
        folders = contents.folders
        notes = contents.notes
        if !query.isEmpty { search() }
    }

    private func search() {
        results = query.isEmpty ? [] : NoteIndex.search(query, in: folder)
    }

    /// Deletes the note and syncs. Its last synced version stays in the repository's history.
    private func delete(_ note: NoteSummary) {
        try? FileManager.default.removeItem(at: note.url)
        reload()
        model.syncSoon(repository, after: .seconds(1))
    }
}

/// Notes grouped like Notes does: Today, Yesterday, Previous 7 Days, Previous 30 Days, then months.
enum NoteSections {
    struct Section {
        var title: String
        var notes: [NoteSummary]
    }

    static func group(_ notes: [NoteSummary], now: Date = Date(), calendar: Calendar = .current) -> [Section] {
        var sections: [Section] = []
        for note in notes {
            let title = title(for: note.modified, now: now, calendar: calendar)
            if sections.last?.title == title {
                sections[sections.count - 1].notes.append(note)
            } else {
                sections.append(Section(title: title, notes: [note]))
            }
        }
        return sections
    }

    static func title(for date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days < 7 { return "Previous 7 Days" }
        if days < 30 { return "Previous 30 Days" }
        let year = calendar.component(.year, from: date)
        return year == calendar.component(.year, from: now)
            ? date.formatted(.dateTime.month(.wide))
            : date.formatted(.dateTime.month(.wide).year())
    }

    /// A time today, the weekday this week, a date before that.
    static func shortDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "Yesterday" }
        if days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(date: .numeric, time: .omitted)
    }
}
