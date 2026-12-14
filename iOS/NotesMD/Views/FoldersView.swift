import NotesMDCore
import SwiftUI

/// The first screen, like Notes' folder list: one folder per GitHub repository.
struct FoldersView: View {
    @Environment(AppModel.self) private var model
    @Binding var showsSettings: Bool
    @State private var showsAdd = false
    @State private var removing: GitHubRepository?

    var body: some View {
        List {
            if !model.repositories.isEmpty {
                Section {
                    ForEach(model.repositories) { repository in
                        NavigationLink(value: Route.folder(repository, model.folder(for: repository))) {
                            FolderRow(name: repository.name, count: NoteIndex.noteCount(in: model.folder(for: repository)),
                                      detail: model.statusText(for: repository), isFailing: isFailing(repository))
                        }
                        .swipeActions {
                            Button("Remove", systemImage: "trash", role: .destructive) { removing = repository }
                        }
                    }
                } header: {
                    Text("GitHub")
                }
            }
        }
        .id(model.revision)
        .navigationTitle("Folders")
        .refreshable { await model.syncAll() }
        .overlay {
            if model.repositories.isEmpty {
                ContentUnavailableView {
                    Label("No Folders", systemImage: "folder")
                } description: {
                    Text("Each folder is a GitHub repository. Its notes stay in sync with your Mac.")
                } actions: {
                    Button("Add Repository") { showsAdd = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.hasToken)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Add Repository", systemImage: "folder.badge.plus") { showsAdd = true }
                    .disabled(!model.hasToken)
                Spacer()
            }
        }
        .sheet(isPresented: $showsAdd) {
            AddRepositoryView()
        }
        .confirmationDialog(
            "Remove “\(removing?.name ?? "")” from this iPhone?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let removing { model.remove(removing) }
                removing = nil
            }
        } message: {
            Text("The notes stay on GitHub and on your Mac. Changes not synced yet are lost.")
        }
    }

    private func isFailing(_ repository: GitHubRepository) -> Bool {
        if case .failed = model.status[repository.id] { return true }
        return false
    }
}

struct FolderRow: View {
    let name: String
    let count: Int
    var detail: String?
    var isFailing = false

    var body: some View {
        HStack {
            Image(systemName: "folder")
                .foregroundStyle(.tint)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(isFailing ? .orange : .secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text("\(count)")
                .foregroundStyle(.secondary)
        }
    }
}
