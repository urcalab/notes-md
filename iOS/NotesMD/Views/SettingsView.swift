import NotesMDCore
import SwiftUI

/// Repository selection & browser, GitHub token, theme, and writing checker settings.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var checking = false
    @State private var message: String?
    @State private var isError = false
    @State private var showsPickRepo = false
    @State private var defaultFolder = ""

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                if model.hasToken {
                    Section {
                        if let repository = model.repository {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(repository.fullName)
                                    .font(.headline)
                                Text(model.statusText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            NavigationLink {
                                RepoBrowserView(directory: nil)
                            } label: {
                                Label("Browse Repository Files", systemImage: "folder")
                            }
                            Picker("New Notes Folder", selection: $defaultFolder) {
                                Text("Repository Root").tag("")
                                ForEach(model.allRepoFolders(), id: \.self) { folder in
                                    Text(folder).tag(folder)
                                }
                            }
                            .onChange(of: defaultFolder) { _, newValue in
                                model.setDefaultFolder(newValue)
                            }
                            Button("Change Repository…") { showsPickRepo = true }
                        } else {
                            Button("Choose Repository…") { showsPickRepo = true }
                        }
                    } header: {
                        Text("Repository")
                    } footer: {
                        Text("Files you touch or add from Browse Repository appear on the Front, synced with your Mac.")
                    }
                }

                Section {
                    SecureField(model.hasToken ? "Replace token" : "github_pat_…", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button(checking ? "Checking…" : "Save Token") { Task { await saveToken() } }
                        .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || checking)
                    if model.hasToken {
                        Button("Sign Out", role: .destructive) {
                            model.setToken(nil)
                            model.clearRepository()
                            message = nil
                        }
                    }
                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(isError ? .red : .secondary)
                    }
                } header: {
                    Text("GitHub")
                } footer: {
                    Text("Create a fine-grained token at github.com › Settings › Developer settings, with access to your notes repository and the **Contents: Read and write** permission. It stays in this iPhone’s Keychain.")
                }

                Section("Theme") {
                    Picker("Theme", selection: $model.paletteID) {
                        ForEach(Palette.all, id: \.id) { palette in
                            HStack {
                                Circle().fill(Color(palette.accent)).frame(width: 14, height: 14)
                                Text(palette.name)
                            }
                            .tag(palette.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section {
                    Toggle("Check English Spelling & Grammar", isOn: $model.writingCheckEnabled)
                } header: {
                    Text("Writing")
                } footer: {
                    Text("Checks English prose offline on this device. Notes in other languages and code blocks are skipped.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showsPickRepo) {
                ChooseRepositoryView()
            }
            .onAppear {
                if model.hasToken { message = "Signed in to GitHub." }
                defaultFolder = model.defaultFolderRelativePath()
            }
            .onChange(of: model.revision) {
                defaultFolder = model.defaultFolderRelativePath()
            }
        }
    }

    private func saveToken() async {
        checking = true
        defer { checking = false }
        do {
            let repositories = try await model.verify(token: token)
            model.setToken(token)
            token = ""
            isError = false
            message = "Signed in. The token can reach \(repositories.count) \(repositories.count == 1 ? "repository" : "repositories")."
            if model.repository == nil { showsPickRepo = true }
        } catch {
            isError = true
            message = error.localizedDescription
        }
    }
}

/// Picks the single GitHub repository to use as the notes backend.
struct ChooseRepositoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var repositories: [GitHubRepository] = []
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?

    private var shown: [GitHubRepository] {
        repositories.filter { query.isEmpty || $0.fullName.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List(shown) { repository in
                Button {
                    model.selectRepository(repository)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(repository.name).foregroundStyle(.primary)
                            Text(repository.owner).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.repository?.id == repository.id {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                        if repository.isPrivate { Image(systemName: "lock").foregroundStyle(.secondary) }
                    }
                }
            }
            .overlay {
                if loading {
                    ProgressView()
                } else if let error {
                    ContentUnavailableView("Can’t List Repositories", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Choose Repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                do {
                    repositories = try await model.availableRepositories()
                } catch {
                    self.error = error.localizedDescription
                }
                loading = false
            }
        }
    }
}
