import Foundation
import XCTest
@testable import NotesMD
@testable import NotesMDCore

/// GitHub's Git Data API, served from a real bare repository with git's plumbing commands, so
/// blob SHAs, trees and fast-forward checks behave like GitHub's. Requests reach it through a
/// URLProtocol registered on the session the client uses.
final class FakeGitHub: @unchecked Sendable {
    static let token = "test-token"
    static let baseURL = URL(string: "https://fake-github.test/")!

    let bare: URL
    let owner = "urcalab"
    let name = "notes"
    let lock = NSLock()
    let shaLength: Int
    /// Blob downloads to answer before failing the rest, to simulate a sync cut short.
    var blobDownloadsLeft: Int?
    /// Called once before the next branch update, to simulate a push that lands meanwhile.
    var beforeNextRefUpdate: (() -> Void)?
    var beforeNextBlobDownload: (() throws -> Void)?
    private(set) var requests: [String] = []

    /// A bare repository with one commit holding `files`. `objectFormat` is Git's: "sha1" or "sha256".
    init(files: [String: String], objectFormat: String = "sha1") throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-fakegh-\(UUID().uuidString)").canonical
        bare = root.appendingPathComponent("remote.git")
        shaLength = objectFormat == "sha256" ? 64 : 40
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.git(["init", "-q", "--bare", "--object-format=\(objectFormat)", "-b", "main", bare.path])
        let seed = root.appendingPathComponent("seed")
        try Self.git(["clone", "-q", bare.path, seed.path])
        for (path, text) in files {
            let url = seed.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try Self.git(["-C", seed.path, "add", "."])
        try Self.git(["-C", seed.path, "-c", "user.name=Seed", "-c", "user.email=s@s", "commit", "-q", "-m", "Seed"])
        try Self.git(["-C", seed.path, "push", "-q", "origin", "main"])
        try? FileManager.default.removeItem(at: seed)
    }

    var repository: GitHubRepository { GitHubRepository(owner: owner, name: name, isPrivate: true, defaultBranch: "main") }

