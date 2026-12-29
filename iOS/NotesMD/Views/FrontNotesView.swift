import NotesMDCore
import SwiftUI

/// The home screen: your active Front notes sorted by last updated time (newest first), like
/// Apple Notes, backed by your single GitHub repository.
struct FrontNotesView: View {
    @Environment(AppModel.self) private var model
    @Binding var showsSettings: Bool
    @State private var notes: [NoteSummary] = []
    @State private var query = ""
    @State private var frontResults: [NoteSummary] = []
    @State private var repoResults: [RepoBrowseItem] = []

    var body: some View {
        Group {
            if let repository = model.repository {
                notesList(repository)
            } else {
                onboardingView
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            }
        }
    }

    private var onboardingView: some View {
        ContentUnavailableView {
            Label("Choose a Repository", systemImage: "tray.full")
        } description: {
            Text(model.hasToken
                 ? "Pick one GitHub repository to store your notes. Only the notes you touch or bring forward appear here."
                 : "Sign in with a GitHub token and pick one repository to sync your notes.")
        } actions: {
            Button("Open Settings") { showsSettings = true }
                .buttonStyle(.borderedProminent)
        }
        .navigationTitle("Notes")
    }

    private func notesList(_ repository: GitHubRepository) -> some View {
        List {
            if query.isEmpty {
                ForEach(NoteSections.group(notes), id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.notes) { note in frontRow(note) }
                    }
                }
            } else {
                if !frontResults.isEmpty {
                    Section("Front") {
                        ForEach(frontResults) { note in frontRow(note) }
                    }
                }
                if !repoResults.isEmpty {
                    Section("In Repository") {
                        ForEach(repoResults) { item in
                            NavigationLink(value: Route.note(item.url)) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.headline)
                                        .lineLimit(1)
                                    Text(item.relativePath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(.vertical, 2)
                            }
                            .simultaneousGesture(TapGesture().onEnded {
                                model.addToFront(relativePath: item.relativePath)
                            })
                        }
                    }
                }
            }
        }
        .navigationTitle(repository.name)
        .searchable(text: $query, prompt: "Search")
        .onChange(of: query) { search() }
        .refreshable { await model.sync() }
        .onAppear(perform: reload)
        .onChange(of: model.revision) { reload() }
        .overlay {
            if query.isEmpty && notes.isEmpty {
                ContentUnavailableView {
                    Label("No Notes on Front", systemImage: "note.text")
                } description: {
                    Text("Start a new note below, or browse your repository in Settings to bring files to the Front.")
                } actions: {
                    Button("Browse Repository") { showsSettings = true }
                }
            } else if !query.isEmpty && frontResults.isEmpty && repoResults.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                VStack(spacing: 0) {
                    Text(notes.count == 1 ? "1 Note" : "\(notes.count) Notes")
                        .font(.caption)
                    Text(model.statusText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                NavigationLink(value: Route.note(nil)) {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("New Note")
            }
        }
    }

    private func frontRow(_ note: NoteSummary) -> some View {
        NavigationLink(value: Route.note(note.url)) {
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
            Button("Delete", systemImage: "trash", role: .destructive) {
                model.deleteNote(note.url)
                reload()
            }
        }
    }

    private func reload() {
        notes = model.frontNotes()
        if !query.isEmpty { search() }
    }

    private func search() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let root = model.repoFolder else {
            frontResults = []
            repoResults = []
            return
        }
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        frontResults = notes.filter { note in
            let meta = note.title + "\n" + note.preview + "\n" + note.url.lastPathComponent
            if words.allSatisfy({ meta.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) {
                return true
            }
            if let text = try? String(contentsOf: note.url, encoding: .utf8) {
                return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
            return false
        }
        let frontPaths = Set(FrontStore.load(in: root).files)
        repoResults = FrontStore.searchRepo(trimmed, in: root).filter { !frontPaths.contains($0.relativePath) }
    }
}

/// Notes grouped like Apple Notes: Today, Yesterday, Previous 7 Days, Previous 30 Days, then months.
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
