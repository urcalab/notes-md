import NotesMDCore
import SwiftUI

/// Browses the full Git repository inside Settings so you can add (or remove) any file to the Front.
struct RepoBrowserView: View {
    @Environment(AppModel.self) private var model
    let directory: URL?
    @State private var items: [RepoBrowseItem] = []
    @State private var query = ""

    private var title: String {
        if let directory { return directory.lastPathComponent }
        return model.repository?.name ?? "Repository"
    }

    var body: some View {
        List {
            ForEach(items) { item in
                if item.isDirectory {
                    NavigationLink {
                        RepoBrowserView(directory: item.url)
                    } label: {
                        Label(item.name, systemImage: "folder")
                    }
                } else {
                    Button {
                        model.toggleFront(relativePath: item.relativePath)
                        reload()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.isInFront ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item.isInFront ? Color.accentColor : Color.secondary)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if !query.isEmpty {
                                    Text(item.relativePath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if item.isInFront {
                                Text("Front")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search repository files")
        .onChange(of: query) { reload() }
        .onAppear(perform: reload)
        .onChange(of: model.revision) { reload() }
        .overlay {
            if items.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("Empty Folder", systemImage: "folder")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    private func reload() {
        guard let root = model.repoFolder else {
            items = []
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            items = FrontStore.browseItems(in: root, directory: directory)
        } else {
            items = FrontStore.searchRepo(trimmed, in: root)
        }
    }
}