    func client() -> GitHubClient {
        FakeGitHubProtocol.server = self
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeGitHubProtocol.self]
        return GitHubClient(token: Self.token, session: URLSession(configuration: configuration), baseURL: Self.baseURL)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: bare.deletingLastPathComponent())
    }

    // MARK: Looking at the repository

    func file(_ path: String) throws -> String? {
        guard let data = try? Self.git(["--git-dir", bare.path, "show", "main:\(path)"]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func paths() throws -> [String] {
        let out = try Self.git(["--git-dir", bare.path, "ls-tree", "-r", "--name-only", "-z", "main"])
        return out.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.sorted()
    }

    func log() throws -> [String] {
        let out = try Self.git(["--git-dir", bare.path, "log", "--format=%s", "main"])
        return String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// Commits straight to the branch, as a push from somewhere else would.
    func commitElsewhere(_ files: [String: String?], message: String = "Elsewhere") throws {
        let index = bare.deletingLastPathComponent().appendingPathComponent("elsewhere-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        let environment = ["GIT_INDEX_FILE": index.path]
        try Self.git(["--git-dir", bare.path, "read-tree", "main"], environment: environment)
        var lines = ""
        for (path, text) in files {
            let sha = try text.map { try Self.hashObject(Data($0.utf8), bare: bare) }
            lines += Self.indexLine(path: path, mode: "100644", sha: sha, shaLength: shaLength)
        }
        try Self.git(["--git-dir", bare.path, "update-index", "--index-info"], environment: environment, input: Data(lines.utf8))
        let tree = try Self.text(["--git-dir", bare.path, "write-tree"], environment: environment)
        let head = try Self.text(["--git-dir", bare.path, "rev-parse", "main"])
        let commit = try Self.text(["--git-dir", bare.path, "commit-tree", tree, "-p", head, "-m", message], environment: Self.identity)
        try Self.git(["--git-dir", bare.path, "update-ref", "refs/heads/main", commit, head])
    }

    // MARK: Serving requests

    func respond(to request: URLRequest, body: Data?) -> (Int, Any) {
        lock.lock()
        defer { lock.unlock() }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.token)" else {
            return (401, ["message": "Bad credentials"])
        }
        let method = request.httpMethod ?? "GET"
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: true)!
        let path = components.path.split(separator: "/").map(String.init)
        requests.append("\(method) \(components.path)")
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let repoJSON: [String: Any] = ["name": name, "owner": ["login": owner], "private": true, "default_branch": "main"]
        do {
            // "repos/<owner>/<name>/git/<kind>/<rest…>"
            let repoPrefix = ["repos", owner, name]
            let isRepo = Array(path.prefix(3)) == repoPrefix
            let git = isRepo && path.count > 4 && path[3] == "git" ? Array(path.dropFirst(4)) : []
            let last = path.last ?? ""
            if method == "GET", path == ["user", "repos"] {
                return (200, [repoJSON])
            }
            if method == "GET", path == repoPrefix {
                return (200, repoJSON)
            }
            if method == "GET", git.count == 3, git[0] == "ref", git[1] == "heads" {
                return (200, ["object": ["sha": try Self.text(["--git-dir", bare.path, "rev-parse", "refs/heads/\(last)"])]])
            }
            if method == "GET", git.count == 2, git[0] == "commits" {
                let info = try Self.text(["--git-dir", bare.path, "show", "-s", "--format=%T %ct", last]).split(separator: " ")
                let date = Date(timeIntervalSince1970: TimeInterval(info[1])!)
                return (200, ["sha": last, "tree": ["sha": String(info[0])], "committer": ["date": ISO8601DateFormatter().string(from: date)]])
            }
            if method == "GET", git.count == 2, git[0] == "trees" {
                let out = try Self.git(["--git-dir", bare.path, "ls-tree", "-r", "-t", "-l", "-z", last])
                let entries: [[String: Any]] = out.split(separator: 0).map { record in
                    let line = String(decoding: record, as: UTF8.self)
                    let parts = line.split(separator: "\t", maxSplits: 1)
                    let fields = parts[0].split(separator: " ", omittingEmptySubsequences: true)
                    var entry: [String: Any] = ["path": String(parts[1]), "mode": String(fields[0]), "type": String(fields[1]), "sha": String(fields[2])]
                    if let size = Int(fields[3]) { entry["size"] = size }
                    return entry
                }
                return (200, ["sha": last, "tree": entries, "truncated": false])
            }
            if method == "GET", git.count == 2, git[0] == "blobs" {
                if let left = blobDownloadsLeft {
                    guard left > 0 else { return (500, ["message": "cut short"]) }
                    blobDownloadsLeft = left - 1
                }
                if let hook = beforeNextBlobDownload {
                    beforeNextBlobDownload = nil
                    try hook()
                }
                let data = try Self.git(["--git-dir", bare.path, "cat-file", "blob", last])
                // GitHub wraps base64 in lines.
                let options: Data.Base64EncodingOptions = [.lineLength64Characters, .endLineWithLineFeed]
                return (200, ["sha": last, "content": data.base64EncodedString(options: options), "encoding": "base64"])
            }
            if method == "POST", git == ["blobs"] {
                let data = Data(base64Encoded: json["content"] as! String)!
                return (201, ["sha": try Self.hashObject(data, bare: bare)])
            }
            if method == "POST", git == ["trees"] {
                let index = bare.deletingLastPathComponent().appendingPathComponent("index-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: index) }
                let environment = ["GIT_INDEX_FILE": index.path]
                try Self.git(["--git-dir", bare.path, "read-tree", json["base_tree"] as! String], environment: environment)
                var lines = ""
                for entry in json["tree"] as! [[String: Any]] {
                    lines += Self.indexLine(path: entry["path"] as! String, mode: entry["mode"] as! String, sha: entry["sha"] as? String, shaLength: shaLength)
                }
                try Self.git(["--git-dir", bare.path, "update-index", "--index-info"], environment: environment, input: Data(lines.utf8))
                return (201, ["sha": try Self.text(["--git-dir", bare.path, "write-tree"], environment: environment)])
            }
            if method == "POST", git == ["commits"] {
                var arguments = ["--git-dir", bare.path, "commit-tree", json["tree"] as! String, "-m", json["message"] as! String]
                for parent in json["parents"] as! [String] { arguments += ["-p", parent] }
                return (201, ["sha": try Self.text(arguments, environment: Self.identity)])
            }
            if method == "PATCH", git.count == 3, git[0] == "refs", git[1] == "heads" {
                if let hook = beforeNextRefUpdate {
                    beforeNextRefUpdate = nil
                    lock.unlock()
                    hook()
                    lock.lock()
                }
                let new = json["sha"] as! String
                let current = try Self.text(["--git-dir", bare.path, "rev-parse", "refs/heads/\(last)"])
                let isAncestor = (try? Self.git(["--git-dir", bare.path, "merge-base", "--is-ancestor", current, new])) != nil
                guard isAncestor || (json["force"] as? Bool) == true else {
                    return (422, ["message": "Update is not a fast forward"])
                }
                try Self.git(["--git-dir", bare.path, "update-ref", "refs/heads/\(last)", new, current])
                return (200, ["ref": "refs/heads/\(last)", "object": ["sha": new]])
            }
            return (404, ["message": "Not Found"])
        } catch {
            return (500, ["message": "\(error)"])
        }
    }

    // MARK: git

    static let identity = [
        "GIT_AUTHOR_NAME": "GitHub", "GIT_AUTHOR_EMAIL": "noreply@github.com",
        "GIT_COMMITTER_NAME": "GitHub", "GIT_COMMITTER_EMAIL": "noreply@github.com",
    ]

    /// A line for `update-index --index-info`: adds the blob, or removes the path when `sha` is nil.
    static func indexLine(path: String, mode: String, sha: String?, shaLength: Int) -> String {
        guard let sha else { return "0 \(String(repeating: "0", count: shaLength))\t\(path)\n" }
        return "\(mode) \(sha)\t\(path)\n"
    }

    static func hashObject(_ data: Data, bare: URL) throws -> String {
        let file = bare.deletingLastPathComponent().appendingPathComponent("blob-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return try text(["--git-dir", bare.path, "hash-object", "-w", file.path])
    }

    @discardableResult
    static func git(_ arguments: [String], environment: [String: String] = [:], in directory: URL? = nil, input: Data? = nil) throws -> Data {
        let process = Process()
        process.executableURL = Git.executable!
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let stdin = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        try process.run()
        if let input {
            stdin.fileHandleForWriting.write(input)
            try stdin.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "git", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: arguments.joined(separator: " ")])
        }
        return data
    }

    static func text(_ arguments: [String], environment: [String: String] = [:]) throws -> String {
        String(decoding: try git(arguments, environment: environment), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class FakeGitHubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var server: FakeGitHub?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == FakeGitHub.baseURL.host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let server = Self.server else { return }
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
            stream.close()
            body = data
        }
        let (status, json) = server.respond(to: request, body: body)
        let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
