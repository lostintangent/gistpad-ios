import Auth
import Foundation
import Synchronization
import Testing
@testable import Store

/// The typed GitHub client: fresh reads, the token's reach, and the web's conventions on the wire.
@Suite struct GitHubClientTests {
    @Test func libraryListsAreFreshAndCoverOwnedAndStarred() async throws {
        let count = Mutex(0)
        let session = FixtureServer { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake")
            #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2026-03-10")
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
            #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
            count.withLock { $0 += 1 }
            if request.url?.query?.contains("page=2") == true {
                return FixtureServer.Response(data: Data("[]".utf8))
            }
            let gists = try [
                gistData(),
                gistData(id: "def456", filename: "photo.png"),
                gistData(id: "page1", filename: "Launch.HTML"),
                gistData(id: "page2", filename: "index.htm"),
                gistData(id: "app", filename: "index.html", alongside: ["app.js"]),
                gistData(id: "old", filename: "notes.markdown", language: "Markdown"),
            ]
            let list = Data("[".utf8) + Data(gists.joined(separator: Data(",".utf8))) + Data("]".utf8)
            return FixtureServer.Response(
                headers: ["Link": "<https://api.github.com/gists?page=2>; rel=\"next\"", "Cache-Control": "max-age=60"],
                data: list)
        }.session
        let client = GitHubClient(session: session) { "fake" }
        let listed = { (gists: [Gist]) in Set(gists.map(\.id)) }
        #expect(try await listed(client.listGists()) == ["abc123", "def456", "page1", "page2"])
        #expect(try await listed(client.listStarredGists()) == ["abc123", "page1", "page2"])
        #expect(try await client.listGists().count == 4)
        #expect(count.withLock { $0 } == 6)
    }

