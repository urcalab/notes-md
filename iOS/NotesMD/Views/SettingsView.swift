import NotesMDCore
import SwiftUI

/// The GitHub token and the theme.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var checking = false
    @State private var message: String?
    @State private var isError = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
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
                    Text("Create a fine-grained token at github.com › Settings › Developer settings, with access to your notes repositories and the **Contents: Read and write** permission. It stays in this iPhone’s Keychain.")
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
            .onAppear {
                if model.hasToken { message = "Signed in to GitHub." }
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
        } catch {
            isError = true
            message = error.localizedDescription
        }
    }
}

/// Picks one of the repositories the token can reach.
struct AddRepositoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var repositories: [GitHubRepository] = []
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?

    private var shown: [GitHubRepository] {
        let added = Set(model.repositories.map(\.id))
        return repositories.filter { !added.contains($0.id) && (query.isEmpty || $0.fullName.localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        NavigationStack {
            List(shown) { repository in
                Button {
                    model.add(repository)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(repository.name).foregroundStyle(.primary)
                            Text(repository.owner).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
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
            .navigationTitle("Add Repository")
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
