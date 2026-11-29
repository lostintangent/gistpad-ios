import Foundation
import Store
import Testing
@testable import Platform

struct LibrarySnapshotTests {
    private let account = UUID()

    @Test func recentGistsAreYourOwnNewestEditFirstCountingUnpublishedEdits() async throws {
        let daily = try gist(
            "daily", DailyNote.gistDescription, updated: "2026-10-24T09:00:00Z",
            filename: DailyNote.filename())
        let page = try gist(
            "page", "Spring launch review", updated: "2026-10-24T08:30:00Z", filename: "review.html")
        let archived = try gist("archived", "Old plans [Archived]", updated: "2026-10-24T08:00:00Z")
        let starred = try gist("starred", "Someone else's gist", updated: "2026-10-24T07:00:00Z")
        let edited = try gist("edited", "Edited on the phone", updated: "2026-10-19T00:00:00Z")
        let older = try gist("older", "Older", updated: "2026-10-18T00:00:00Z")
        let opened = try gist("opened", "Opened, not edited", updated: "2026-10-15T00:00:00Z")
        let store = try GistFileDraftStore.open(inMemory: true)
        let typed = try await store.save(
            GistFileDraft(accountID: account, gist: edited, filename: "README.md", text: "Text"),
            text: "Typed on the phone", github: nil)
        let started = try await store.keep(GistFileDraft(
            accountID: account, newGistName: "Started on the phone", content: nil))
        let unpublishedDay = try await store.keep(GistFileDraft(
            accountID: account, newGistName: DailyNote.gistDescription, filename: DailyNote.filename(),
            text: "- [ ] Tomorrow"))

        let snapshot = LibrarySnapshot(
            account: GistPadAccount(
                id: account, github: FixtureServer.you,
                preferences: GistPadPreferences(metadata: [
                    "accentColor": .string("#0EA5E9"),
                    "tags": .object(["work": .object(["name": .string("Work")])]),
                    "gistTags": .object([edited.id: .array([.string("work")])])
                ])),
            cache: GistCache(
                accountID: account, owned: [daily, page, archived, edited, older, opened],
                starred: [starred]),
            drafts: [typed, started, unpublishedDay])

        #expect(snapshot.recents.map(\.title) == ["Started on the phone", "Edited on the phone", "Older"])
        #expect(snapshot.recents.map(\.link) == [
            .unpublishedGist(accountID: account, draftID: started.id),
            .gist(id: edited.id, filename: "README.md"), .gist(id: older.id, filename: "README.md")
        ])
        #expect(snapshot.recents[1].updatedAt == typed.editedAt)
        #expect(snapshot.recents[1].tags == ["Work"])
        #expect(snapshot.files.count == 8)
        #expect(snapshot.accentHex == "#0EA5E9")
    }

    @Test @MainActor func eachMarkdownFileHasItsOwnNoteAndFrontMatterNeverReachesSiri() async throws {
        let source = "---\nprivate: a distracting instruction\n---\n\n# Ranked\nVagabond is first.\n"
        let manga = try gist(
            "manga", "Manga reading list", updated: "2026-10-24T09:00:00Z",
            files: ["README.md": source, "Calendars.md": "# Release dates\n", "preview.html": "<h1>Ranked</h1>\n"])
        let store = try GistFileDraftStore.open(inMemory: true)
        let edited = try await store.save(
            GistFileDraft(accountID: account, gist: manga, filename: "README.md", text: source),
            text: source + "Second favorite: Pluto.\n", github: nil)
        let editedPage = try await store.save(
            GistFileDraft(accountID: account, gist: manga, filename: "preview.html", text: "<h1>Ranked</h1>\n"),
            text: "<h1>Updated</h1>\n", github: nil)
        let unpublishedFile = try await store.save(
            GistFileDraft(accountID: account, gistID: manga.id, filename: "Next.md"),
            text: "# Tomorrow\n", github: nil)

        let snapshot = LibrarySnapshot(
            account: GistPadAccount(id: account, github: FixtureServer.you, preferences: GistPadPreferences(metadata: [:])),
            cache: GistCache(accountID: account, owned: [manga], starred: []),
            drafts: [edited, editedPage, unpublishedFile])

        #expect(snapshot.files.count == 3)
        #expect(snapshot.recents.map(\.title) == ["Manga reading list"])
        let first = try #require(snapshot.files.first {
            $0.link == GistPadLink.gist(id: manga.id, filename: "README.md")
        })
        let other = try #require(snapshot.files.first {
            $0.link == GistPadLink.gist(id: manga.id, filename: "Calendars.md")
        })
        let newFile = try #require(snapshot.files.first {
            $0.link == GistPadLink.gist(id: manga.id, filename: "Next.md")
        })
        #expect(first.body == nil)
        #expect(first.excerpt == "Vagabond is first. Second favorite: Pluto.")
        #expect(first.folderName == "Manga reading list")
        #expect(other.body == nil)
        #expect(newFile.body == nil)
        #expect(snapshot.files.allSatisfy { $0.content == nil })
        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        #expect(!encoded.contains("\"body\""))
        #expect(!encoded.contains("a distracting instruction"))
        #expect(!encoded.contains("# Ranked"))
    }

    @Test func everyNoteNamesItsFileSoADaysNoteNeverOpensToday() throws {
        let daily = try gist(
            "daily", DailyNote.gistDescription, updated: "2026-02-01T09:00:00Z",
            files: ["2026-01-15.md": "January", "2026-02-01.md": "February"])

        let snapshot = LibrarySnapshot(
            account: GistPadAccount(id: account, github: FixtureServer.you, preferences: GistPadPreferences(metadata: [:])),
            cache: GistCache(accountID: account, owned: [daily], starred: []),
            drafts: [])

        #expect(daily.defaultMarkdownFilename == "2026-02-01.md")
        #expect(Set(snapshot.files.map(\.link)) == [
            .gist(id: daily.id, filename: "2026-01-15.md"), .gist(id: daily.id, filename: "2026-02-01.md")
        ])
    }

    @Test func widgetRanksAGistByTheNewestEditToAnyOfItsFiles() async throws {
        let newer = try gist("newer", "Published last", updated: "2026-10-20T00:00:00Z")
        let work = try gist(
            "work", "Work", updated: "2026-10-10T00:00:00Z",
            files: ["README.md": "Plans", "work.md": "Tasks"])
        let ideas = try gist("ideas", "Ideas", updated: "2026-10-01T00:00:00Z")
        let store = try GistFileDraftStore.open(inMemory: true)
        let typed = try await store.save(
            GistFileDraft(accountID: account, gist: work, filename: "work.md", text: "Tasks"),
            text: "Tasks typed on the phone", github: nil)
        let sibling = try await store.save(
            GistFileDraft(accountID: account, gistID: ideas.id, filename: "Next.md"),
            text: "# A new file", github: nil)

        let snapshot = LibrarySnapshot(
            account: GistPadAccount(id: account, github: FixtureServer.you, preferences: GistPadPreferences(metadata: [:])),
            cache: GistCache(accountID: account, owned: [newer, work, ideas], starred: []),
            drafts: [typed, sibling])

        #expect(snapshot.recents.map(\.link) == [
            .gist(id: ideas.id, filename: "README.md"), .gist(id: work.id, filename: "README.md"),
            .gist(id: newer.id, filename: "README.md")
        ])
        #expect(snapshot.recents.map(\.updatedAt) == [sibling.editedAt, typed.editedAt, newer.updatedAt])
        // Each file keeps its own edit in Shortcuts and Spotlight.
        #expect(snapshot.files.first { $0.link == .gist(id: work.id, filename: "README.md") }?.updatedAt
            == work.updatedAt)
    }

    private func gist(
        _ id: String, _ description: String, updated: String, filename: String = "README.md",
        files: [String: String]? = nil
    ) throws -> Gist {
        let files = files ?? [filename: "Text"]
        let payload: [String: Any] = [
            "id": id, "description": description,
            "public": false, "owner": ["id": 42, "login": "synthetic"],
            "updated_at": updated, "created_at": "2026-10-01T00:00:00Z",
            "files": Dictionary(uniqueKeysWithValues: files.map { name, text in
                (name, ["filename": name, "content": text])
            }),
            "history": [["version": "1"]]
        ]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Gist.self, from: JSONSerialization.data(withJSONObject: payload))
    }
}