    @Test func theTokenOnlyGoesToGitHub() async throws {
        let hosts = Mutex<[String]>([])
        let session = FixtureServer { request in
            hosts.withLock { $0.append(request.url?.host ?? "") }
            if request.url?.host == "gist.githubusercontent.com" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                return FixtureServer.Response(data: Data("raw".utf8))
            }
            return FixtureServer.Response(
                headers: ["Link": "<https://example.com/gists?page=2>; rel=\"next\""], data: Data("[]".utf8))
        }.session
        let client = GitHubClient(session: session) { "fake" }
        await #expect(throws: GitHubError.invalidResponse) { try await client.listGists() }
        #expect(try await client.content(gist: rawGist(), filename: "README.md") == "raw")
        await #expect(throws: GitHubError.invalidResponse) {
            try await client.content(gist: rawGist(url: "https://example.com/raw/README.md"), filename: "README.md")
        }
        #expect(hosts.withLock { $0 } == ["api.github.com", "gist.githubusercontent.com"])
    }

    @Test func emptySavesUseSentinelAndCreatesAreSecret() async throws {
        let server = FixtureServer()
        let client = GitHubClient(session: server.session) { "fixture-github" }
        let created = try await client.createGist(description: "", filename: "README.md", text: "")
        #expect(created.isPublic == false)
        #expect(server.gists[0].files["README.md"]?.content == Gist.File.emptyContent)
        let saved = try await client.updateGist(id: created.id, files: ["README.md": .content("")])
        #expect(server.gists[0].files["README.md"]?.content == Gist.File.emptyContent)
        #expect(try await client.content(gist: saved, filename: "README.md") == "")
    }

    /// A failure says what's true and offers the one fix that may work: trying again when GitHub may
    /// answer, signing in when it needs you, and nothing when neither would help.
    @Test(arguments: [
        (GitHubError.http(status: 401), Failure("GitHub needs you to sign in again.", action: .reconnect)),
        (AccountError.signedOut, Failure("GitHub needs you to sign in again.", action: .reconnect)),
        (AuthError.sessionMissing, Failure("GitHub needs you to sign in again.", action: .reconnect)),
        (GitHubError.http(status: 403), Failure("GitHub declined the request.", action: .tryAgain)),
        (ImageError.http(status: 500), Failure("GistPad’s image storage didn’t accept this image.", action: .tryAgain)),
        (URLError(.timedOut), Failure("GitHub couldn’t be reached.", action: .tryAgain)),
        (GitHubError.http(status: 404), Failure("This gist is no longer available to this account.")),
        (DraftError.readOnly, Failure("Only its owner can edit this gist.")),
    ] as [(any Error, Failure)])
    func failureOffersOnlyAFixThatMayWork(error: any Error, failure: Failure) {
        #expect(Failure(error) == failure)
    }

    @Test func aBodyThatDoesNotDecodeIsAnInvalidResponse() async {
        let session = FixtureServer { _ in FixtureServer.Response(data: Data("{}".utf8)) }.session
        let client = GitHubClient(session: session) { "fake" }
        await #expect(throws: GitHubError.invalidResponse) { try await client.listGists() }
        await #expect(throws: GitHubError.invalidResponse) { try await client.gist(id: "abc123") }
    }

    @Test func throttlingDoesNotLookLikeSignOut() async throws {
        let session = FixtureServer { _ in
            FixtureServer.Response(status: 403, headers: ["Retry-After": "60"])
        }.session
        let client = GitHubClient(session: session) { "fake" }
        do {
            _ = try await client.gist(id: "abc123")
            Issue.record("Expected throttling")
        } catch GitHubError.http(let status) {
            #expect(status == 403)
        }
    }

    @Test func largeFilesOpenInFullAndAnIncompleteGistIsNeverPublished() async throws {
        let requests = Mutex(0)
        let client = GitHubClient(session: FixtureServer { _ in
            requests.withLock { $0 += 1 }
            return FixtureServer.Response(data: Data("complete content".utf8))
        }.session) { "fake" }
        #expect(try await client.content(gist: rawGist(content: "partial"), filename: "README.md") == "complete content")
        await #expect(throws: GitHubError.incompleteGist) {
            try await client.content(gist: decodeGist(gistData(truncated: true)), filename: "README.md")
        }
        #expect(requests.withLock { $0 } == 1)
    }

    @Test func gistVerbsMatchGitHubAndTheWebsConventions() async throws {
        let server = FixtureServer()
        let gist = server.addGist(description: "Note", files: ["README.md": "hello", "old.md": "bye"])
        let client = GitHubClient(session: server.session) { "fixture-github" }

        let renamed = try await client.updateGist(
            id: gist.id, files: ["README.md": .rename("Renamed.md"), "old.md": .delete])
        #expect(server.gists[0].files.mapValues(\.content) == ["Renamed.md": "hello"])
        let archived = try await client.setArchived(true, gist: renamed)
        #expect(archived.description == "Note [Archived]")
        #expect(archived.isArchived)
        #expect(archived.displayDescription == "Note")
        let described = try await client.updateDescription("Better", gist: archived)
        #expect(described.description == "Better [Archived]")
        #expect(try await client.setArchived(false, gist: described).description == "Better")
        #expect(try decodeGist(gistData(description: "Note   [Archived]")).displayDescription == "Note")

        try await client.setStarred(true, id: gist.id)
        #expect(try await client.listStarredGists().map(\.id) == [gist.id])
        try await client.setStarred(false, id: gist.id)
        #expect(try await client.listStarredGists().isEmpty)
        try await client.deleteGist(id: gist.id)
        #expect(server.gists.isEmpty)
        #expect(server.requests.filter { !$0.hasPrefix("GET") } == [
            "PATCH /gists/\(gist.id)", "PATCH /gists/\(gist.id)", "PATCH /gists/\(gist.id)",
            "PATCH /gists/\(gist.id)", "PUT /gists/\(gist.id)/star", "DELETE /gists/\(gist.id)/star",
            "DELETE /gists/\(gist.id)",
        ])
    }

    #if os(macOS)
    @Test func aTestThatReachesForTheRealNetworkFails() async {
        await #expect(processExitsWith: .failure) {
            _ = GitHubClient.makeSession()
        }
    }
    #endif
}

/// A gist whose README lives only behind its raw URL, the way GitHub serves large files.
private func rawGist(
    content: String? = nil, url: String = "https://gist.githubusercontent.com/test/abc123/raw/README.md"
) throws -> Gist {
    var object = try #require(try JSONSerialization.jsonObject(with: gistData()) as? [String: Any])
    var file: [String: Any] = ["filename": "README.md", "truncated": true, "raw_url": url]
    file["content"] = content
    object["files"] = ["README.md": file]
    return try decodeGist(JSONSerialization.data(withJSONObject: object))
}
