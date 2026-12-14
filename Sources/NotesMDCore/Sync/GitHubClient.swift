import Foundation

/// A GitHub repository, as the apps keep it.
public struct GitHubRepository: Codable, Hashable, Sendable, Identifiable {
    public var owner: String
    public var name: String
    public var isPrivate: Bool
    public var defaultBranch: String

    public var id: String { fullName }
    public var fullName: String { "\(owner)/\(name)" }

    public init(owner: String, name: String, isPrivate: Bool = true, defaultBranch: String = "main") {
        self.owner = owner
        self.name = name
        self.isPrivate = isPrivate
        self.defaultBranch = defaultBranch
    }
}

public enum GitHubError: LocalizedError, Equatable {
    case unauthorized
    case notFound
    case emptyRepository
    case notFastForward
    case http(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "GitHub didn’t accept the token. Check it in Settings."
        case .notFound: "GitHub can’t find the repository, or the token can’t see it."
        case .emptyRepository: "The repository is empty. Add a first commit on GitHub (a README is enough)."
        case .notFastForward: "The branch moved while syncing."
        case .http(let status, let message): message.isEmpty ? "GitHub answered with an error (\(status))." : "GitHub: \(message)"
        }
    }
}

/// The few parts of GitHub's REST API that sync needs: repositories, refs, commits, trees and
/// blobs. Commits made through it are ordinary Git commits on the branch.
public struct GitHubClient: Sendable {
    public var token: String
    public var session: URLSession
    public var baseURL: URL

    public init(token: String, session: URLSession = .shared, baseURL: URL = URL(string: "https://api.github.com")!) {
        self.token = token
        self.session = session
        self.baseURL = baseURL
    }

    // MARK: Endpoints

    /// Repositories the token can reach, most recently pushed first.
    public func repositories() async throws -> [GitHubRepository] {
        var all: [GitHubRepository] = []
        for page in 1...5 {
            let batch: [RepositoryJSON] = try await get("user/repos?per_page=100&sort=pushed&page=\(page)")
            all += batch.map(\.repository)
            if batch.count < 100 { break }
        }
        return all
    }

    public func repository(owner: String, name: String) async throws -> GitHubRepository {
        let json: RepositoryJSON = try await get("repos/\(owner)/\(name)")
        return json.repository
    }

    /// The commit a branch points at.
    public func head(of repository: GitHubRepository, branch: String) async throws -> String {
        let ref: RefJSON = try await get("repos/\(repository.fullName)/git/ref/heads/\(branch)")
        return ref.object.sha
    }

    public func commit(_ sha: String, in repository: GitHubRepository) async throws -> Commit {
        let json: CommitJSON = try await get("repos/\(repository.fullName)/git/commits/\(sha)")
        return Commit(sha: json.sha, tree: json.tree.sha, date: json.committer.date)
    }

    /// Every file in a tree, with its blob's SHA. Folders, links and submodules are left out.
    public func files(inTree sha: String, of repository: GitHubRepository) async throws -> [String: RemoteFile] {
        let json: TreeJSON = try await get("repos/\(repository.fullName)/git/trees/\(sha)?recursive=1")
        if json.truncated == true { throw GitHubError.http(status: 0, message: "The repository has too many files to sync.") }
        var files: [String: RemoteFile] = [:]
        for entry in json.tree where entry.type == "blob" && (entry.mode == "100644" || entry.mode == "100755") {
            files[entry.path] = RemoteFile(sha: entry.sha, size: entry.size ?? 0, mode: entry.mode)
        }
        return files
    }

    public func blob(_ sha: String, in repository: GitHubRepository) async throws -> Data {
        let json: BlobJSON = try await get("repos/\(repository.fullName)/git/blobs/\(sha)")
        guard let data = Data(base64Encoded: json.content, options: .ignoreUnknownCharacters) else {
            throw GitHubError.http(status: 0, message: "A file came back damaged.")
        }
        return data
    }

    public func createBlob(_ data: Data, in repository: GitHubRepository) async throws -> String {
        let json: ShaJSON = try await send("POST", "repos/\(repository.fullName)/git/blobs",
                                           body: ["content": data.base64EncodedString(), "encoding": "base64"])
        return json.sha
    }

    /// A tree that is `base` with some files replaced (a blob SHA) or removed (nil).
    public func createTree(base: String, changes: [String: String?], in repository: GitHubRepository) async throws -> String {
        let entries: [[String: Any]] = changes.keys.sorted().map { path in
            ["path": path, "mode": "100644", "type": "blob", "sha": changes[path]!.map { $0 as Any } ?? NSNull()]
        }
        let json: ShaJSON = try await send("POST", "repos/\(repository.fullName)/git/trees",
                                           body: ["base_tree": base, "tree": entries])
        return json.sha
    }

    public func createCommit(message: String, tree: String, parent: String, in repository: GitHubRepository) async throws -> String {
        let json: ShaJSON = try await send("POST", "repos/\(repository.fullName)/git/commits",
                                           body: ["message": message, "tree": tree, "parents": [parent]])
        return json.sha
    }

    /// Moves a branch to `sha`, only if that keeps everything on it (a fast-forward).
    public func updateBranch(_ branch: String, to sha: String, in repository: GitHubRepository) async throws {
        do {
            let _: RefJSON = try await send("PATCH", "repos/\(repository.fullName)/git/refs/heads/\(branch)",
                                            body: ["sha": sha, "force": false])
        } catch GitHubError.http(status: 422, _) {
            throw GitHubError.notFastForward
        }
    }

    // MARK: Types

    public struct Commit: Sendable, Equatable {
        public var sha: String
        public var tree: String
        public var date: Date
    }

    public struct RemoteFile: Sendable, Equatable, Codable {
        public var sha: String
        public var size: Int
        public var mode: String
    }

    // MARK: Requests

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try await perform(request(path, method: "GET"))
    }

    private func send<T: Decodable>(_ method: String, _ path: String, body: [String: Any]) async throws -> T {
        var request = request(path, method: method)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await perform(request)
    }

    private func request(_ path: String, method: String) -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: baseURL)!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("NotesMD", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        return request
    }

    private func perform<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(MessageJSON.self, from: data))?.message ?? ""
            switch status {
            case 401: throw GitHubError.unauthorized
            case 404: throw GitHubError.notFound
            case 409 where message.localizedCaseInsensitiveContains("empty"): throw GitHubError.emptyRepository
            default: throw GitHubError.http(status: status, message: message)
            }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }

    private struct RepositoryJSON: Decodable {
        struct Owner: Decodable { var login: String }
        var name: String
        var owner: Owner
        var `private`: Bool
        var default_branch: String?

        var repository: GitHubRepository {
            GitHubRepository(owner: owner.login, name: name, isPrivate: `private`, defaultBranch: default_branch ?? "main")
        }
    }

    private struct RefJSON: Decodable {
        struct Object: Decodable { var sha: String }
        var object: Object
    }

    private struct CommitJSON: Decodable {
        struct Tree: Decodable { var sha: String }
        struct Person: Decodable { var date: Date }
        var sha: String
        var tree: Tree
        var committer: Person
    }

    private struct TreeJSON: Decodable {
        struct Entry: Decodable {
            var path: String
            var mode: String
            var type: String
            var sha: String
            var size: Int?
        }
        var tree: [Entry]
        var truncated: Bool?
    }

    private struct BlobJSON: Decodable { var content: String }
    private struct ShaJSON: Decodable { var sha: String }
    private struct MessageJSON: Decodable { var message: String }
}
